import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import 'audio_source.dart';
import 'cloud/adapters/deepgram_speech_adapter.dart';
import 'cloud/adapters/elevenlabs_speech_adapter.dart';
import 'cloud/adapters/openai_speech_adapter.dart';
import 'cloud/cloud_speech_adapter.dart';
import 'models/speech_model_manager.dart';
import 'record_audio_source.dart';
import 'speech_backend_resolver.dart';
import 'speech_service.dart';

/// The shared microphone PCM source consumed by the sherpa STT backend.
final audioSourceProvider = Provider<AudioSource>((ref) {
  final src = RecordAudioSource();
  ref.onDispose(src.dispose);
  return src;
});

/// The cloud speech adapters, keyed by vendor id. Shared so the resolver (which
/// builds backends) and the settings UI (which lists a vendor's models via
/// [CloudSpeechAdapter.listModels]) use the SAME instances instead of each
/// constructing its own.
final cloudSpeechAdaptersProvider = Provider<Map<String, CloudSpeechAdapter>>((
  ref,
) {
  // One OpenAI-compatible adapter instance serves both TTS and STT and covers
  // OpenAI proper + any compatible server; ElevenLabs/Deepgram add entries.
  return {
    'openai': OpenAiSpeechAdapter(),
    'elevenlabs': ElevenLabsSpeechAdapter(),
    'deepgram': DeepgramSpeechAdapter(),
  };
});

/// Resolves the speech backend (on-device sherpa OR cloud) for a capability +
/// use case from the selected model (AppMeta prefs), install state, and — for
/// cloud — the provider/model config + API key.
final speechBackendResolverProvider = Provider<SpeechBackendResolver>((ref) {
  final adapters = ref.watch(cloudSpeechAdaptersProvider);
  final resolver = SpeechBackendResolver(
    settings: ref.watch(settingsRepoProvider),
    manager: ref.watch(speechModelManagerProvider),
    providers: ref.watch(providerRepoProvider),
    keys: ref.watch(secureKeyStoreProvider),
    cloudTtsAdapters: <String, CloudTtsAdapter>{
      for (final e in adapters.entries)
        if (e.value is CloudTtsAdapter) e.key: e.value as CloudTtsAdapter,
    },
    cloudSttAdapters: <String, CloudSttAdapter>{
      for (final e in adapters.entries)
        if (e.value is CloudSttAdapter) e.key: e.value as CloudSttAdapter,
    },
  );
  ref.onDispose(resolver.dispose);
  return resolver;
});

/// What holds the speech engines loaded: a call, while it is on (owner,
/// 2026-11-25, SPEECH-50 line 3 A).
final speechEngineHoldsProvider = Provider<SpeechEngineHolds>(
  (ref) => SpeechEngineHolds(),
);

/// The voice facade: on-device (sherpa) or cloud speech through the resolver,
/// no native fallback.
final speechServiceProvider = Provider<SpeechService>((ref) {
  final service = SpeechService(
    resolver: ref.watch(speechBackendResolverProvider),
    settings: ref.watch(settingsRepoProvider),
    audioSource: ref.watch(audioSourceProvider),
    engineHolds: ref.watch(speechEngineHoldsProvider),
  );
  final manager = ref.watch(speechModelManagerProvider);
  manager.beforeDelete.add(service.releaseSpeechEngines);
  ref.onDispose(() {
    manager.beforeDelete.remove(service.releaseSpeechEngines);
    service.dispose();
    service.releaseSpeechEngines();
  });
  return service;
});
