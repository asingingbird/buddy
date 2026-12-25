import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../../domain/llm/llm.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/widgets/error_presenter.dart';
import '../notification/report.dart';
import '../settings/app_localizations_provider.dart';
import 'engine_health_provider.dart';
import 'search_backend.dart';
import 'search_config.dart';
import 'search_service.dart';

/// Registered search backends (add more here behind the same interface).
final _searchBackends = <String, SearchBackend>{
  'exa': ExaSearchBackend(),
  'tavily': TavilySearchBackend(),
  'brave': BraveSearchBackend(),
  'perplexity': PerplexitySearchBackend(),
  'parallel': ParallelSearchBackend(),
};

/// The registered backends, exposed so settings can read each engine's official
/// [SearchBackend.defaultEndpoint] (shown as the override field's placeholder).
final searchBackendsProvider = Provider<Map<String, SearchBackend>>(
  (ref) => _searchBackends,
);

final searchConfigRepoProvider = Provider<SearchConfigRepo>((ref) {
  return SearchConfigRepo(
    ref.watch(settingsRepoProvider),
    ref.watch(secureKeyStoreProvider),
  );
});

final searchServiceProvider = Provider<SearchService>((ref) {
  return SearchService(
    backends: _searchBackends,
    config: ref.watch(searchConfigRepoProvider),
    health: ref.watch(engineHealthProvider.notifier),
    onEndpointRefused: (engineId, error, {required withKey}) {
      if (!ref.mounted) return;
      final l10n = ref.read(appLocalizationsProvider);
      final engine = SearchConfigRepo.engineLabel(engineId);
      final refusal = describeSearchRefusal(l10n, error, withKey: withKey);
      Report.warn(
        ref,
        'search',
        l10n.searchEngineNotice(engine, refusal.message),
        // The same words, shorter: the engine's name before the refusal's
        // short text.
        summary: switch (refusal.summary) {
          final summary? => l10n.searchEngineNotice(engine, summary),
          null => null,
        },
        dedupeKey: 'search.endpoint-refused.$engineId',
      );
    },
  );
});

/// The warning for a refused search request, with the toast's short text. A
/// redirect names the engine's Endpoint override, and the API key only when
/// the refused request carried one; any other refusal reads as it does for
/// providers.
NoticeText describeSearchRefusal(
  AppLocalizations l10n,
  Object error, {
  required bool withKey,
}) {
  if (error is LlmError && error.providerCode == 'endpoint_redirect') {
    return withKey
        ? (
            message: l10n.searchRedirectRefused(error.message),
            summary: l10n.searchRedirectRefusedShort,
          )
        : (
            message: l10n.searchRedirectRefusedKeyless(error.message),
            summary: l10n.searchRedirectRefusedKeylessShort,
          );
  }
  return describeErrorNotice(l10n, error, context: ErrorContext.tool);
}
