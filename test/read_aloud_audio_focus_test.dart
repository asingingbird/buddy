// SPEECH-57.3 A (the owner, 2026-11-30): on Android, read-aloud asks for
// short audio focus that lets other audio duck, so music gets quieter during
// the read and comes back after it (it took the audio package's default
// permanent focus, which stopped the music for good). If another app takes
// the focus, the read ends as Stop ends it, instead of waiting in silence:
// the audio package pauses the player by itself and tells Buddy nothing, so
// a clip whose position stands still while Buddy waits for its end is taken
// as halted. Both read-aloud voices, the cloud one and Kokoro.
import 'dart:async';
import 'dart:io';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/read_aloud_focus.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A player that records the audio contexts it is given and, per test,
/// either finishes each clip at once or plays it without end, its position
/// moving or standing still.
class _AudioPlatform extends AudioplayersPlatformInterface {
  final _events = <String, StreamController<AudioEvent>>{};
  final contexts = <AudioContext>[];
  var stops = 0;
  var resumes = 0;

  /// Whether a clip finishes as soon as it starts.
  bool completes = true;

  /// Whether the position moves while a clip plays (it stands still once
  /// another app took the focus).
  bool moving = true;
  var _position = 0;

  @override
  Future<void> create(String playerId) async =>
      _events[playerId] = StreamController<AudioEvent>.broadcast();
  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async =>
      contexts.add(ctx);
  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async => _events[playerId]!.add(
    const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
  );
  @override
  Future<void> resume(String playerId) async {
    resumes++;
    if (!completes) return;
    scheduleMicrotask(
      () => _events[playerId]?.add(
        const AudioEvent(eventType: AudioEventType.complete),
      ),
    );
  }

  @override
  Future<void> stop(String playerId) async => stops++;
  @override
  Future<int?> getCurrentPosition(String playerId) async =>
      moving ? _position += 50 : 1200;
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<void> dispose(String playerId) async =>
      _events.remove(playerId)?.close();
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
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Adapter extends CloudTtsAdapter {
  var asked = 0;
  @override
  String get id => 'fake';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    asked++;
    return CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav');
  }
}

class _Synth extends SherpaTtsSynthesizer {
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async => SynthResult(
    id: 1,
    samples: Float32List.fromList(List.filled(240, 0.1)),
    sampleRate: 24000,
  );
}

const _reply = '- The first sentence.\n- The second sentence.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _AudioPlatform audio;

  setUp(() async {
    await deleteBuddyTempDir();
    audio = _AudioPlatform();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('tts_focus_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await File('${directory.path}/model.onnx').writeAsBytes(Uint8List(110000));
    await File('${directory.path}/tokens.txt').writeAsString('tokens');
    await File('${directory.path}/voices.bin').writeAsString('voices');
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  final voices = <String, TtsBackend Function(String dir)>{
    'the cloud voice': (_) => CloudTts(
      adapter: _Adapter(),
      config: const CloudSpeechConfig(
        baseUrl: 'https://example.test',
        apiKey: 'k',
        apiName: 'model',
      ),
      backendId: 'cloud',
    ),
    'Kokoro': (dir) => SherpaOnnxTts(modelDir: dir, synthesizer: _Synth()),
  };

  for (final MapEntry(key: name, value: make) in voices.entries) {
    group(name, () {
      test('asks Android for short focus that lets other audio duck', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final tts = make(directory.path);
        addTearDown(tts.dispose);

        final events = await tts.speak(_reply).toList();

        expect(events.last, isA<TtsCompleted>());
        expect(audio.contexts, hasLength(2), reason: 'one per sentence');
        for (final ctx in audio.contexts) {
          expect(
            ctx.android.audioFocus,
            AndroidAudioFocus.gainTransientMayDuck,
          );
          // Only the focus changes: the read stays media, as before.
          expect(ctx.android.usageType, AndroidUsageType.media);
          expect(ctx.android.audioMode, AndroidAudioMode.normal);
          expect(ctx.android.isSpeakerphoneOn, isFalse);
        }
      });

      for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
        test('leaves ${platform.name}\'s audio session as it is', () async {
          debugDefaultTargetPlatformOverride = platform;
          final tts = make(directory.path);
          addTearDown(tts.dispose);

          await tts.speak(_reply).toList();

          expect(audio.contexts, isEmpty);
        });
      }

      test('a clip that stands still (another app took the audio) ends the '
          'read as Stop does', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        audio
          ..completes = false
          ..moving = false;
        final tts = make(directory.path);
        addTearDown(tts.dispose);

        final events = await tts
            .speak(_reply)
            .toList()
            .timeout(kReadAloudHaltAfter * 3);

        expect(events.last, isA<TtsCancelled>());
        expect(events.whereType<TtsError>(), isEmpty);
        expect(audio.resumes, 1, reason: 'the next sentence never started');
        expect(audio.stops, greaterThan(0), reason: 'the player stopped');
      });

      test('a clip that keeps playing is waited for', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        audio.completes = false;
        final tts = make(directory.path);
        addTearDown(tts.dispose);
        final events = <TtsEvent>[];
        final sub = tts.speak(_reply).listen(events.add);
        addTearDown(sub.cancel);

        await Future<void>.delayed(kReadAloudHaltAfter * 1.5);

        expect(events.whereType<TtsCancelled>(), isEmpty);
        expect(events.whereType<TtsCompleted>(), isEmpty);
        await tts.stop();
      });
    });
  }
}
