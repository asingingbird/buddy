// SPEECH-56 A (the owner, 2026-11-30): a read-aloud sentence whose request
// fails is asked for once more (after a 429's Retry-After, at most about
// 5 s); a Stop never is. If a sentence is still missing, one notice shows
// after the read and is kept in Notifications: "Some sentences couldn't be
// read aloud." / "有些句子未能朗读。". The on-device voice's rare skipped
// sentence counts the same way. Before, the read skipped it and ended as
// completed with no message.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/translate/translate_speech.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A player that finishes each clip as soon as it starts.
class _AudioPlatform extends AudioplayersPlatformInterface {
  final _events = <String, StreamController<AudioEvent>>{};
  int plays = 0;
  @override
  Future<void> create(String playerId) async =>
      _events[playerId] = StreamController<AudioEvent>.broadcast();
  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;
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
    plays++;
    scheduleMicrotask(
      () => _events[playerId]?.add(
        const AudioEvent(eventType: AudioEventType.complete),
      ),
    );
  }

  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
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

/// Answers each sentence with a clip, except that the request numbers in
/// [failing] fail with [failure].
class _Adapter extends CloudTtsAdapter {
  _Adapter(this.failing, {this.status = 503});
  final Set<int> failing;
  final int status;
  final asked = <String>[];
  @override
  String get id => 'fake';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    asked.add(text);
    if (failing.contains(asked.length)) {
      final request = RequestOptions(path: 'https://example.test/v1/audio');
      throw DioException(
        requestOptions: request,
        type: DioExceptionType.badResponse,
        response: Response<void>(requestOptions: request, statusCode: status),
      );
    }
    return CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav');
  }
}

/// List items: each is its own sentence.
const _reply =
    '- The first train leaves at six.\n'
    '- Do not take the ferry, it does not run on Sundays.\n'
    '- The museum opens at ten.';

CloudTts _cloud(CloudTtsAdapter adapter) => CloudTts(
  adapter: adapter,
  config: const CloudSpeechConfig(
    baseUrl: 'https://example.test',
    apiKey: 'k',
    apiName: 'model',
  ),
  backendId: 'cloud',
);

/// Kokoro's synthesizer: fails the segments in [failing] (1-based).
class _Synth extends SherpaTtsSynthesizer {
  _Synth(this.failing);
  final Set<int> failing;
  var calls = 0;
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async {
    calls++;
    if (failing.contains(calls)) {
      return SynthResult(id: calls, error: 'onnx failed');
    }
    return SynthResult(
      id: calls,
      samples: Float32List.fromList(List.filled(240, 0.1)),
      sampleRate: 24000,
    );
  }
}

class _Settings implements SettingsRepo {
  @override
  Future<bool?> getBool(String key) async => false;
  @override
  Future<String?> getString(String key) async => null;
  @override
  Future<void> setString(String key, String value) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A speech service whose read ends with [ending].
class _Speech implements SpeechService {
  _Speech(this.ending);
  final TtsEvent ending;
  @override
  String detectReadAloudLanguage(String text) => 'en';
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');
  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) => Stream.fromIterable([const TtsStarted(), ending]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    await deleteBuddyTempDir();
    AudioplayersPlatformInterface.instance = _AudioPlatform();
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    directory = await Directory.systemTemp.createTemp('tts_skipped_');
    PathProviderPlatform.instance = _Paths(directory.path);
  });
  tearDown(() async {
    await deleteBuddyTempDir();
    await directory.delete(recursive: true);
  });

  group('a cloud voice', () {
    test('asks once more for a sentence that failed, and reads it', () async {
      final adapter = _Adapter({2});
      final tts = _cloud(adapter);
      addTearDown(tts.dispose);

      final events = await tts.speak(_reply).toList();

      expect(adapter.asked, hasLength(4));
      expect(
        adapter.asked.where((t) => t.contains('ferry')),
        hasLength(2),
        reason: 'the failed sentence was asked for again',
      );
      expect(events.last, isA<TtsCompleted>());
      expect((events.last as TtsCompleted).skipped, 0);
    });

    test('a sentence that fails twice is counted for the notice', () async {
      final adapter = _Adapter({2, 4});
      final tts = _cloud(adapter);
      addTearDown(tts.dispose);

      final events = await tts.speak(_reply).toList();

      expect(events.whereType<TtsError>(), isEmpty);
      expect((events.last as TtsCompleted).skipped, 1);
    });

    test('a refused sentence is not asked for again', () async {
      final adapter = _Adapter({2}, status: 401);
      final tts = _cloud(adapter);
      addTearDown(tts.dispose);

      final events = await tts.speak(_reply).toList();

      expect(adapter.asked, hasLength(3));
      expect((events.last as TtsCompleted).skipped, 1);
    });

    test('a Stop while a sentence waits to be asked again asks nothing '
        'more', () async {
      final adapter = _Adapter({1});
      final tts = _cloud(adapter);
      addTearDown(tts.dispose);
      final events = <TtsEvent>[];
      final done = Completer<void>();
      tts.speak('The only sentence.').listen(events.add, onDone: done.complete);
      while (adapter.asked.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }

      await tts.stop();
      await done.future;
      await Future<void>.delayed(kSpeechRetryPause);

      expect(adapter.asked, hasLength(1));
      expect(events.last, isA<TtsCancelled>());
    });
  });

  test('the on-device voice counts a sentence that made no sound', () async {
    await File('${directory.path}/model.onnx').writeAsBytes(Uint8List(110000));
    await File('${directory.path}/tokens.txt').writeAsString('tokens');
    await File('${directory.path}/voices.bin').writeAsString('voices');
    final tts = SherpaOnnxTts(
      modelDir: directory.path,
      synthesizer: _Synth({2}),
    );
    addTearDown(tts.dispose);

    final events = await tts.speak(_reply).toList();

    expect(events.last, isA<TtsCompleted>());
    expect((events.last as TtsCompleted).skipped, 1);
  });

  for (final (name, l10n, words) in [
    ('en', AppLocalizationsEn(), "Some sentences couldn't be read aloud."),
    ('zh', AppLocalizationsZh(), '有些句子未能朗读。'),
  ]) {
    group('the notice ($name)', () {
      ProviderContainer container(TtsEvent ending) {
        final c = ProviderContainer(
          overrides: [
            speechServiceProvider.overrideWithValue(_Speech(ending)),
            settingsRepoProvider.overrideWithValue(_Settings()),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(c.dispose);
        return c;
      }

      test('Chat says it once after a read that left a sentence out, and '
          'keeps it in Notifications', () async {
        final c = container(const TtsCompleted(skipped: 1));
        await c.read(voiceStatusProvider.notifier).read('m', _reply);
        await pumpEventQueue();

        final saved = c.read(notificationServiceProvider);
        expect(saved.map((n) => n.message), [words]);
        expect(saved.single.level, NotificationLevel.warning);
        expect(c.read(voiceStatusProvider).isActive, isFalse);
      });

      test('Chat says nothing after a whole read', () async {
        final c = container(const TtsCompleted());
        await c.read(voiceStatusProvider.notifier).read('m', _reply);
        await pumpEventQueue();

        expect(c.read(notificationServiceProvider), isEmpty);
      });

      testWidgets('Translate (and OCR, Scribe, Lookup) says it after the '
          'read', (tester) async {
        final c = container(const TtsCompleted(skipped: 2));
        late WidgetRef seam;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  seam = ref;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          final done = Completer<void>();
          await speakTranslateText(
            seam,
            'Bonjour. Au revoir.',
            localeId: 'fr',
            isCurrent: () => true,
            onUnavailable: () => fail('unavailable'),
            onDone: done.complete,
            onError: (error) => fail('$error'),
          );
          await done.future;
        });

        final saved = c.read(notificationServiceProvider);
        expect(saved.map((n) => n.message), [words]);
        expect(saved.single.level, NotificationLevel.warning);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 9));
      });
    });
  }
}
