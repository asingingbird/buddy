import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAudioPlatform extends AudioplayersPlatformInterface {
  final Map<String, StreamController<AudioEvent>> _events = {};

  @override
  Future<void> create(String playerId) async {
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    await _events.remove(playerId)?.close();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]?.stream ?? const Stream.empty();

  @override
  Future<void> stop(String playerId) async {}
  @override
  Future<void> resume(String playerId) async {}
  @override
  Future<void> pause(String playerId) async {}
  @override
  Future<void> release(String playerId) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double rate) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode mode) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode mode) async {}
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {}
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _FakeGlobalAudioPlatform extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
}

class _RecordingSpeechAdapter implements CloudTtsAdapter {
  final speeds = <double?>[];
  @override
  String get id => 'recording';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig config, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    speeds.add(config.speed);
    // Refused, as a rejected key is: a sentence that may pass would be
    // asked for once more (SPEECH-56 A), sending its speed twice.
    final request = RequestOptions(path: 'https://example.com/audio');
    throw DioException(
      requestOptions: request,
      type: DioExceptionType.badResponse,
      response: Response<void>(requestOptions: request, statusCode: 401),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpeechKeys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'key';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AudioplayersPlatformInterface.instance = _FakeAudioPlatform();
  GlobalAudioplayersPlatformInterface.instance = _FakeGlobalAudioPlatform();

  group('SET-06: Cloud TTS speed', () {
    test(
      'Call and Read with the same cloud voice keep independent speed identities',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final providers = ProviderRepo(db);
        final settings = SettingsRepo(db);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'cloud',
            name: 'Cloud',
            kind: ProviderKind.openai,
            baseUrl: 'https://example.com',
            keyRef: 'key',
            extraHeaders: {'x-voice-vendor': 'openai'},
          ),
        );
        await providers.upsertModel(
          const ent.Model(
            id: 'tts',
            providerId: 'cloud',
            apiName: 'tts-1',
            displayName: 'Voice',
            kind: ModelKind.tts,
          ),
        );
        await settings.setString(
          SpeechBackendResolver.kReadAloudModel,
          'cloud/tts',
        );
        await settings.setString(SpeechBackendResolver.kTtsSpeed, '1.0');
        await settings.setString(SpeechBackendResolver.kCallTtsSpeed, '1.75');
        final resolver = SpeechBackendResolver(
          settings: settings,
          manager: SpeechModelManager(providers),
          providers: providers,
          keys: _SpeechKeys(),
          cloudTtsAdapters: {'openai': _RecordingSpeechAdapter()},
        );
        final read = (await resolver.readAloudTts())!;
        final call = (await resolver.callTts())!;
        expect(read.key, isNot(call.key));
        expect(read.backend.speed, 1.0);
        expect(call.backend.speed, 1.75);
      },
    );
    test(
      'warm cloud voice sends refreshed speed on the next synthesis',
      () async {
        final adapter = _RecordingSpeechAdapter();
        CloudTts voice(double speed) => CloudTts(
          adapter: adapter,
          backendId: 'test',
          config: CloudSpeechConfig(
            baseUrl: 'https://example.com',
            apiKey: 'key',
            apiName: 'tts-1',
            speed: speed,
          ),
        );
        final warm = voice(1.0);
        await warm.speak('First sentence.').drain<void>();
        warm.refreshFrom(voice(1.5));
        await warm.speak('Second sentence.').drain<void>();
        expect(adapter.speeds, [1.0, 1.5]);
      },
    );
    test('CloudSpeechConfig carries speed and copyWith preserves it', () {
      const cfg = CloudSpeechConfig(
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'key',
        apiName: 'tts-1',
        speed: 1.5,
      );
      expect(cfg.speed, 1.5);

      final updated = cfg.copyWith(speed: 2.0);
      expect(updated.speed, 2.0);
      expect(updated.apiName, 'tts-1');
      // A change to anything else keeps the speed.
      expect(cfg.copyWith(voice: 'alloy').speed, 1.5);
    });

    test('CloudTts updates parameters with speed', () {
      final backend = CloudTts(
        adapter: OpenAiSpeechAdapter(),
        config: const CloudSpeechConfig(
          baseUrl: 'https://api.openai.com/v1',
          apiKey: 'key',
          apiName: 'tts-1',
          speed: 1.0,
        ),
        backendId: 'test-backend',
      );

      expect(backend.speed, 1.0);
      backend.updateParameters(speed: 1.25);
      expect(backend.speed, 1.25);
    });
  });

  group('SET-10: Local tag protection', () {
    test('built-in Local tag cannot be deleted via controller', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      // Verify the Local tag is present.
      var state = await container.read(providersControllerProvider.future);
      expect(
        state.tags.any((t) => t.id == ent.kLocalTagId),
        isTrue,
        reason: 'Local tag should be seeded',
      );

      // Attempt to delete the Local tag.
      await ctl.deleteTag(ent.kLocalTagId);

      // Verify the Local tag is still present.
      state = await container.read(providersControllerProvider.future);
      expect(
        state.tags.any((t) => t.id == ent.kLocalTagId),
        isTrue,
        reason: 'Local tag must be protected from deletion',
      );
    });
  });
}
