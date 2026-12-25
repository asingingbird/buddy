import 'dart:async';
import 'dart:isolate';

import '../../core/log.dart';

class SpeechWorkerFailure {
  const SpeechWorkerFailure(this.message);
  final String message;
}

class SpeechWorkerExited extends SpeechWorkerFailure {
  const SpeechWorkerExited() : super('speech worker exited');
}

/// Native resources must be freed before the owning isolate can be retired.
class SpeechWorkerShutdown {
  const SpeechWorkerShutdown(this.reply);
  final SendPort reply;
}

class SpeechWorker {
  SpeechWorker(this.onMessage);

  final void Function(dynamic) onMessage;
  final _messages = ReceivePort();
  final _exits = ReceivePort();
  final _errors = ReceivePort();
  SendPort get errorPort => _errors.sendPort;
  final _failed = Completer<void>();
  final _exited = Completer<void>();
  SendPort get exitPort => _exits.sendPort;
  final _commands = Completer<SendPort>();
  final _cancelled = Completer<void>();
  Future<Isolate>? _spawn;
  Future<void>? _disposal;
  Future<void>? _retirement;
  bool _disposed = false;
  SendPort? port;

  Future<void> start(Future<Isolate> Function(SendPort) spawn) async {
    if (_disposed) return;
    if (_spawn == null) {
      _errors.listen((error) {
        if (!_failed.isCompleted) _failed.complete();
        if (!_disposed) onMessage(SpeechWorkerFailure('$error'));
      });
      _exits.listen((_) {
        if (_exited.isCompleted) return;
        _exited.complete();
        port = null;
        if (!_disposed) onMessage(const SpeechWorkerExited());
        _messages.close();
        _exits.close();
        _errors.close();
      });
      _messages.listen((message) {
        if (message is SendPort) {
          port = message;
          if (!_commands.isCompleted) _commands.complete(message);
        } else if (!_disposed) {
          onMessage(message);
        }
      });
      _spawn = spawn(_messages.sendPort);
      // This continuation also retires a spawn that outlives the timeout below.
      unawaited(
        _spawn!.then(
          (isolate) async {
            isolate.addOnExitListener(exitPort);
            isolate.addErrorListener(errorPort);
            if (_disposed) await _retire(isolate);
          },
          onError: (Object error, StackTrace stack) {
            _messages.close();
            _exits.close();
            _errors.close();
          },
        ),
      );
    }
    await Future.any<void>([
      _spawn!.then((_) => _commands.future).then((_) {}),
      _cancelled.future,
      _exited.future.then((_) => throw StateError('speech worker exited')),
      _failed.future.then((_) => throw StateError('speech worker failed')),
    ]);
  }

  Future<void> _retire(Isolate isolate) => _retirement ??= _shutdown(isolate);

  Future<void> _shutdown(Isolate isolate) async {
    if (_exited.isCompleted) return;
    final ack = ReceivePort();
    final watch = Stopwatch()..start();
    var timedOut = false;
    try {
      final commands = await Future.any<SendPort?>([
        _commands.future,
        _exited.future.then((_) => null),
      ]).timeout(const Duration(seconds: 30));
      if (commands == null) return;
      commands.send(SpeechWorkerShutdown(ack.sendPort));
      await Future.any([
        ack.first,
        _exited.future,
      ]).timeout(const Duration(seconds: 30));
    } on TimeoutException {
      // A stuck native call has a bounded fallback, not an immediate kill.
      timedOut = true;
    } finally {
      // Debug builds only (device check DC-143): numbers, never content.
      AppLog.logLazy(
        'speech',
        () =>
            'worker-shutdown ms=${watch.elapsedMilliseconds} '
            'timedOut=$timedOut',
      );
      ack.close();
      isolate.kill(priority: Isolate.immediate);
      _messages.close();
      _exits.close();
      _errors.close();
      port = null;
    }
  }

  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    _cancelled.complete();
    final spawn = _spawn;
    if (spawn == null) {
      _messages.close();
      _exits.close();
      _errors.close();
      return;
    }
    final Isolate isolate;
    try {
      isolate = await spawn.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      // The start continuation still owns and retires a late isolate.
      return;
    } catch (error) {
      _messages.close();
      _exits.close();
      _errors.close();
      return;
    }
    await _retire(isolate);
  }
}
