import 'dart:async';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Audio extends AudioplayersPlatformInterface {
  final events = StreamController<AudioEvent>.broadcast();
  final disposed = Completer<void>();
  bool throwStop = false;
  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;
  @override
  Future<void> stop(String playerId) async {
    if (throwStop) {
      throwStop = false;
      throw PlatformException(code: 'stop failed');
    }
  }

  @override
  Future<void> dispose(String playerId) async => disposed.complete();
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Audio audio;
  late SherpaOnnxTts tts;
  setUp(() {
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    tts = SherpaOnnxTts(modelDir: '/missing-model');
  });
  tearDown(() async {
    audio.throwStop = false;
    await audio.events.close();
  });

  test(
    'run cleanup contains a player stop failure after a model error',
    () async {
      final events = await tts.speak('Hello.').toList();
      audio.throwStop = true;

      await pumpEventQueue();

      expect(events.whereType<TtsError>(), hasLength(1));
      audio.throwStop = false;
      tts.dispose();
      await audio.disposed.future.timeout(const Duration(seconds: 1));
    },
  );

  test('dispose releases the player when stop fails', () async {
    await tts.speak('Hello.').drain<void>();
    await pumpEventQueue();
    audio.throwStop = true;

    tts.dispose();

    await audio.disposed.future.timeout(const Duration(seconds: 1));
  });
}
