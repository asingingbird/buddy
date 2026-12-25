import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:dart_onnx/dart_onnx.dart';
import 'package:ffi/ffi.dart';

import '../../core/log.dart';
import '../speech/sherpa_init.dart';
import 'isolate_worker_channel.dart';
import 'ocr_document.dart';
import 'ocr_engine.dart';
import 'ocr_errors.dart';
import 'ocr_frame.dart';
import 'ocr_geometry.dart';

export 'ocr_geometry.dart' show OcrScript;

/// The recognition worker [OcrService] drives, as an interface rather than the
/// concrete [OcrIsolate].
///
/// Exists so the SERVICE's lifecycle — spawn serialization, retry after a failed
/// spawn, teardown while a spawn is in flight — can be tested at all. The real
/// worker performs native ONNX inference, so tests inject this interface to
/// deterministically exercise spawn failures without loading model sessions.
/// Recognition itself is unaffected: [OcrIsolate] is the only implementation
/// in the app. Earlier macOS support still needs real-device verification.
abstract class OcrWorker {
  Future<OcrDocument> recognizeDocument(
    OcrImageInput image, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  });
  void dispose();

  /// Whether the worker can still be asked to do work — false once [dispose]
  /// has run, OR the underlying isolate exited on its own (a crash after the
  /// handshake). [OcrService] reads this before reusing a cached worker, so a
  /// worker that died between calls gets respawned instead of being reused —
  /// which, for a dead worker, could otherwise mean hanging forever or being
  /// stuck unusable for the rest of the process.
  bool get isAlive;
}

/// Thrown to every request still awaiting a reply when the worker's isolate
/// exits on its own AFTER the handshake — a native crash, an aborted native
/// call, or any other death nothing asked for. Distinct from
/// [OcrWorkerDisposedException] so a caller can tell "the worker died" from
/// "the worker was intentionally torn down".
typedef OcrWorkerDiedException = IsolateWorkerDiedException;

/// Thrown to every request still awaiting a reply when [OcrWorker.dispose]
/// tears the worker down while it is in flight — an artifact swap or an
/// owning [OcrService.dispose] must never let that caller read "no text
/// found" for a request that was actually cancelled underneath it.
typedef OcrWorkerDisposedException = IsolateWorkerDisposedException;

/// Runs the OCR engine on a persistent background isolate so the heavy work
/// (image decode + ONNX detection + per-line recognition) never blocks the UI.
///
/// The ONNX sessions are native FFI handles that can't cross isolates, so they
/// live entirely inside the worker; only plain data crosses the ports — image
/// bytes or a decoded frame in, lines or a document out. Models load ONCE on
/// spawn and are reused.
class OcrIsolate implements OcrWorker {
  OcrIsolate._(this._channel);

  final IsolateWorkerChannel _channel;
  final _pending = <int, Completer<OcrDocument>>{};
  var _nextId = 0;
  bool _closing = false;
  final _activeRuns = <int, (int, int)>{};
  final _cancelled = <int>{};
  final _released = Completer<void>();

  /// Completes after the worker has released its native models on shutdown.
  /// Unlike [isAlive], this observes resource release, not just close intent.
  Future<void> get released => _released.future;

  void _cancel(int id) {
    if (!_pending.containsKey(id)) return;
    _cancelled.add(id);
    final active = _activeRuns[id];
    if (active != null) {
      Pointer<Uint8>.fromAddress(active.$2).value = 1;
      DartONNXRunOptions.terminateAddress(active.$1);
    }
  }

  /// Spawns the worker and loads the models. Completes once it's ready.
  static Future<OcrIsolate> spawn({
    required String detPath,
    required String recPath,
    required List<String> dict,
    String? layoutPath,
    String? koreanRecPath,
    List<String>? koreanDict,
  }) async {
    late final OcrIsolate self;
    final channel = await IsolateWorkerChannel.spawn<_InitMsg>(
      buildInitMessage: (handshakePort) => _InitMsg(
        handshakePort,
        detPath,
        recPath,
        dict,
        layoutPath: layoutPath,
        koreanRecPath: koreanRecPath,
        koreanDict: koreanDict,
      ),
      entryPoint: _entry,
      onMessage: (msg) {
        if (msg is _ResultMsg) self._onResult(msg);
        if (msg is _ShutdownMsg) {
          self._channel.dispose();
          if (!self._released.isCompleted) self._released.complete();
        }
        if (msg is _RunStarted) {
          self._activeRuns[msg.id] = (msg.options, msg.flag);
          if (self._closing || self._cancelled.contains(msg.id)) {
            Pointer<Uint8>.fromAddress(msg.flag).value = 1;
            DartONNXRunOptions.terminateAddress(msg.options);
          }
          msg.ready.send(null);
        }
        if (msg is _RunFinished) {
          self._activeRuns.remove(msg.id);
          self._cancelled.remove(msg.id);
          msg.released.send(null);
        }
      },
      onWorkerDied: () => self._failPendingOnDeath(),
      debugName: 'ocr-worker',
    );
    self = OcrIsolate._(channel);
    return self;
  }

  /// Rejects every request still awaiting a reply because the isolate exited
  /// on its own — a native crash mid-inference, most plausibly. Silently
  /// completing these as empty (the old behavior) would tell a caller "no
  /// text found" for a request whose worker never actually ran it; hanging
  /// forever (also the old behavior, since nothing ever resolved the
  /// completer) is worse still. [OcrService] separately reads [isAlive] to
  /// stop routing new calls to this dead worker.
  void _failPendingOnDeath() {
    final error = const OcrWorkerDiedException();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pending.clear();
  }

  void _onResult(_ResultMsg msg) {
    final c = _pending.remove(msg.id);
    if (c == null) return;
    if (msg.error != null) {
      c.completeError(msg.failure);
    } else {
      c.complete(msg.document ?? const OcrDocument.empty());
    }
  }

  @override
  bool get isAlive => !_closing && _channel.isAlive;

  /// Recognizes source lines while preserving learned layout regions and child
  /// geometry, for image translation and the OCR tool.
  @override
  Future<OcrDocument> recognizeDocument(
    OcrImageInput image, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) {
    if (!isAlive) return _rejectedAlready<OcrDocument>();
    final id = _nextId++;
    final c = Completer<OcrDocument>();
    _pending[id] = c;
    cancel?.then((_) => _cancel(id));
    _channel.send(_RequestMsg(id, image, script: script));
    return c.future;
  }

  /// A request made against a worker that is already gone — disposed, or
  /// already dead — rejects with the SAME typed exception a request that was
  /// in flight when death/disposal happened would have gotten. One caller-
  /// facing contract regardless of the request's timing relative to the
  /// worker's teardown.
  Future<T> _rejectedAlready<T>() => Future.error(
    _closing || _channel.isDisposed
        ? const OcrWorkerDisposedException()
        : const OcrWorkerDiedException(),
  );

  @override
  void dispose() {
    if (_closing || _channel.isDisposed) return;
    _closing = true;
    for (final id in _pending.keys) {
      _cancel(id);
    }
    _channel.send(const _ShutdownMsg());
    final error = const OcrWorkerDisposedException();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pending.clear();
  }

  // --- worker side -------------------------------------------------------

  static void _entry(_InitMsg init) {
    final commands = ReceivePort();
    OcrEngine? loadingEngine;
    late final OcrEngine engine;
    try {
      // Load the native sherpa-onnx bindings so speech ORT is initialized in
      // this isolate. NOTE: OCR's ONNX Runtime is a SEPARATE, dedicated ORT on
      // iOS (the onnxruntime-c CocoaPod / onnxruntime.framework) — sherpa's iOS
      // ORT is statically linked and stripped, so it can't be reused there.
      // dart_onnx's loader opens the dedicated framework itself; this call
      // remains for Android/Linux/Windows external-runtime ownership and to
      // keep speech bindings ready. macOS uses dart_onnx's own bundled ORT
      // because Sherpa keeps OrtGetApiBase private in its dylib.
      ensureSherpaInit();
      engine = OcrEngine(
        detPath: init.detPath,
        recPath: init.recPath,
        layoutPath: init.layoutPath,
        dict: init.dict,
        koreanRecPath: init.koreanRecPath,
        koreanDict: init.koreanDict,
        onLayoutFailure: (error, stack) => AppLog.error(
          'ocr',
          'layout detect failed; geometric group',
          error,
          stack,
        ),
        onKoreanFailure: (error, stack) => AppLog.error(
          'ocr',
          'Korean recognizer failed to load; general one only',
          error,
          stack,
        ),
      );
      loadingEngine = engine;
      engine.prewarm();
    } catch (e) {
      loadingEngine?.dispose();
      commands.close();
      init.reply.send('engine init failed: $e');
      return;
    }
    // Hand our command port back to the main isolate.
    init.reply.send(commands.sendPort);

    Future<void> queue = Future.value();
    commands.listen((msg) {
      if (msg is _RequestMsg) {
        queue = queue.then((_) async {
          final options = DartONNXRunOptions();
          final flag = calloc<Uint8>();
          final ready = ReceivePort();
          init.reply.send(
            _RunStarted(
              msg.id,
              options.pointer.address,
              flag.address,
              ready.sendPort,
            ),
          );
          await ready.first;
          ready.close();
          engine.runOptions = options;
          engine.script = msg.script;
          engine.checkCancelled = () {
            if (flag.value != 0) throw StateError('OCR cancelled');
          };
          try {
            engine.checkCancelled?.call();
            final document = switch (msg.image) {
              OcrEncodedImage(:final bytes) => engine.recognizeDocument(bytes),
              final OcrFrame frame => engine.recognizeDocumentImage(
                frame.toImage(),
                decodeMs: frame.decodeMs,
              ),
            };
            init.reply.send(_ResultMsg(msg.id, document: document));
          } on OcrUnreadableImageException catch (e) {
            init.reply.send(_ResultMsg(msg.id, error: '$e', unreadable: true));
          } catch (e, s) {
            AppLog.error('ocr', 'worker recognize failed', e, s);
            init.reply.send(_ResultMsg(msg.id, error: '$e'));
          } finally {
            final released = ReceivePort();
            init.reply.send(_RunFinished(msg.id, released.sendPort));
            await released.first;
            released.close();
            engine.runOptions = null;
            engine.checkCancelled = null;
            engine.script = OcrScript.auto;
            options.dispose();
            calloc.free(flag);
          }
        });
      } else if (msg is _ShutdownMsg) {
        queue = queue.then((_) {
          engine.dispose();
          commands.close();
          init.reply.send(const _ShutdownMsg());
        });
      }
    });
  }
}

class _InitMsg {
  const _InitMsg(
    this.reply,
    this.detPath,
    this.recPath,
    this.dict, {
    this.layoutPath,
    this.koreanRecPath,
    this.koreanDict,
  });
  final SendPort reply;
  final String detPath;
  final String recPath;
  final List<String> dict;
  final String? layoutPath;
  final String? koreanRecPath;
  final List<String>? koreanDict;
}

class _RequestMsg {
  const _RequestMsg(this.id, this.image, {this.script = OcrScript.auto});
  final int id;
  final OcrImageInput image;
  final OcrScript script;
}

class _ResultMsg {
  const _ResultMsg(
    this.id, {
    this.document,
    this.error,
    this.unreadable = false,
  });
  final int id;
  final OcrDocument? document;
  final String? error;

  /// Whether [error] is a picture neither decoder could read, rethrown on
  /// this side as [OcrUnreadableImageException].
  final bool unreadable;

  Object get failure =>
      unreadable ? const OcrUnreadableImageException() : StateError(error!);
}

class _ShutdownMsg {
  const _ShutdownMsg();
}

class _RunStarted {
  const _RunStarted(this.id, this.options, this.flag, this.ready);
  final int id;
  final int options;
  final int flag;
  final SendPort ready;
}

class _RunFinished {
  const _RunFinished(this.id, this.released);
  final int id;
  final SendPort released;
}
