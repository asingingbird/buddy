import 'dart:async';
import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The ORT gate, at the level the UI actually consumes: [SpeechService].
///
/// Two properties matter here, and neither is provable from the OCR/message
/// tests in `ort_gate_test.dart`:
///
///  1. On a host that can't load ORT, on-device voice reports
///     [SpeechRemedy.unsupported] — NOT `downloadModel`, which would send the
///     user to download a model that can never run.
///  2. A configured CLOUD voice keeps working. This is the entire reason the
///     gate is a runtime check instead of a raised deployment target; if cloud
///     broke too, gating would buy nothing over refusing to launch.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SettingsRepo settings;
  late ProviderRepo providers;
  late _FakeKeys keys;
  late Directory support;
  late PathProviderPlatform originalPathProvider;

  setUp(() {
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
    originalPathProvider = PathProviderPlatform.instance;
    support = Directory.systemTemp.createTempSync('kokoro-routing');
    PathProviderPlatform.instance = _FakePathProvider(support.path);
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    providers = ProviderRepo(db);
    keys = _FakeKeys();
  });
  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
    PathProviderPlatform.instance = originalPathProvider;
    support.deleteSync(recursive: true);
  });

  SpeechService serviceWith({
    required bool ortAvailable,
    bool microphone = true,
  }) {
    OrtSupport.debugOverride(ortAvailable);
    return SpeechService(
      resolver: SpeechBackendResolver(
        settings: settings,
        manager: SpeechModelManager(providers),
        providers: providers,
        keys: keys,
        cloudSttAdapters: {'openai': _FakeSttAdapter()},
        cloudTtsAdapters: {'openai': _FakeTtsAdapter()},
      ),
      settings: settings,
      audioSource: _FakeAudio(),
      hasInputDevice: () async => microphone,
    );
  }

  /// Configures a usable cloud STT+TTS voice: provider + models + stored key,
  /// with both prefs pointing at the cloud refs.
  Future<void> configureCloudVoice() async {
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
        id: 'whisper-1',
        providerId: providerId,
        apiName: 'whisper-1',
        displayName: 'Whisper',
        kind: ModelKind.stt,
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
      SpeechBackendResolver.kDictationModel,
      '$providerId/whisper-1',
    );
    await settings.setString(
      SpeechBackendResolver.kReadAloudModel,
      '$providerId/tts-1',
    );
  }

  group('without ORT, on-device voice names the real cause', () {
    test(
      'STT reports unsupported, not a download prompt that cannot help',
      () async {
        final svc = serviceWith(ortAvailable: false);

        final avail = await svc.sttAvailability();

        expect(avail.isAvailable, isFalse);
        expect(
          avail.remedy,
          SpeechRemedy.unsupported,
          reason: 'downloadModel would send the user on a pointless errand',
        );
      },
    );

    test('TTS reports unsupported too', () async {
      final svc = serviceWith(ortAvailable: false);

      final avail = await svc.ttsAvailability();

      expect(avail.isAvailable, isFalse);
      expect(avail.remedy, SpeechRemedy.unsupported);
    });

    test('with ORT the SAME empty setup asks for a download instead — so the '
        'remedy tracks the actual cause', () async {
      final svc = serviceWith(ortAvailable: true);

      expect((await svc.sttAvailability()).remedy, SpeechRemedy.downloadModel);
      expect((await svc.ttsAvailability()).remedy, SpeechRemedy.downloadModel);
    });
  });

  group('cloud voice survives the gate — the reason it is a runtime check', () {
    test(
      'a configured cloud STT stays available with ORT unavailable',
      () async {
        await configureCloudVoice();
        final svc = serviceWith(ortAvailable: false);

        final avail = await svc.sttAvailability();

        expect(
          avail.isAvailable,
          isTrue,
          reason: 'cloud STT needs no ONNX Runtime',
        );
        expect(avail.backendId, 'cloud');
      },
    );

    test(
      'a configured cloud TTS stays available with ORT unavailable',
      () async {
        await configureCloudVoice();
        final svc = serviceWith(ortAvailable: false);

        final avail = await svc.ttsAvailability();

        expect(avail.isAvailable, isTrue);
        expect(avail.backendId, 'cloud');
      },
    );

    test(
      'a cloud voice missing its key still says addCloudKey, not unsupported '
      '— the gate must not mask an unrelated cause',
      () async {
        await configureCloudVoice();
        await keys.delete('k-openai');
        final svc = serviceWith(ortAvailable: false);

        expect((await svc.sttAvailability()).remedy, SpeechRemedy.addCloudKey);
        expect((await svc.ttsAvailability()).remedy, SpeechRemedy.addCloudKey);
      },
    );

    test('with no microphone connected, voice input says so even with a ready '
        'cloud model, while read-aloud is unaffected', () async {
      await configureCloudVoice();
      final svc = serviceWith(ortAvailable: true, microphone: false);

      expect(
        (await svc.sttAvailability()).remedy,
        SpeechRemedy.connectMicrophone,
      );
      expect((await svc.ttsAvailability()).isAvailable, isTrue);
    });
  });

  group('the resolver never hands out a sherpa backend without ORT', () {
    test('every on-device build path returns null (the dylib would abort the '
        'process, so this is a safety property, not a nicety)', () async {
      OrtSupport.debugOverride(false);
      final resolver = SpeechBackendResolver(
        settings: settings,
        manager: SpeechModelManager(providers),
        providers: providers,
        keys: keys,
      );

      expect(await resolver.dictationStt(), isNull);
      expect(await resolver.liveStt(), isNull);
      expect(await resolver.readAloudTts(), isNull);
      expect(await resolver.effectiveReadAloudModelId(), isNull);
      // An installed model must not be advertised as usable.
      expect(await resolver.hasAnyStt(), isFalse);
      expect(await resolver.hasAnyTts(), isFalse);
    });
  });

  test('installed Kokoro reads English; other detected languages need a cloud '
      'voice', () async {
    OrtSupport.debugOverride(true);
    const modelId = 'sherpa-kokoro-multi-lang-v1_0';
    const subpath = 'speech_models/kokoro-multi-lang-v1_0';
    final dir = Directory('${support.path}/$subpath')
      ..createSync(recursive: true);
    File('${dir.path}/model.onnx').writeAsBytesSync(List.filled(100 * 1024, 0));
    File('${dir.path}/tokens.txt').writeAsStringSync('tokens');
    File('${dir.path}/voices.bin').writeAsStringSync('voices');
    await providers.upsertDownload(
      ModelDownload(
        modelId: modelId,
        downloadUrl: 'https://example.invalid/kokoro.tar.bz2',
        extractSubpath: subpath,
        status: ModelDownloadStatus.ready,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final svc = serviceWith(ortAvailable: true);

    for (final (language, text) in [
      ('en', 'The weather is beautiful and I am happy to see you today.'),
      ('es', 'Hola, ¿cómo estás? Me alegra mucho verte hoy en la ciudad.'),
      ('fr', 'Bonjour tout le monde, je suis très heureuse de vous voir.'),
      ('hi', 'यह एक सुंदर दिन है और मैं बहुत खुश हूँ।'),
      ('it', 'Ciao a tutti, oggi è una bellissima giornata.'),
      ('ja', 'こんにちは、今日はお元気ですか？'),
      ('pt', 'Olá, tudo bem? Hoje vamos conversar sobre música com os amigos.'),
      ('zh', '今天天气很好，我很高兴见到你。'),
    ]) {
      final detected = svc.detectReadAloudLanguage(text);
      final availability = await svc.ttsAvailability(language: detected);
      expect(detected, language, reason: text);
      if (language == 'en') {
        expect(availability.backendId, 'on-device');
      } else {
        expect(availability.isAvailable, isFalse, reason: language);
        expect(
          availability.remedy,
          SpeechRemedy.useCloudVoice,
          reason: language,
        );
      }
    }
  });

  test('a saved voice that is no longer offered falls back to Heart', () async {
    final svc = serviceWith(ortAvailable: true);
    // Emma (21) was a British voice; Puck (18) is still offered.
    await settings.setString('voice.tts.speaker.en', '21');
    await settings.setString('call.tts.speaker.en', '18');

    expect(await svc.ttsSpeakerPref(), kDefaultKokoroSpeaker);
    expect(await settings.getString('voice.tts.speaker.en'), isNull);
    expect(await svc.callTtsSpeakerPref(), 18);
    expect(await settings.getString('call.tts.speaker.en'), '18');
  });
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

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

class _FakeSttAdapter extends CloudSttAdapter {
  @override
  String get id => 'openai';

  @override
  bool get streaming => false;

  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) => const Stream.empty();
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
  }) async => throw UnimplementedError('availability only');
}

class _FakeAudio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;
}
