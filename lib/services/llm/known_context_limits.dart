import '../../domain/entities/provider.dart';
import '../../domain/llm/llm_enums.dart';

/// Documented baseline windows, not optional beta/extended-context entitlements.
/// Exact IDs only: unknown aliases and compatible gateways may configure a
/// smaller window and must keep the unknown fallback until the user sets it.
class KnownContextLimit {
  const KnownContextLimit(this.tokens, this.source, this.version);
  final int tokens;
  final String source;
  final String version;
}

const knownContextCatalogVersion = '2026-11-01';

const _gpt4o = KnownContextLimit(
  128000,
  'https://developers.openai.com/api/docs/guides/conversation-state',
  'gpt-4o-2024-08-06; docs 2026-10-12',
);
const _gpt4oMini = KnownContextLimit(
  128000,
  'https://developers.openai.com/api/docs/models/gpt-4o-mini',
  'gpt-4o-mini-2024-07-18; docs 2026-10-31',
);
const _gpt41 = KnownContextLimit(
  1047576,
  'https://developers.openai.com/api/docs/models/gpt-4.1',
  'gpt-4.1-2025-04-14; docs 2026-10-27',
);
const _sonnet45 = KnownContextLimit(
  200000,
  'https://platform.claude.com/docs/en/models/sonnet-4-5/overview',
  'claude-sonnet-4-5-20250929; docs 2026-10-23',
);
const _haiku45 = KnownContextLimit(
  200000,
  'https://platform.claude.com/docs/en/models/haiku-4-5/overview',
  'claude-haiku-4-5-20251001; docs 2026-10-23',
);
const _windows = <String, KnownContextLimit>{
  'gpt-4o': _gpt4o,
  'gpt-4o-2024-08-06': _gpt4o,
  'gpt-4o-mini': _gpt4oMini,
  'gpt-4o-mini-2024-07-18': _gpt4oMini,
  'gpt-4.1': _gpt41,
  'gpt-4.1-2025-04-14': _gpt41,
  'claude-sonnet-4-5': _sonnet45,
  'claude-sonnet-4-5-20250929': _sonnet45,
  'claude-haiku-4-5': _haiku45,
  'claude-haiku-4-5-20251001': _haiku45,
  'gemini-2.5-pro': KnownContextLimit(
    1048576,
    'https://ai.google.dev/gemini-api/docs/models/gemini-2.5-pro',
    'stable June 2025; docs 2026-10-29',
  ),
  'gemini-2.5-flash': KnownContextLimit(
    1048576,
    'https://ai.google.dev/gemini-api/docs/models/gemini-2.5-flash',
    'stable June 2025; docs 2026-10-29',
  ),
  'gemini-2.5-flash-lite': KnownContextLimit(
    1048576,
    'https://ai.google.dev/gemini-api/docs/models/gemini-2.5-flash-lite',
    'stable July 2025; docs 2026-10-29',
  ),
};

KnownContextLimit? knownCloudContext(Provider provider, String apiName) {
  if (provider.id == kLocalProviderId) return null;
  final uri = Uri.tryParse(provider.baseUrl.trim());
  final host = uri?.host ?? '';
  final expected = switch (provider.kind) {
    ProviderKind.openai => 'api.openai.com',
    ProviderKind.anthropic => 'api.anthropic.com',
    ProviderKind.googleGenAI => 'generativelanguage.googleapis.com',
    _ => null,
  };
  if (expected == null) return null;
  if (provider.baseUrl.trim().isNotEmpty &&
      (uri?.scheme != 'https' || host != expected)) {
    return null;
  }
  final name = apiName.startsWith('models/') ? apiName.substring(7) : apiName;
  final familyMatches = switch (provider.kind) {
    ProviderKind.openai => name.startsWith('gpt-'),
    ProviderKind.anthropic => name.startsWith('claude-'),
    ProviderKind.googleGenAI => name.startsWith('gemini-'),
    _ => false,
  };
  return familyMatches ? _windows[name] : null;
}

/// Fill an unset limit; reevaluate only our own catalog defaults after a route
/// or API-name change. User-saved and explicit manual blank limits are retained.
ModelCapabilities seedKnownCloudContext(
  Provider provider,
  String apiName,
  ModelCapabilities caps,
) {
  final provenance = caps.capabilityProvenance['contextWindow'];
  final catalogDefault =
      provenance?.source == CapabilitySource.inferred &&
      (provenance?.sourceVersion?.startsWith('buddy-context/') ?? false);
  if (!catalogDefault && (caps.contextWindow != 0 || provenance != null)) {
    return caps;
  }
  final known = knownCloudContext(provider, apiName);
  if (known == null) {
    return !catalogDefault
        ? caps
        : caps.copyWith(
            contextWindow: 0,
            capabilityProvenance: {
              for (final entry in caps.capabilityProvenance.entries)
                if (entry.key != 'contextWindow') entry.key: entry.value,
            },
          );
  }
  const prefix = 'buddy-context/$knownContextCatalogVersion; ';
  final savedVersion = provenance?.sourceVersion;
  if (catalogDefault &&
      caps.contextWindow == known.tokens &&
      savedVersion != null &&
      savedVersion.length == prefix.length + known.version.length &&
      savedVersion.startsWith(prefix) &&
      savedVersion.endsWith(known.version) &&
      provenance?.sourceUrl == known.source) {
    return caps;
  }
  return caps.copyWith(
    contextWindow: known.tokens,
    capabilityProvenance: {
      ...caps.capabilityProvenance,
      'contextWindow': CapabilityProvenance(
        source: CapabilitySource.inferred,
        updatedAtMs: DateTime.utc(2026, 11, 1).millisecondsSinceEpoch,
        sourceUrl: known.source,
        sourceVersion: '$prefix${known.version}',
      ),
    },
  );
}
