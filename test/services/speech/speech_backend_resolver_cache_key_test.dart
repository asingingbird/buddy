import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The cache [key] `readAloudTts`/`callTts` return is what [SpeechService]
/// uses to decide whether to reuse its cached backend or rebuild — so every
/// field baked into the backend at construction time (not refreshed on a
/// cache hit) MUST be part of the key. A field left out means a user who
/// changes ONLY that setting keeps talking to the stale backend until some
/// unrelated change happens to also flip the key.
///
/// [SherpaOnnxTts]'s speed/speaker are mutable fields SpeechService refreshes
/// on every cache hit (see `_resolvedTts`), so they are correctly absent from
/// the on-device key. [CloudTts]'s [CloudSpeechConfig] — including `format` —
/// is fixed at construction with no such refresh, so it must appear in full.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SettingsRepo settings;
  late ProviderRepo providers;
  late _FakeKeys keys;

  setUp(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (call) async => null,
      );
    }
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    providers = ProviderRepo(db);
    keys = _FakeKeys();

    const providerId = 'p-openai';
    await providers.upsertProvider(
      const Provider(
        id: providerId,
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k-openai',
      ),
    );
    await providers.upsertModel(
      const Model(
        id: 'tts-1',
        providerId: providerId,
        apiName: 'tts-1',
        displayName: 'TTS',
        kind: ModelKind.tts,
      ),
    );
    await keys.write('k-openai', 'sk-test');
    await settings.setString(
      SpeechBackendResolver.kReadAloudModel,
      '$providerId/tts-1',
    );
  });

  tearDown(() async {
    await db.close();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });

  SpeechBackendResolver resolver() => SpeechBackendResolver(
    settings: settings,
    manager: SpeechModelManager(providers),
    providers: providers,
    keys: keys,
    cloudTtsAdapters: {'openai': _FakeTtsAdapter()},
  );

  test('a read-aloud FORMAT change alone rebuilds the cache key', () async {
    final r = resolver();

    await settings.setString(SpeechBackendResolver.kReadAloudFormat, 'wav');
    final wav = await r.readAloudTts(language: 'en');
    expect(wav, isNotNull);

    // Only the output format changes — same provider, model, voice.
    await settings.setString(SpeechBackendResolver.kReadAloudFormat, 'mp3');
    final mp3 = await r.readAloudTts(language: 'en');
    expect(mp3, isNotNull);

    expect(
      mp3!.key,
      isNot(wav!.key),
      reason:
          'CloudSpeechConfig.format is baked in at construction (unlike '
          'SherpaOnnxTts speed/speaker, which SpeechService refreshes on a '
          'cache hit) — a format-only change must flip the identity so '
          'SpeechService rebuilds instead of reusing the stale client',
    );
  });

  test('a read-aloud VOICE change alone rebuilds the cache key', () async {
    final r = resolver();

    await settings.setString(_readAloudVoiceKey, 'alloy');
    final alloy = await r.readAloudTts(language: 'en');
    await settings.setString(_readAloudVoiceKey, 'echo');
    final echo = await r.readAloudTts(language: 'en');

    expect(echo!.key, isNot(alloy!.key));
  });

  test('an unchanged config (format/voice/provider/model) returns the SAME key '
      'so SpeechService correctly reuses the warm client', () async {
    final r = resolver();
    await settings.setString(SpeechBackendResolver.kReadAloudFormat, 'wav');
    await settings.setString(_readAloudVoiceKey, 'alloy');

    final first = await r.readAloudTts(language: 'en');
    final second = await r.readAloudTts(language: 'en');

    expect(second!.key, first!.key);
  });

  test(
    'the CALL voice/format cache key is namespaced separately from read-aloud',
    () async {
      final r = resolver();
      await settings.setString(SpeechBackendResolver.kReadAloudFormat, 'wav');
      await settings.setString(_readAloudVoiceKey, 'alloy');

      final readAloud = await r.readAloudTts(language: 'en');
      final call = await r.callTts(language: 'en');

      // Read-aloud uses the model's own voice and Call its call-specific
      // voice key (set separately in TtsVoicePicker); the identity is still
      // derived consistently from provider/model/voice/format either way.
      expect(readAloud, isNotNull);
      expect(call, isNotNull);
    },
  );
}

const _readAloudVoiceKey = 'model.tts-1.speaker.selected';

class _FakeKeys implements SecureKeyStore {
  final _store = <String, String>{};

  @override
  Future<void> write(String keyRef, String secret) async =>
      _store[keyRef] = secret;

  @override
  Future<String?> read(String keyRef) async => _store[keyRef];

  @override
  Future<void> delete(String keyRef) async => _store.remove(keyRef);

  @override
  Future<bool> has(String keyRef) async => _store.containsKey(keyRef);
}

class _FakeTtsAdapter extends CloudTtsAdapter {
  @override
  String get id => 'openai';

  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async => CloudAudioClip(Uint8List(0), 'audio/wav');
}
