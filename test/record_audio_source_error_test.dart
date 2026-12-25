import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/record_audio_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a missing primary recorder falls back to another Linux source',
    () async {
      final source = RecordAudioSource(
        startStream: (_) async => throw ProcessExceptionForTest(),
        fallbackStream: (_) async => Stream.value(Uint8List.fromList([1, 2])),
      );

      expect(await source.start().expand((chunk) => chunk).toList(), [1, 2]);
    },
  );

  test(
    'a recorder start failure is surfaced once as a typed source error',
    () async {
      final source = RecordAudioSource(
        startStream: (_) async => throw ProcessExceptionForTest(),
        fallbackStream: (_) async => throw ProcessExceptionForTest(),
      );

      await expectLater(
        source.start(),
        emitsError(isA<AudioSourceUnavailable>()),
      );
    },
  );

  Future<Object?> firstError(Stream<Uint8List> stream) {
    final completer = Completer<Object?>();
    late final StreamSubscription<Uint8List> sub;
    sub = stream.listen(
      (_) {},
      onError: (Object e) {
        if (!completer.isCompleted) completer.complete(e);
        sub.cancel();
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    return completer.future;
  }

  test('a non-Linux recorder failure must not tell the user to install '
      'PipeWire/PulseAudio — that remedy only applies on Linux', () async {
    final source = RecordAudioSource(
      isLinux: false,
      startStream: (_) async => throw ProcessExceptionForTest(),
      fallbackStream: (_) async => throw ProcessExceptionForTest(),
    );

    final captured = await firstError(source.start());

    expect(captured, isA<AudioSourceUnavailable>());
    final message = (captured as AudioSourceUnavailable).message;
    expect(
      message,
      isNot(contains('PipeWire')),
      reason: 'a macOS/Windows/mobile user cannot run pw-record',
    );
    expect(
      message,
      isNot(contains('PulseAudio')),
      reason: 'a macOS/Windows/mobile user cannot run parecord',
    );
    expect(message, isNot(contains('Linux')));
  });

  test(
    'a Linux recorder failure still names the PipeWire/PulseAudio remedy',
    () async {
      final source = RecordAudioSource(
        isLinux: true,
        startStream: (_) async => throw ProcessExceptionForTest(),
        fallbackStream: (_) async => throw ProcessExceptionForTest(),
      );

      final captured = await firstError(source.start());

      final message = (captured! as AudioSourceUnavailable).message;
      expect(message, contains('Linux'));
      expect(message, contains('PipeWire'));
    },
  );

  test('onDeviceReady fires once the device is open, before any audio '
      'byte is delivered', () async {
    // Given: a primary device that opens successfully but produces no
    // audio yet (silence is valid audio — readiness must not wait on it).
    final deviceController = StreamController<Uint8List>();
    var readyFired = false;
    final source = RecordAudioSource(
      startStream: (_) async => deviceController.stream,
      onDeviceReady: () => readyFired = true,
    );
    // When: start() is listened to.
    final sub = source.start().listen((_) {});
    await Future<void>.delayed(Duration.zero);
    // Then: onDeviceReady already fired even though no bytes have arrived —
    // this is the device-open boundary, not the first-audio boundary.
    expect(readyFired, isTrue);
    await sub.cancel();
    await deviceController.close();
  });

  test('onDeviceReady never fires when the device (and its fallback) '
      'fail to open', () async {
    var readyFired = false;
    final source = RecordAudioSource(
      startStream: (_) async => throw ProcessExceptionForTest(),
      fallbackStream: (_) async => throw ProcessExceptionForTest(),
      onDeviceReady: () => readyFired = true,
    );
    await firstError(source.start());
    expect(readyFired, isFalse);
  });

  test('PipeWire fallback requests raw signed PCM', () {
    expect(pipeWireArguments(16000), isNot(contains('--raw')));
    expect(pipeWireArguments(16000), contains('--format=s16'));
    expect(pipeWireArguments(16000), contains('--rate=16000'));
  });

  test('fallback PCM is forwarded, then dropped while paused (never buffered '
      'for replay), then forwarded again after resume', () async {
    // A raw controller stands in for the Linux `pw-record` subprocess
    // stdout: unlike the primary `record` recorder, nothing about this
    // producer understands pause/resume — it is up to RecordAudioSource to
    // gate what it forwards downstream.
    final fallbackController = StreamController<Uint8List>();
    final source = RecordAudioSource(
      startStream: (_) async => throw ProcessExceptionForTest(),
      fallbackStream: (_) async => fallbackController.stream,
    );

    final received = <int>[];
    final sub = source.start().listen((chunk) => received.addAll(chunk));

    // Let `start()`'s async* body run far enough to subscribe to the
    // fallback stream before the first chunk is pushed.
    await Future<void>.delayed(Duration.zero);

    fallbackController.add(Uint8List.fromList([1]));
    await Future<void>.delayed(Duration.zero);
    expect(received, [1], reason: 'forward before pause');

    await source.pause();
    fallbackController.add(Uint8List.fromList([2]));
    await Future<void>.delayed(Duration.zero);
    expect(received, [1], reason: 'drop while paused');

    await source.resume();
    fallbackController.add(Uint8List.fromList([3]));
    await Future<void>.delayed(Duration.zero);
    expect(
      received,
      [1, 3],
      reason:
          'forward after resume, and the paused chunk [2] must never be '
          'replayed',
    );

    await source.pause();
    await source.stop();
    await sub.cancel();
    await fallbackController.close();

    final nextFallback = StreamController<Uint8List>();
    final nextSource = RecordAudioSource(
      startStream: (_) async => throw ProcessExceptionForTest(),
      fallbackStream: (_) async => nextFallback.stream,
    );
    final nextReceived = <int>[];
    final nextSub = nextSource.start().listen(
      (chunk) => nextReceived.addAll(chunk),
    );
    await Future<void>.delayed(Duration.zero);
    nextFallback.add(Uint8List.fromList([4]));
    await Future<void>.delayed(Duration.zero);
    expect(nextReceived, [4], reason: 'a new session starts unpaused');

    // stop()/dispose() must remain safe with a fallback-only source (no
    // real recorder, no real subprocess behind it).
    source.dispose();
    await nextSource.stop();
    nextSource.dispose();
    await nextSub.cancel();
    await nextFallback.close();
  });
}

class ProcessExceptionForTest implements Exception {}
