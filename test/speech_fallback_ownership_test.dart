import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/speech/record_audio_source.dart';
import 'package:flutter_test/flutter_test.dart';

class _Process implements Process {
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final exited = Completer<int>();
  int kills = 0;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    if (!exited.isCompleted) exited.complete(-1);
    return true;
  }

  Future<void> dispose() async {
    unawaited(output.close());
    unawaited(errors.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final replacement in [false, true]) {
    test(
      'late fallback retires its pipes${replacement ? ' without stopping replacement' : ' after Stop'}',
      () async {
        final opening = Completer<Process>();
        final entered = Completer<void>();
        final old = _Process();
        final newer = _Process();
        var calls = 0;
        final ready = Completer<void>();
        final source = RecordAudioSource(
          startStream: (_) async => throw StateError('native unavailable'),
          isLinux: true,
          startProcess: (_, _) {
            if (calls++ == 0) {
              entered.complete();
              return opening.future;
            }
            return Future.value(newer);
          },
          onDeviceReady: () {
            if (!ready.isCompleted) ready.complete();
          },
        );
        final oldFinished = source.start().drain<void>();
        await entered.future;
        await source.stop();
        final received = <Uint8List>[];
        StreamSubscription<Uint8List>? next;
        if (replacement) {
          next = source.start().listen(received.add);
          await ready.future;
        }
        opening.complete(old);
        await oldFinished;
        expect(old.kills, 1);
        expect(old.output.hasListener, isFalse);
        expect(old.errors.hasListener, isFalse);
        if (replacement) {
          expect(newer.kills, 0);
          newer.output.add([7]);
          await pumpEventQueue();
          expect(received.single, [7]);
          await next!.cancel();
          expect(newer.kills, 1);
          expect(newer.output.hasListener, isFalse);
          expect(newer.errors.hasListener, isFalse);
        } else {
          expect(ready.isCompleted, isFalse);
        }
        source.dispose();
        await old.dispose();
        await newer.dispose();
      },
    );
  }
}
