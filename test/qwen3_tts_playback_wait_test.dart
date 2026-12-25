import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A read of several chunks plays them one after another: the next chunk
/// starts once the player reports the clip before it complete, and not
/// before. SherpaOnnxTts waits on audioplayers' onPlayerComplete for this
/// (`_playSamples`); the cloud clips' wait, the same, is covered in
/// cloud_clip_player_stop_test.
///
/// Named for the Qwen backend it was first written for (since removed),
/// when it tested a copy of the wait defined in this file, not the app's.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _Audio audio;
  late SherpaOnnxTts tts;
  setUp(() async {
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('tts_playback_wait_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await File('${directory.path}/model.onnx').writeAsBytes(Uint8List(110000));
    await File('${directory.path}/tokens.txt').writeAsString('tokens');
    await File('${directory.path}/voices.bin').writeAsString('voices');
    tts = SherpaOnnxTts(modelDir: directory.path, synthesizer: _Synth());
  });
  tearDown(() async {
    tts.dispose();
    await pumpEventQueue();
    await audio.events.close();
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  /// Waits in real time (the run polls while a clip plays) until [n] clips
  /// have started, for at most 5 seconds, and returns how many have.
  Future<int> playsReaching(int n) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (audio.plays < n && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return audio.plays;
  }

  test('later chunks advance once the player reports each clip complete, '
      'and not before', () async {
    final events = <TtsEvent>[];
    final done = Completer<void>();
    tts
        .speak('The first paragraph.\n\nThe second paragraph.')
        .listen(events.add, onDone: done.complete);

    expect(await playsReaching(1), 1);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(audio.plays, 1, reason: 'the first clip still plays');

    audio.complete();
    expect(await playsReaching(2), 2, reason: 'its end starts the second');
    expect(events.whereType<TtsCompleted>(), isEmpty);

    audio.complete();
    await done.future.timeout(const Duration(seconds: 2));
    expect(events.whereType<TtsCompleted>(), hasLength(1));
    expect(events.whereType<TtsError>(), isEmpty);
  });
}

class _Synth extends SherpaTtsSynthesizer {
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async => SynthResult(id: 1, samples: Float32List(160), sampleRate: 16000);
}

class _Audio extends AudioplayersPlatformInterface {
  final events = StreamController<AudioEvent>.broadcast();
  int plays = 0;

  /// The clip playing now plays to its end.
  void complete() =>
      events.add(const AudioEvent(eventType: AudioEventType.complete));

  @override
  Stream<AudioEvent> getEventStream(String playerId) => events.stream;
  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async => events.add(
    const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
  );
  @override
  Future<void> resume(String playerId) async => plays++;
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationCachePath() async => path;
}
