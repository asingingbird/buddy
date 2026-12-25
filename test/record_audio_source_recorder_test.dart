import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/record_audio_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';

/// The `record` plugin's recorder, as RecordAudioSource drives it. [lose]
/// and [end] act as the plugin does on its own.
class _FakeRecorder extends Fake implements AudioRecorder {
  final pcm = StreamController<Uint8List>();
  final states = StreamController<RecordState>.broadcast();
  final stops = StreamController<RecordStop>.broadcast();
  RecordConfig? config;
  var pauses = 0;
  var resumes = 0;
  var paused = false;
  var recording = false;
  Object? resumeError;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    this.config = config;
    recording = true;
    return pcm.stream;
  }

  @override
  Stream<RecordState> onStateChanged() => states.stream;

  @override
  Stream<RecordStop> onStopped() => stops.stream;

  @override
  Future<bool> isRecording() async => recording;

  @override
  Future<bool> isPaused() async => paused;

  @override
  Future<void> pause() async {
    pauses++;
    paused = true;
    states.add(RecordState.pause);
  }

  @override
  Future<void> resume() async {
    resumes++;
    if (resumeError case final error?) throw error;
    paused = false;
    states.add(RecordState.record);
  }

  @override
  Future<String?> stop() async {
    end(RecordStopReason.stop);
    return null;
  }

  @override
  Future<void> dispose() async {}

  /// The input in use went away and no other is left: record pauses.
  void lose() {
    paused = true;
    states.add(RecordState.pause);
  }

  /// The take ends, by the app's stop() or by the plugin.
  void end(RecordStopReason reason) {
    if (!recording) return;
    recording = false;
    paused = false;
    states.add(RecordState.stop);
    stops.add(RecordStop(reason: reason));
    unawaited(pcm.close());
  }
}

/// Pumps the microtasks a chunk needs to pass the source's stream chain.
Future<void> settle() => Future<void>.delayed(Duration.zero);

/// What a take delivered: its bytes, its error, and whether it ended.
class _Take {
  _Take(Stream<Uint8List> stream) {
    sub = stream.listen(
      received.addAll,
      onError: (Object e) => errors.add(e),
      onDone: () => done = true,
    );
  }
  late final StreamSubscription<Uint8List> sub;
  final received = <int>[];
  final errors = <Object>[];
  var done = false;
}

void main() {
  // SPEECH-49: record_linux pauses parecord with SIGSTOP; the sound server
  // keeps what the microphone hears meanwhile and hands it over on SIGCONT,
  // after the gate has opened again.
  group('pause on Linux', () {
    test('keeps the recorder reading and drops what it hears', () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: true);
      final take = _Take(source.start());
      await settle();

      recorder.pcm.add(Uint8List.fromList([1]));
      await settle();
      await source.pause();
      recorder.pcm.add(Uint8List.fromList([2]));
      await settle();
      await source.resume();
      recorder.pcm.add(Uint8List.fromList([3]));
      await settle();

      expect(recorder.pauses, 0, reason: 'no SIGSTOP, so nothing is held');
      expect(recorder.resumes, 0);
      expect(take.received, [1, 3], reason: 'what was heard paused is dropped');
      await source.stop();
      await take.sub.cancel();
    });

    test('other platforms still pause the recorder', () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();

      await source.pause();
      expect(recorder.pauses, 1);
      await source.resume();
      expect(recorder.resumes, 1);
      await source.stop();
      await take.sub.cancel();
    });
  });

  // REG-311: since record 7.2 a lost input pauses the take by default, and
  // the PCM stream just stops, with no error.
  group('a lost microphone', () {
    test('capture asks record to follow the system default input', () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();
      expect(recorder.config!.audioRouteChange, AudioRouteChangeMode.follow);
      await source.stop();
      await take.sub.cancel();
    });

    for (final linux in [false, true]) {
      test('a pause record makes on its own ends the take with an error '
          '(${linux ? 'Linux' : 'other platforms'})', () async {
        final recorder = _FakeRecorder();
        final source = RecordAudioSource(recorder: recorder, isLinux: linux);
        final take = _Take(source.start());
        await settle();
        recorder.pcm.add(Uint8List.fromList([1]));
        await settle();

        recorder.lose();
        await settle();
        await settle();

        expect(take.received, [1]);
        expect(take.errors.single, isA<AudioSourceUnavailable>());
        expect(take.done, isTrue);
        await source.stop();
      });
    }

    test("Buddy's own pause and resume end nothing", () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();

      await source.pause();
      await settle();
      await source.resume();
      await settle();
      recorder.pcm.add(Uint8List.fromList([1]));
      await settle();

      expect(take.errors, isEmpty);
      expect(take.done, isFalse);
      expect(take.received, [1]);
      await source.stop();
      await settle();
      expect(take.errors, isEmpty, reason: "Buddy's stop is no error");
      expect(take.done, isTrue);
    });

    test('a resume with no input left ends the take with an error', () async {
      final recorder = _FakeRecorder()
        ..resumeError = const RecordResumeNoDeviceException();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();

      await source.pause();
      // The input goes while Buddy holds the take paused.
      await source.resume();
      await settle();

      expect(take.errors.single, isA<AudioSourceUnavailable>());
      expect(take.done, isTrue);
      await source.stop();
    });

    test('a late pause or stop of a take that goes on ends nothing', () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();

      // A pause Buddy has resumed since, and an earlier take's end.
      recorder.states
        ..add(RecordState.pause)
        ..add(RecordState.stop);
      await settle();
      await settle();
      recorder.pcm.add(Uint8List.fromList([1]));
      await settle();

      expect(take.errors, isEmpty);
      expect(take.received, [1]);
      await source.stop();
      await take.sub.cancel();
    });

    test('a stream record closes on its own ends with an error', () async {
      final recorder = _FakeRecorder();
      final source = RecordAudioSource(recorder: recorder, isLinux: false);
      final take = _Take(source.start());
      await settle();

      recorder.recording = false;
      await recorder.pcm.close();
      await settle();
      await settle();

      expect(take.errors.single, isA<AudioSourceUnavailable>());
      expect(take.done, isTrue);
    });

    for (final reason in [
      RecordStopReason.routeChange,
      RecordStopReason.interruption,
      RecordStopReason.error,
    ]) {
      test('a take record ends on its own (${reason.name}) ends with an '
          'error', () async {
        final recorder = _FakeRecorder();
        final source = RecordAudioSource(recorder: recorder, isLinux: false);
        final take = _Take(source.start());
        await settle();

        recorder.end(reason);
        await settle();
        await settle();

        expect(take.errors.single, isA<AudioSourceUnavailable>());
        expect(take.done, isTrue);
        await source.stop();
      });
    }
  });
}
