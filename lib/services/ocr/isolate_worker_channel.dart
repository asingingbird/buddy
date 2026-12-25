import 'dart:async';
import 'dart:isolate';

/// Thrown to every request still waiting on a reply when the worker isolate
/// backing an [IsolateWorkerChannel] exits on its own AFTER the handshake
/// completed — a native crash, an unhandled error, an abort. Never thrown for
/// an isolate that fails to come up in the first place; that failure surfaces
/// through the [IsolateWorkerChannel.spawn] future itself, not this.
class IsolateWorkerDiedException implements Exception {
  const IsolateWorkerDiedException([
    this.message = 'worker isolate exited unexpectedly',
  ]);
  final String message;
  @override
  String toString() => 'IsolateWorkerDiedException: $message';
}

/// Thrown to every request still waiting on a reply when
/// [IsolateWorkerChannel.dispose] tears the channel down while requests are
/// in flight — an explicit, intentional teardown, so a caller can never read
/// silent empty success for work that was actually cancelled underneath it.
class IsolateWorkerDisposedException implements Exception {
  const IsolateWorkerDisposedException([
    this.message = 'worker isolate disposed while request was pending',
  ]);
  final String message;
  @override
  String toString() => 'IsolateWorkerDisposedException: $message';
}

/// A persistent worker [Isolate] plus the handshake/exit bookkeeping every
/// single-purpose worker isolate in this app needs: spawn, wait for the
/// worker to hand back its command [SendPort], route every later message to
/// [onMessage] — and, the two seams this class exists for, turn an isolate
/// that EXITS ON ITS OWN after the handshake, versus an explicit [dispose],
/// into two DISTINCT typed signals instead of silence (a hang for the first,
/// a false "succeeded empty" for the second).
///
/// [OcrIsolate] is the sole caller today: recognition runs native ONNX
/// sessions on downloaded model files, which a plain unit test doesn't load,
/// so [OcrIsolate] itself can never assert what happens when the isolate
/// crashes or is torn down mid-request. Isolating that bookkeeping
/// HERE — driven by a throwaway echo worker instead of the real recognizer —
/// is what makes it testable at all; see
/// `test/isolate_worker_channel_test.dart`.
class IsolateWorkerChannel {
  IsolateWorkerChannel._(
    this._sendPort,
    this._isolate,
    this._receivePort,
    this._receiveSubscription,
  );

  final SendPort _sendPort;
  final Isolate _isolate;
  final ReceivePort _receivePort;
  final StreamSubscription<dynamic> _receiveSubscription;

  ReceivePort? _exitPort;
  StreamSubscription<dynamic>? _exitSubscription;
  var _disposed = false;
  var _dead = false;

  /// The worker's command port, for sending typed requests.
  SendPort get sendPort => _sendPort;

  /// True once [dispose] has run.
  bool get isDisposed => _disposed;

  /// True once the isolate has exited on its own, after the handshake.
  /// Never true as a result of [dispose] — that is [isDisposed]'s signal, not
  /// this one, so a caller can tell the two apart.
  bool get isDead => _dead;

  /// False once EITHER [isDisposed] or [isDead] — the single check a caller
  /// needs before deciding to reuse this channel versus getting a new one.
  bool get isAlive => !_disposed && !_dead;

  /// Spawns [entryPoint] with the message [buildInitMessage] builds from the
  /// handshake reply port, and completes once the worker hands back its
  /// command port (or fails, if the worker reports something other than a
  /// [SendPort] as its first message). [onMessage] receives every message
  /// AFTER the handshake; [onWorkerDied] fires at most once, and only if the
  /// isolate exits on its own after the handshake completed.
  static Future<IsolateWorkerChannel> spawn<T>({
    required T Function(SendPort handshakePort) buildInitMessage,
    required void Function(T message) entryPoint,
    required void Function(dynamic message) onMessage,
    required void Function() onWorkerDied,
    String? debugName,
  }) async {
    final fromWorker = ReceivePort();
    final exitPort = ReceivePort();
    final ready = Completer<SendPort>();
    var handshakeComplete = false;
    var channelReady = false;
    var exited = false;
    void Function()? deathCallback;

    // Single listener on the worker port: the FIRST message is the handshake
    // (the command SendPort, or an error); everything after is routed to
    // [onMessage]. Listening once avoids "Stream already listened to".
    final subscription = fromWorker.listen((msg) {
      if (!ready.isCompleted) {
        if (msg is SendPort) {
          ready.complete(msg);
        } else {
          ready.completeError(StateError('worker failed: $msg'));
        }
        return;
      }
      onMessage(msg);
    });
    final exitSubscription = exitPort.listen((_) {
      exited = true;
      if (!handshakeComplete) {
        if (!ready.isCompleted) {
          ready.completeError(
            const IsolateWorkerDiedException(
              'worker isolate exited before completing its handshake',
            ),
          );
        }
        return;
      }
      if (channelReady) deathCallback?.call();
    });

    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<T>(
        entryPoint,
        buildInitMessage(fromWorker.sendPort),
        debugName: debugName,
        onExit: exitPort.sendPort,
      );
      final cmd = await ready.future;
      handshakeComplete = true;
      final channel = IsolateWorkerChannel._(
        cmd,
        isolate,
        fromWorker,
        subscription,
      );
      channel._armDeathDetection(exitPort, exitSubscription, onWorkerDied);
      deathCallback = () => channel._reportDeath(onWorkerDied);
      channelReady = true;
      if (exited) deathCallback();
      return channel;
    } catch (e) {
      await subscription.cancel();
      await exitSubscription.cancel();
      fromWorker.close();
      exitPort.close();
      isolate?.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  /// Registered only once the handshake has succeeded: an isolate that fails
  /// to come up exits too, but that failure is already reported through the
  /// [spawn] future — arming this before the handshake would report the exact
  /// same failure a second time under a different name.
  void _armDeathDetection(
    ReceivePort exitPort,
    StreamSubscription<dynamic> exitSubscription,
    void Function() onWorkerDied,
  ) {
    _exitPort = exitPort;
    _exitSubscription = exitSubscription;
  }

  void _reportDeath(void Function() onWorkerDied) {
    // [dispose] kills the isolate itself, which would also satisfy this
    // exit listener; the flags distinguish "died on its own" from "we
    // killed it on purpose" so a caller's pending requests are never
    // rejected twice — once by [dispose], once by this.
    if (_disposed || _dead) return;
    _dead = true;
    onWorkerDied();
  }

  /// Sends [message] to the worker. This channel keeps no request/response
  /// bookkeeping of its own — checking [isAlive] before calling is the
  /// caller's responsibility, exactly so the caller's own request map can
  /// reject accurately instead of this channel guessing on its behalf.
  void send(Object message) => _sendPort.send(message);

  /// Tears the channel down: [onMessage] and [onWorkerDied] never fire again,
  /// and the isolate is killed after [killDelay] — a moment to let it free
  /// native resources on its own command loop, then a hard kill.
  void dispose({Duration killDelay = const Duration(milliseconds: 200)}) {
    if (_disposed) return;
    _disposed = true;
    _exitSubscription?.cancel();
    _exitPort?.close();
    _receiveSubscription.cancel();
    _receivePort.close();
    Future.delayed(killDelay, () {
      _isolate.kill(priority: Isolate.beforeNextEvent);
    });
  }
}
