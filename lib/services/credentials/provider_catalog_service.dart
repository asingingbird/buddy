import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/secure/secure_key_store_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../llm/llm_service.dart' show LlmCancelToken;
import '../speech/cloud/cloud_speech_adapter.dart';
import '../speech/speech_backend_resolver.dart';
import '../speech/speech_service_provider.dart';

class ProviderCatalogService {
  ProviderCatalogService(this._ref);
  final Ref _ref;

  Future<CloudSpeechConfig> _speechConfig(
    ent.Provider provider, {
    bool requireKey = true,
    String apiName = '',
  }) async => CloudSpeechConfig(
    baseUrl: provider.baseUrl,
    providerKind: provider.kind,
    apiKey: requireKey
        ? await _ref.read(secureKeyStoreProvider).read(provider.keyRef) ?? ''
        : '',
    apiName: apiName,
    extraHeaders: provider.extraHeaders,
  );

  Future<List<CloudModelInfo>> speechModels(
    ent.Provider provider, {
    LlmCancelToken? cancelToken,
  }) async {
    final adapter = _ref.read(
      cloudSpeechAdaptersProvider,
    )[SpeechBackendResolver.vendorId(provider)];
    return await adapter?.listModels(
          await _speechConfig(provider),
          cancelToken: cancelToken?.dioToken,
        ) ??
        const [];
  }

  /// [apiName] is the model the voices are for: one vendor route can serve
  /// model families with different voice sets (Gemini TTS behind an
  /// OpenAI-compatible gateway). Empty lists the vendor's default voices.
  Future<List<CloudVoiceInfo>> speechVoices(
    ent.Provider provider, {
    String apiName = '',
    LlmCancelToken? cancelToken,
  }) async {
    final adapter = _ref.read(
      cloudSpeechAdaptersProvider,
    )[SpeechBackendResolver.vendorId(provider)];
    if (adapter is! CloudTtsAdapter) return const [];
    // OpenAI publishes a fixed voice list, not an authenticated catalogue.
    // Looking at those voices must not request an optional, absent API key.
    final config = await _speechConfig(
      provider,
      requireKey: adapter.id != 'openai',
      apiName: apiName,
    );
    if (cancelToken?.isCancelled ?? false) return const [];
    return adapter.listVoices(config, cancelToken: cancelToken?.dioToken);
  }
}

final providerCatalogServiceProvider = Provider<ProviderCatalogService>(
  ProviderCatalogService.new,
);
