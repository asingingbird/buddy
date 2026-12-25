import 'dart:async';
import 'dart:isolate';

import 'package:buddy/services/speech/speech_worker.dart';
import 'package:flutter_test/flutter_test.dart';

void _exitingWorker(SendPort main) {
  final commands = ReceivePort();
  main.send(commands.sendPort);
  commands.listen((message) {
    if (message == 'exit') Isolate.exit();
    if (message == 'throw') throw StateError('worker handler failed');
  });
}

void main() {
  test(
    'uncaught worker error notifies owner without killing the worker',
    () async {
      final failure = Completer<Object>();
      final worker = SpeechWorker((message) {
        if (message is Object && !failure.isCompleted) {
          failure.complete(message);
        }
      });
      final errors = ReceivePort();
      errors.listen((_) {});
      await worker.start(
        (port) => Isolate.spawn(
          _exitingWorker,
          port,
          errorsAreFatal: false,
          onError: errors.sendPort,
        ),
      );

      worker.port!.send('throw');

      await expectLater(
        failure.future.timeout(const Duration(seconds: 1)),
        completes,
      );
      expect(worker.port, isNotNull);
      worker.port!.send('exit');
      await pumpEventQueue();
      await worker.dispose().timeout(const Duration(seconds: 1));
      errors.close();
    },
  );

  test('unexpected worker exit notifies owner and disposes promptly', () async {
    final failure = Completer<Object>();
    final worker = SpeechWorker((message) {
      if (message is Object && !failure.isCompleted) failure.complete(message);
    });
    await worker.start((port) => Isolate.spawn(_exitingWorker, port));

    worker.port!.send('exit');

    await expectLater(
      failure.future.timeout(const Duration(seconds: 1)),
      completes,
    );
    expect(worker.port, isNull);
    await worker.dispose().timeout(const Duration(seconds: 1));
  });
}
