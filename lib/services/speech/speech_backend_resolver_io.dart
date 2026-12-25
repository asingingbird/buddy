import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/log.dart';
import '../../core/ort_support.dart';
import '../../data/repos/provider_repo.dart';
import '../../data/repos/settings_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../../domain/entities/provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speaker.dart';
import '../../features/call/call_voices.dart';
import 'cloud/cloud_speech_adapter.dart';
import 'cloud/cloud_stt.dart';
import 'cloud/cloud_tts.dart';
import 'kokoro_languages.dart';
import 'models/speech_model_catalog.dart';
import 'models/speech_model_manager.dart';
import 'sherpa_init.dart';
import 'sherpa_onnx_stt.dart';
import 'sherpa_onnx_tts.dart';
import 'stt_backend.dart';
import 'tts_backend.dart';

/// The cloud-selection state of a speech use-case, for availability checks.
enum CloudSelection { none, ready, needsKey, misconfigured }

/// Resolves the on-device speech backend to use for a given capability + use
/// case, by reading the per-use-case model preference (AppMeta) and checking
/// that the chosen model is actually downloaded ([SpeechModelManager]).
class SpeechBackendResolver {
  // Public named params intentionally map to private fields, which initialising
  // formals cannot express.
  // ignore_for_file: prefer_initializing_formals
  SpeechBackendResolver({
    required SettingsRepo settings,
    required SpeechModelManager manager,
    required ProviderRepo providers,
    required SecureKeyStore keys,
    Map<String, CloudTtsAdapter> cloudTtsAdapters = const {},
    Map<String, CloudSttAdapter> cloudSttAdapters = const {},
  }) : _settings = settings,
       _manager = manager,
       _providers = providers,
       _keys = keys,
       _cloudTtsAdapters = cloudTtsAdapters,
       _cloudSttAdapters = cloudSttAdapters {
    _manager.beforeDelete.add(releaseStt);
  }

  final SettingsRepo _settings;
  final SpeechModelManager _manager;
  final ProviderRepo _providers;
  final SecureKeyStore _keys;

  /// Cloud vendor adapters, keyed by vendor id ('openai', 'elevenlabs',
  /// 'deepgram'). Empty when no cloud support is wired.
  final Map<String, CloudTtsAdapter> _cloudTtsAdapters;
  final Map<String, CloudSttAdapter> _cloudSttAdapters;

  /// Cached dictation STT backend + the key it was built for. Reused across
  /// turns so the SherpaOnnxStt keeps its WARM recognizer isolate (a fresh
  /// instance per turn would cold-load the model every time — the ~2.3s
  /// "engine cold load" seen on every phrase). Rebuilt only when the chosen
  /// model or accel provider changes.
  SherpaOnnxStt? _dictationBackend;
  String? _dictationKey;
  SherpaOnnxStt? _liveBackend;
  String? _liveKey;

  Future<void> releaseStt() async {
    final dictation = _dictationBackend;
    final live = _liveBackend;
    _dictationBackend = null;
    _dictationKey = null;
    _liveBackend = null;
    _liveKey = null;
    await dictation?.cancel();
    await dictation?.dispose();
    await live?.cancel();
    await live?.dispose();
  }

  Future<void> dispose() async {
    _manager.beforeDelete.remove(releaseStt);
    await releaseStt();
  }

  static const kDictationModel = 'voice.stt.dictation.model';
  static const kLiveModel = 'voice.stt.live.model';
  static const kReadAloudModel = 'voice.tts.readaloud.model';
  static const kTtsSpeed = 'voice.tts.speed';
  static const kCallTtsSpeed = 'call.tts.speed';
  static const kCallTtsVoicePrefix = 'call.tts.voice';
  static const kCallTtsSpeakerPrefix = 'call.tts.speaker';

  String _provider() => sherpaProvider();

  static const kReadAloudFormat = 'voice.tts.readaloud.format';
  static const kDictationLanguage = 'voice.stt.dictation.language';
  static const kLiveLanguage = 'voice.stt.live.language';

  static ({String providerId, String modelId})? parseCloudRef(String? value) {
    if (value == null || value.isEmpty) return null;
    final slash = value.indexOf('/');
    if (slash < 0) return null;
    final providerId = value.substring(0, slash);
    if (providerId == kLocalProviderId) {
      return null;
    }
    final modelId = value.substring(slash + 1);
    if (modelId.isEmpty) return null;
    return (providerId: providerId, modelId: modelId);
  }

  /// The voice read-aloud sends for cloud TTS model [modelId]: the voice picked
  /// for that model, else its first imported speaker, else null (the adapter's
  /// default). Each model keeps its own voice because voice ids are vendor- and
  /// model-specific: one model's voice sent to another is a 400.
  static Future<String?> readAloudVoiceOf(
    SettingsRepo settings,
    String modelId,
  ) async {
    final selected = await settings.getString(
      'model.$modelId.speaker.selected',
    );
    if (selected != null && selected.isNotEmpty) return selected;
    final speakers = Speaker.parseList(
      await settings.getString('model.$modelId.speakers'),
    );
    return speakers.firstOrNull?.voiceId;
  }

  static String vendorId(Provider provider) {
    final explicit = provider.extraHeaders['x-voice-vendor'];
    if (explicit != null && explicit.isNotEmpty) return explicit.toLowerCase();
    final host = Uri.tryParse(provider.baseUrl)?.host.toLowerCase() ?? '';
    if (host.contains('elevenlabs')) return 'elevenlabs';
    if (host.contains('deepgram')) return 'deepgram';
    return 'openai';
  }

  Future<({Provider provider, Model model, String key})?> _resolveCloud(
    String prefKey,
    ModelKind kind,
  ) async {
    final ref = parseCloudRef(await _settings.getString(prefKey));
    if (ref == null) return null;
    final models = await _providers.modelsOfKind(kind);
    Model? model;
    for (final m in models) {
      if (m.id == ref.modelId && m.providerId == ref.providerId) {
        model = m;
        break;
      }
    }
    if (model == null) return null;
    Provider? provider;
    for (final p in await _providers.allProviders()) {
      if (p.id == ref.providerId) {
        provider = p;
        break;
      }
    }
    if (provider == null || !provider.enabled) return null;
    final key = await _keys
        .read(provider.keyRef)
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
    if (key == null || key.isEmpty) return null;
    return (provider: provider, model: model, key: key);
  }

  Future<SttBackend?> _cloudStt(String prefKey) async {
    final r = await _resolveCloud(prefKey, ModelKind.stt);
    if (r == null) return null;
    final vendor = vendorId(r.provider);
    final adapter = _cloudSttAdapters[vendor];
    if (adapter == null) return null;
    final lang = await _settings.getString(
      prefKey == kLiveModel ? kLiveLanguage : kDictationLanguage,
    );
    return CloudStt(
      adapter: adapter,
      backendId: 'cloud:$vendor/${r.model.id}',
      config: CloudSpeechConfig(
        baseUrl: r.provider.baseUrl,
        providerKind: r.provider.kind,
        apiKey: r.key,
        apiName: r.model.apiName,
        extraHeaders: r.provider.extraHeaders,
        language: lang,
      ),
    );
  }

  Future<({TtsBackend backend, String key, String modelId})?> _cloudTts(
    String prefKey, {
    String? voiceKeyPrefix,
    String? speedKey,
  }) async {
    final r = await _resolveCloud(prefKey, ModelKind.tts);
    if (r == null) return null;
    final vendor = vendorId(r.provider);
    final adapter = _cloudTtsAdapters[vendor];
    if (adapter == null) return null;
    final voice = voiceKeyPrefix == null
        ? await readAloudVoiceOf(_settings, r.model.id)
        : await _settings.getString('$voiceKeyPrefix.${r.model.id}');
    final format = await _settings.getString(kReadAloudFormat);
    final speed = speedKey != null ? await _settings.getDouble(speedKey) : null;
    final backend = CloudTts(
      adapter: adapter,
      backendId: 'cloud:$vendor/${r.model.id}',
      config: CloudSpeechConfig(
        baseUrl: r.provider.baseUrl,
        providerKind: r.provider.kind,
        apiKey: r.key,
        apiName: r.model.apiName,
        extraHeaders: r.provider.extraHeaders,
        voice: (voice != null && voice.isNotEmpty) ? voice : null,
        format: (format != null && format.isNotEmpty) ? format : 'wav',
        speed: speed,
      ),
    );
    final fingerprint = sha256
        .convert(
          utf8.encode(
            '${r.provider.baseUrl}\u0000${r.key}\u0000${r.model.apiName}\u0000'
            '${jsonEncode(Map<String, String>.fromEntries(r.provider.extraHeaders.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))}',
          ),
        )
        .toString();
    final key =
        'cloud:$speedKey:${r.provider.id}/${r.model.id}/${voice ?? ''}/'
        '${format ?? ''}/$fingerprint';
    return (backend: backend, key: key, modelId: r.model.id);
  }

  Future<CloudSelection> cloudSelection(
    String prefKey,
    ModelKind kind, {
    bool requireKey = true,
  }) async {
    final ref = parseCloudRef(await _settings.getString(prefKey));
    if (ref == null) return CloudSelection.none;
    final models = await _providers.modelsOfKind(kind);
    final hasModel = models.any(
      (m) => m.id == ref.modelId && m.providerId == ref.providerId,
    );
    if (!hasModel) return CloudSelection.misconfigured;
    Provider? provider;
    for (final p in await _providers.allProviders()) {
      if (p.id == ref.providerId) provider = p;
    }
    if (provider == null || !provider.enabled) {
      return CloudSelection.misconfigured;
    }
    final vendor = vendorId(provider);
    final hasAdapter = kind == ModelKind.tts
        ? _cloudTtsAdapters.containsKey(vendor)
        : _cloudSttAdapters.containsKey(vendor);
    if (!hasAdapter) return CloudSelection.misconfigured;
    if (!requireKey) return CloudSelection.ready;
    final key = await _keys.read(provider.keyRef);
    if (key == null || key.isEmpty) return CloudSelection.needsKey;
    return CloudSelection.ready;
  }

  Future<CloudSelection> effectiveSttCloudSelection({
    String? language,
    bool live = false,
  }) async {
    if (!live) return cloudSelection(kDictationModel, ModelKind.stt);
    final selected = await cloudSelection(kLiveModel, ModelKind.stt);
    if (selected == CloudSelection.ready ||
        selected == CloudSelection.needsKey) {
      return selected;
    }
    final code = language?.split('-').first.toLowerCase();
    if (OrtSupport.isAvailable &&
        (code == null || code.isEmpty || code == 'en')) {
      final streaming = await _chosenInstalledId(
        prefKey: kLiveModel,
        kind: ModelKind.stt,
        streaming: true,
      );
      if (streaming != null &&
          await _manager.installedDirFor(streaming) != null) {
        return CloudSelection.none;
      }
    }
    final choice = await _batchSttChoice(language: language, live: true);
    if (choice.liveOverride) return CloudSelection.none;
    return cloudSelection(kDictationModel, ModelKind.stt);
  }

  Future<String?> _chosenInstalledId({
    required String prefKey,
    required ModelKind kind,
    bool? streaming,
    bool honorPref = true,
    List<String> preferIds = const [],
    List<String> preferFamilies = const [],
    List<String> excludeFamilies = const [],
    List<CatalogEntry>? catalog,
  }) async {
    final entries = catalog ?? await _manager.catalog();
    final installed = entries
        .where((e) => e.isInstalled && e.model.kind == kind)
        .where((e) => streaming == null || e.model.streaming == streaming)
        .where((e) => !excludeFamilies.contains(e.model.family))
        .toList();
    if (installed.isEmpty) return null;

    if (honorPref) {
      final pref = _idFromRef(await _settings.getString(prefKey));
      if (pref != null && installed.any((e) => e.model.id == pref)) return pref;
    }

    for (final id in preferIds) {
      if (installed.any((e) => e.model.id == id)) return id;
    }

    for (final family in preferFamilies) {
      final match = installed.where((e) => e.model.family == family);
      if (match.isNotEmpty) return match.first.model.id;
    }

    return installed.first.model.id;
  }

  Future<SttBackend?> dictationStt({String? language}) async {
    final cloud = await _cloudStt(kDictationModel);
    if (cloud != null) {
      await releaseStt();
      return cloud;
    }
    if (!OrtSupport.isAvailable) return null;
    final choice = await _batchSttChoice(language: language);
    return _batchSttBackend(choice.id);
  }

  /// A batch Live pick must not fall through to Dictation's cloud model. With
  /// no installed Live pick, keep the existing Dictation fallback unchanged.
  Future<SttBackend?> liveFallbackStt({String? language}) async {
    final choice = await _batchSttChoice(language: language, live: true);
    if (!choice.liveOverride) return dictationStt(language: language);
    return _batchSttBackend(choice.id);
  }

  /// Used by settings without constructing a recognizer. Language fallback and
  /// explicit Live selection are identical to the batch listening route.
  Future<String?> effectiveOnDeviceSttModelId({
    String? language,
    bool live = false,
  }) async {
    if (!OrtSupport.isAvailable) return null;
    return (await _batchSttChoice(language: language, live: live)).id;
  }

  Future<({String? id, bool liveOverride})> _batchSttChoice({
    String? language,
    bool live = false,
  }) async {
    final catalog = await _manager.catalog();
    final livePref = live ? await _settings.getString(kLiveModel) : null;
    final liveOverride =
        livePref != null &&
        catalog.any(
          (e) =>
              e.isInstalled &&
              e.model.kind == ModelKind.stt &&
              !e.model.streaming &&
              e.model.id == livePref,
        );
    final needsBroadLanguageModel = !supportsSenseVoiceLanguage(language);
    final id = await _chosenInstalledId(
      prefKey: liveOverride ? kLiveModel : kDictationModel,
      kind: ModelKind.stt,
      streaming: false,
      honorPref: !needsBroadLanguageModel,
      preferFamilies: needsBroadLanguageModel ? const ['qwen3'] : const [],
      excludeFamilies: needsBroadLanguageModel
          ? const ['senseVoice']
          : const [],
      catalog: catalog,
    );
    return (id: id, liveOverride: liveOverride);
  }

  Future<SttBackend?> _batchSttBackend(String? id) async {
    if (!OrtSupport.isAvailable || id == null) {
      await releaseStt();
      return null;
    }
    final model = SpeechModelCatalog.byId(id);
    final dir = await _manager.installedDirFor(id);
    if (dir == null) {
      await releaseStt();
      return null;
    }
    final isQwen3 = model?.family == 'qwen3';
    final provider = isQwen3 ? 'cpu' : _provider();

    final key = '$id|$dir|$provider';
    if (_dictationBackend != null && _dictationKey == key) {
      return _dictationBackend;
    }
    final old = _dictationBackend;
    _dictationBackend = null;
    _dictationKey = null;
    if (old != null) unawaited(old.dispose());

    final backend = SherpaOnnxStt(
      modelDir: dir,
      family: isQwen3 ? SherpaSttFamily.qwen3 : SherpaSttFamily.senseVoice,
      provider: provider,
    );
    _dictationBackend = backend;
    _dictationKey = key;
    return backend;
  }

  Future<SttBackend?> liveStt({bool allowOnDevice = true}) async {
    final cloud = await _cloudStt(kLiveModel);
    if (cloud != null) {
      await releaseStt();
      return cloud;
    }
    if (!allowOnDevice) return null;
    if (!OrtSupport.isAvailable) return null;
    final id = await _chosenInstalledId(
      prefKey: kLiveModel,
      kind: ModelKind.stt,
      streaming: true,
    );
    if (id == null) return null;
    final dir = await _manager.installedDirFor(id);
    if (dir == null) return null;
    final key = '$id|$dir|${_provider()}';
    if (_liveKey == key && _liveBackend != null) return _liveBackend;
    await _liveBackend?.dispose();
    _liveKey = key;
    return _liveBackend = SherpaOnnxStt(
      modelDir: dir,
      family: SherpaSttFamily.zipformer,
      provider: _provider(),
    );
  }

  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    String language = 'en',
  }) => _tts(
    language: language,
    speedKey: kTtsSpeed,
    voiceKeyPrefix: null,
    speakerKeyPrefix: 'voice.tts.speaker',
  );

  Future<({TtsBackend backend, String key, String modelId})?> callTts({
    String language = 'en',
  }) => _tts(
    language: language,
    speedKey: kCallTtsSpeed,
    voiceKeyPrefix: kCallTtsVoicePrefix,
    speakerKeyPrefix: kCallTtsSpeakerPrefix,
  );

  /// The cloud read-aloud model when one is selected (it reads every
  /// language); otherwise installed Kokoro for English, and null for any other
  /// language.
  Future<({TtsBackend backend, String key, String modelId})?> _tts({
    required String language,
    required String speedKey,
    required String? voiceKeyPrefix,
    required String speakerKeyPrefix,
  }) async {
    final cloud = await _cloudTts(
      kReadAloudModel,
      voiceKeyPrefix: voiceKeyPrefix,
      speedKey: speedKey,
    );
    if (cloud != null) return cloud;
    if (!OrtSupport.isAvailable || !hasOnDeviceReadAloud(language)) return null;
    const id = 'sherpa-kokoro-multi-lang-v1_0';
    final installed = await _chosenInstalledId(
      prefKey: kReadAloudModel,
      kind: ModelKind.tts,
      honorPref: false,
      preferIds: const [id],
    );
    final dir = installed == id ? await _manager.installedDirFor(id) : null;
    AppLog.log(
      'tts',
      'resolver route language=$language installed=${installed ?? 'none'} '
          'dir=${dir ?? 'none'}',
    );
    if (dir == null) return null;
    final speed =
        double.tryParse(
          await _settings.getString(speedKey) ?? '',
        )?.clamp(0.5, 2.0) ??
        1.0;
    // A saved speaker no longer offered (such as a removed British voice)
    // falls back to the default rather than being used anyway.
    final saved = int.tryParse(
      await _settings.getString('$speakerKeyPrefix.en') ?? '',
    );
    final speaker = saved != null && callVoiceBySid(saved) != null
        ? saved
        : kDefaultKokoroSpeaker;
    final backend = SherpaOnnxTts(
      modelDir: dir,
      speed: speed,
      speakerId: speaker,
      numThreads: 4,
      provider: 'cpu',
    );
    return (backend: backend, key: '$id|$dir', modelId: id);
  }

  Future<String?> effectiveReadAloudModelId({String language = 'en'}) async {
    final resolved = await readAloudTts(language: language);
    if (resolved == null) return null;
    try {
      return await resolved.backend.isSupported() ? resolved.modelId : null;
    } finally {
      resolved.backend.dispose();
    }
  }

  Future<bool> hasAnyStt() async {
    if (await cloudSelection(
              kDictationModel,
              ModelKind.stt,
              requireKey: false,
            ) ==
            CloudSelection.ready ||
        await cloudSelection(kLiveModel, ModelKind.stt, requireKey: false) ==
            CloudSelection.ready) {
      return true;
    }
    if (!OrtSupport.isAvailable) return false;
    final entries = await _manager.catalog();
    return entries.any((e) => e.isInstalled && e.model.kind == ModelKind.stt);
  }

  Future<bool> hasSttFor(String? language) async {
    if (!OrtSupport.isAvailable) return false;
    final entries = await _manager.catalog();
    return entries.any(
      (entry) =>
          entry.isInstalled &&
          entry.model.kind == ModelKind.stt &&
          (supportsSenseVoiceLanguage(language)
              ? true
              : entry.model.family == 'qwen3'),
    );
  }

  Future<bool> hasAnyTts() async {
    if (await cloudSelection(
          kReadAloudModel,
          ModelKind.tts,
          requireKey: false,
        ) ==
        CloudSelection.ready) {
      return true;
    }
    if (!OrtSupport.isAvailable) return false;
    final entries = await _manager.catalog();
    return entries.any((e) => e.isInstalled && e.model.kind == ModelKind.tts);
  }

  Future<Set<String>> installedTtsIds() async {
    final entries = await _manager.catalog();
    return {
      for (final e in entries)
        if (e.isInstalled && e.model.kind == ModelKind.tts) e.model.id,
    };
  }

  static String? _idFromRef(String? value) {
    if (value == null || value.isEmpty) return null;
    final slash = value.indexOf('/');
    return slash < 0 ? value : value.substring(slash + 1);
  }
}

/// Whether SenseVoice can serve [localeId]: its five languages, or no pin
/// (empty, or Call's `auto`), which it detects among them.
bool supportsSenseVoiceLanguage(String? localeId) {
  final language = localeId?.split('-').first.toLowerCase();
  return language == null ||
      language.isEmpty ||
      const {'auto', 'en', 'zh', 'yue', 'ja', 'ko'}.contains(language);
}
