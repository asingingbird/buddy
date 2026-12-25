import '../../data/repos/mcp_server_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../network/proxy_settings_store.dart';
import '../search/search_config.dart';
import '../weather/waqi_token_store.dart';

/// What [ConfigSecrets.restore] did: keys it wrote, and keys it found already
/// stored with the backup's value.
typedef RestoredKeys = ({int changed, int unchanged});

/// Gathers and restores the credentials a backup carries when the user asks
/// for them.
///
/// Exported secrets are derived from the things that reference them — the
/// provider list, search engine order and MCP servers — rather than including
/// orphaned slots from the keychain. Everything here is
/// keyed by the same keyRef the app reads at runtime, so a restore writes the
/// value straight back to where it will be looked for.
class ConfigSecrets {
  const ConfigSecrets(this._keys, this._search);

  final SecureKeyStore _keys;
  final SearchConfigRepo? _search;

  /// Every stored secret, keyed by keyRef.
  ///
  /// [providerIds] comes from the providers being exported: a key whose
  /// provider is not in the file would restore into a keychain entry nothing
  /// points at, invisible to the user and impossible to delete from the UI.
  /// [mcpServerIds] likewise names the exported MCP servers that use a secret.
  Future<Map<String, String>> collect({
    required Iterable<String> providerIds,
    Iterable<String> mcpServerIds = const [],
    bool proxyPassword = true,
  }) async {
    final out = <String, String>{};

    for (final id in providerIds) {
      final ref = providerKeyRef(id);
      final value = await _readOrNull(ref);
      if (value != null && value.isNotEmpty) out[ref] = value;
    }

    for (final id in mcpServerIds) {
      final ref = mcpKeyRef(id);
      final value = await _readOrNull(ref);
      if (value != null && value.isNotEmpty) out[ref] = value;
    }

    // The proxy's password (Settings › Network), with the keys as a
    // provider's key travels; its settings go with the other settings. A
    // backup without those has no proxy for it to restore with, so it is
    // left out ([proxyPassword] false; owner, 2026-11-27, DATA-62.7 A).
    final proxy = proxyPassword
        ? await _readOrNull(ProxySettingsStore.passwordRef)
        : null;
    if (proxy != null && proxy.isNotEmpty) {
      out[ProxySettingsStore.passwordRef] = proxy;
    }

    // Weather's WAQI token, in the key store since 2026-11-30 (DOC-AB17 B),
    // with the keys as before; one an earlier build left in the settings
    // table, not moved yet, is collected from there (prepareBackup).
    final waqi = await _readOrNull(WaqiTokenStore.keyRef);
    if (waqi != null && waqi.isNotEmpty) out[WaqiTokenStore.keyRef] = waqi;

    final search = _search;
    if (search != null) {
      final cfg = await search.load();
      for (final engineId in cfg.engineOrder) {
        final keys = await search.keysFor(engineId);
        for (var i = 0; i < keys.length; i++) {
          if (keys[i].isEmpty) continue;
          out[SearchConfigRepo.keyRef(engineId, i)] = keys[i];
        }
      }
    }

    return out;
  }

  /// Writes [secrets] back into the keychain. Returns how many it wrote
  /// ([RestoredKeys.changed]) and how many were already stored with the same
  /// value ([RestoredKeys.unchanged]), which it leaves alone: a restore's
  /// summary counts only the keys it changed.
  ///
  /// [knownProviderIds] is the set that survived the import, and
  /// [knownMcpServerIds] the MCP servers that did and use a secret. A secret
  /// whose owner did not is DROPPED rather than written: the app would never
  /// read it, the user cannot see it, and nothing in the UI could ever remove
  /// it.
  Future<RestoredKeys> restore(
    Map<String, String> secrets, {
    required Set<String> knownProviderIds,
    Set<String> knownMcpServerIds = const {},
  }) async {
    var changed = 0;
    var unchanged = 0;
    for (final entry in secrets.entries) {
      final ref = entry.key;
      if (entry.value.isEmpty) continue;

      final serverId = mcpServerIdFromKeyRef(ref);
      if (ref.startsWith('mcp.') &&
          (serverId == null || !knownMcpServerIds.contains(serverId))) {
        continue;
      }
      final ownerId = providerIdFromKeyRef(ref);
      if (ownerId != null && !knownProviderIds.contains(ownerId)) continue;

      if (await _readOrNull(ref) == entry.value) {
        unchanged++;
        continue;
      }
      try {
        await _keys.write(ref, entry.value);
        changed++;
      } on Object {
        // A locked or unavailable keyring must not abort the whole import:
        // the rest of the backup is still worth restoring, and the user can
        // re-enter one key.
      }
    }
    return (changed: changed, unchanged: unchanged);
  }

  Future<String?> _readOrNull(String ref) async {
    try {
      // Backup enumerates optional credentials, including keyless local
      // providers. Reading an absent slot would falsely request re-entry.
      if (!await _keys.has(ref)) return null;
      return await _keys.read(ref);
    } on Object {
      return null;
    }
  }

  /// The keyRef a provider's API key is stored under.
  ///
  /// Mirrors what `_providerFromJson` regenerates on import, so a restored key
  /// attaches to its provider without the file carrying the ref itself.
  static String providerKeyRef(String providerId) => '$providerId.key';

  /// The keyRef an MCP server's token, header value or secret URL is stored
  /// under (`McpServerConfig.keyRefFor`).
  static String mcpKeyRef(String serverId) =>
      McpServerConfig.keyRefFor(serverId);

  /// Whether [ref] names a slot in the keychain rather than a settings value.
  ///
  /// The forms the app writes: `<providerId>.key`, `mcp.<serverId>.key`,
  /// `search.<engineId>.<n>`, the proxy's password
  /// ([ProxySettingsStore.passwordRef]) and Weather's WAQI token
  /// ([WaqiTokenStore.keyRef], which keeps the name the settings table gave
  /// it; owner, 2026-11-30, DOC-AB17 B). Routing by SHAPE, not by whether
  /// the key is a registered secret --- a backup may carry a
  /// settings key that is not in today's registry, and sending it to the
  /// keychain would store it where the app never looks and the user cannot
  /// delete it.
  static bool isKeychainRef(String ref) =>
      ref.endsWith('.key') ||
      _searchKeyRef.hasMatch(ref) ||
      ref == ProxySettingsStore.passwordRef ||
      ref == WaqiTokenStore.keyRef;

  static final RegExp _searchKeyRef = RegExp(r'^search\.[^.]+\.\d+$');
  static final RegExp _mcpKeyRef = RegExp(r'^mcp\.([^.]+)\.key$');

  /// The MCP server a keyRef belongs to, or null if it is not an MCP key.
  static String? mcpServerIdFromKeyRef(String ref) =>
      _mcpKeyRef.firstMatch(ref)?.group(1);

  /// The provider a keyRef belongs to, or null if it is not a provider key.
  static String? providerIdFromKeyRef(String ref) {
    if (!ref.endsWith('.key') || ref.startsWith('mcp.')) return null;
    // Search keys are `search.<engine>.<n>` and never end in `.key`; settings
    // secrets carry their own names; MCP keys are `mcp.<server>.key`. Only the
    // provider form reaches here.
    final id = ref.substring(0, ref.length - '.key'.length);
    return id.isEmpty ? null : id;
  }
}
