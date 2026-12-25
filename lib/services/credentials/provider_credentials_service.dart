import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../data/repos/provider_repo.dart';
import '../../data/secure/mask_secret.dart';
import '../../data/secure/secure_key_store.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import '../speech/cloud/adapters/deepgram_speech_adapter.dart';
import '../speech/cloud/cloud_speech_adapter.dart';

class ProviderKeyChange {
  ProviderKeyChange(this.reference, this._previous, this.changed);
  final String reference;
  final String? _previous;
  final bool changed;
}

class ProviderCredentialsService {
  Future<ProviderProbeResult> probeEdit(
    APIClient adapter,
    ent.Provider provider, {
    required String enteredKey,
    required String baseUrl,
    CloudSpeechAdapter? speechAdapter,
    LlmCancelToken? cancelToken,
  }) async {
    final credentials = await _resolve(
      provider,
      enteredKey: enteredKey,
      baseUrl: baseUrl,
    );
    if (cancelToken?.dioToken.cancelError case final error?) throw error;
    if (credentials == null) {
      return const FailedProviderProbe(LlmError(LlmErrorKind.authMissing, ''));
    }
    if (speechAdapter != null) {
      // Empty means the vendor's official endpoint. Any other draft must name a
      // host before a transport sees it, or the failure would read as network.
      if (baseUrl.trim().isNotEmpty) {
        requireLlmBaseUrl(
          baseUrl,
          schemes: httpAndWebSocketSchemes,
          withKey: credentials.hasKey,
        );
      }
      final config = CloudSpeechConfig(
        baseUrl: baseUrl,
        providerKind: provider.kind,
        apiKey: credentials.apiKey,
        apiName: '',
        extraHeaders: provider.extraHeaders,
      );
      if (speechAdapter is DeepgramSpeechAdapter) {
        return speechAdapter.probeCredentials(
          config,
          cancelToken: cancelToken?.dioToken,
        );
      }
      await speechAdapter.listModels(
        config,
        cancelToken: cancelToken?.dioToken,
      );
      return const ProviderProbeResult(ok: true);
    }
    return adapter.probe(credentials, cancelToken: cancelToken?.dioToken);
  }

  ProviderCredentialsService(this._store);
  final SecureKeyStore _store;

  /// Rebuild old previews without exposing credentials outside this service.
  /// An unavailable key stays fully masked and is retried on the next load.
  Future<void> remaskSavedKeys(ProviderRepo repo) async {
    if (await repo.getMeta('provider_key_masks_v2') == 'true') return;
    var complete = true;
    for (final provider in await repo.allProviders()) {
      if (provider.id == ent.kLocalProviderId || provider.keyPreview.isEmpty) {
        continue;
      }
      String? secret;
      try {
        if (await _store.has(provider.keyRef)) {
          secret = await _store.read(provider.keyRef);
        }
      } on Object catch (error, stack) {
        AppLog.error(
          'provider',
          'key preview migration deferred',
          error,
          stack,
        );
      }
      // A nonempty preview keeps an optional failed read distinct from no key.
      if (secret == null) complete = false;
      final preview = secret == null ? '••••' : maskSecret(secret) ?? '';
      if (preview == provider.keyPreview) continue;
      await repo.upsertProvider(
        ent.Provider(
          id: provider.id,
          name: provider.name,
          kind: provider.kind,
          baseUrl: provider.baseUrl,
          keyRef: provider.keyRef,
          keyPreview: preview,
          extraHeaders: provider.extraHeaders,
          enabled: provider.enabled,
        ),
      );
    }
    if (complete) await repo.setMeta('provider_key_masks_v2', 'true');
  }

  /// Tests entered credentials without exposing the transport token to UI.
  Future<ProviderProbeResult> probeDraft(
    APIClient adapter,
    ProviderCredentials credentials, {
    LlmCancelToken? cancelToken,
  }) => adapter.probe(credentials, cancelToken: cancelToken?.dioToken);

  Future<void> write(String reference, String value) =>
      _store.write(reference, value);

  /// Whether a key is saved under [reference], asked without reading it, so
  /// an absent one raises no re-entry prompt. A store that can't answer
  /// counts as holding one: the stricter rule for the address.
  Future<bool> hasSaved(String reference) async {
    if (reference.isEmpty) return false;
    try {
      return await _store.has(reference);
    } on Object {
      return true;
    }
  }

  Future<void> delete(String reference) => _store.delete(reference);

  Future<ProviderKeyChange> stageChange(String reference, String? value) async {
    final changed = value != null && value.isNotEmpty;
    // The prior value is optional: asking for it must not request re-entry
    // while the user is already entering a provider's first/restored key.
    final previous = changed && await _store.has(reference)
        ? await _store.read(reference)
        : null;
    if (changed) await _store.write(reference, value);
    return ProviderKeyChange(reference, previous, changed);
  }

  Future<void> rollback(ProviderKeyChange change) async {
    if (!change.changed) return;
    if (change._previous == null) {
      await _store.delete(change.reference);
    } else {
      await _store.write(change.reference, change._previous);
    }
  }

  Future<ProviderCredentials?> _resolve(
    ent.Provider provider, {
    String? enteredKey,
    String? baseUrl,
  }) async {
    // An empty reference is a draft that has no saved key (the Add dialogs'
    // Test), or a provider saved without one, which sends none. Reading it
    // would report a missing key and use up the store's one re-entry prompt.
    final key = enteredKey == null || enteredKey.isEmpty
        ? provider.keyRef.isEmpty
              ? (provider.keyless ? '' : null)
              : await _store.read(provider.keyRef)
        : enteredKey;
    if (key == null || (key.isEmpty && !provider.keyless)) return null;
    return ProviderCredentials(
      apiKey: key,
      baseUrl: requireSafeRemoteEndpoint(
        baseUrl ?? provider.baseUrl,
        withKey: key.isNotEmpty,
      ),
      extraHeaders: provider.extraHeaders,
    );
  }

  Future<ProviderProbeResult> probe(
    APIClient adapter,
    ent.Provider provider, {
    LlmCancelToken? cancelToken,
  }) async {
    final credentials = await _resolve(provider);
    if (cancelToken?.dioToken.cancelError case final error?) throw error;
    if (credentials == null) {
      return const FailedProviderProbe(LlmError(LlmErrorKind.authMissing, ''));
    }
    return adapter.probe(credentials, cancelToken: cancelToken?.dioToken);
  }

  Future<ProbedCapabilities> capabilities(
    APIClient adapter,
    ent.Provider provider,
    String model, {
    ProbeTarget? only,
    void Function(ProbeProgress)? onProgress,
    LlmCancelToken? cancelToken,
  }) async {
    final credentials = await _resolve(provider);
    if (cancelToken?.dioToken.cancelError case final error?) throw error;
    if (credentials == null) {
      throw const LlmError(LlmErrorKind.authMissing, '');
    }
    return adapter.probeCapabilities(
      credentials,
      model,
      only: only,
      onProgress: onProgress,
      cancelToken: cancelToken?.dioToken,
    );
  }

  Future<List<String>> models(
    APIClient adapter,
    ent.Provider provider, {
    LlmCancelToken? cancelToken,
  }) async {
    final credentials = await _resolve(provider);
    if (cancelToken?.dioToken.cancelError case final error?) throw error;
    if (credentials == null) throw const LlmError(LlmErrorKind.authMissing, '');
    final result = await adapter.probe(
      credentials,
      cancelToken: cancelToken?.dioToken,
    );
    if (result is FailedProviderProbe) throw result.error;
    if (!result.ok) throw LlmError(LlmErrorKind.unknown, result.message ?? '');
    return [
      for (final id in result.models ?? const <String>[])
        id.startsWith('models/') ? id.substring(7) : id,
    ];
  }
}

final providerCredentialsServiceProvider = Provider<ProviderCredentialsService>(
  (ref) => ProviderCredentialsService(ref.read(secureKeyStoreProvider)),
);
