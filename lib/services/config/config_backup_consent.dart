part of 'config_service.dart';

/// One independently approved routing change. The token binds both snapshots,
/// so a local edit while the dialog is open cannot authorize a different route.
class BackupDestinationChange {
  const BackupDestinationChange({
    required this.kind,
    required this.id,
    required this.name,
    required this.oldUrl,
    required this.newUrl,
    this.oldOverride,
    this.newOverride,
    this.oldOverrideEnabled = false,
    this.newOverrideEnabled = false,
  });
  final String kind;
  final String id;
  final String name;
  final String? oldUrl;
  final String newUrl;
  final String? oldOverride;
  final String? newOverride;
  final bool oldOverrideEnabled;
  final bool newOverrideEnabled;
  String get token => jsonEncode([
    kind,
    id,
    oldUrl,
    newUrl,
    oldOverride,
    newOverride,
    oldOverrideEnabled,
    newOverrideEnabled,
  ]);
  String? get oldHost => oldUrl == null ? null : _backupHost(oldUrl!);
  String get newHost => _backupHost(newUrl);
}

String _backupHost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return uri.hasPort ? '$host:${uri.port}' : host;
}

typedef BackupDestinationResolver =
    Future<Set<String>> Function(List<BackupDestinationChange> changes);

String _backupOfficialSearchUrl(String id) => switch (id) {
  'exa' => ExaSearchBackend.defaultUrl,
  'parallel' => ParallelSearchBackend.defaultUrl,
  'perplexity' => PerplexitySearchBackend.defaultUrl,
  'tavily' => TavilySearchBackend.defaultUrl,
  'brave' => BraveSearchBackend.defaultUrl,
  _ => throw const FormatException('Unknown search engine'),
};

/// A search engine's override text, a backup's or this device's, trimmed;
/// null when empty. Unchecked: a draft the HTTPS rule refuses is saved as
/// typed (LAN-OVERRIDE-CHECK A) and checked where it is used, so it never
/// refuses a restore. This device's is only compared with the backup's; a
/// backup's that the rule refuses is restored switched off
/// ([_backupOverrideRefusal]; owner, 2026-11-30, DATA-66 A).
String? _backupOverrideText(Object? value) {
  if (value == null || value == '') return null;
  return (value as String).trim();
}

/// Why the HTTPS rule refuses a backup's override text for a request
/// [withKey] would make, or null when it allows it (or there is none). A
/// restore keeps such a text with its switch off, so nothing is sent to it.
EndpointSecurityReason? _backupOverrideRefusal(
  Object? value, {
  required bool withKey,
}) {
  final text = _backupOverrideText(value);
  if (text == null || text.isEmpty) return null;
  try {
    requireSafeRemoteEndpoint(text, withKey: withKey);
    return null;
  } on EndpointSecurityException catch (e) {
    return e.reason;
  }
}

/// Whether a backup's `secrets` holds a non-empty key under a ref [matches]
/// takes: a restored address that key would go to is checked with it, so
/// plain HTTP to the local network stays for what has no key (owner,
/// 2026-11-29, LAN-HTTP C). The key a request carries is checked again when
/// it is used, whatever the restore brought.
bool _backupHasSecret(Object? secrets, bool Function(String ref) matches) =>
    secrets is Map &&
    secrets.entries.any(
      (e) =>
          matches(e.key.toString()) &&
          e.value is String &&
          (e.value as String).isNotEmpty,
    );

/// Whether [payload] carries a key for search engine [engineId].
bool _backupCarriesSearchKey(Map<String, dynamic> payload, String engineId) =>
    _backupHasSecret(
      payload['secrets'],
      (ref) => ref.startsWith('search.$engineId.'),
    );

/// Switches off each search engine's override that [payload] restores on
/// with a text the HTTPS rule refuses (a plain-HTTP public address, one with
/// a user name), checked as the restore checked it before, and returns them. The text is restored as it is, for the user to fix, and
/// no key or query goes to it; the restore's result names each (owner,
/// 2026-11-30, DATA-66 A). It used to refuse the whole restore. Run on what
/// the restore writes, after the address review: a declined engine is no
/// longer in [payload].
List<SearchOverrideOff> _backupSwitchOffRefusedOverrides(
  Map<String, dynamic> payload,
) {
  final engines = (payload['websearch'] as Map?)?['engines'] as Map?;
  final off = <SearchOverrideOff>[];
  for (final MapEntry(key: id, value: engine)
      in engines?.entries ?? const <MapEntry<Object?, Object?>>[]) {
    if (engine is! Map || engine['overrideOn'] != true) continue;
    final reason = _backupOverrideRefusal(
      engine['baseUrl'],
      withKey: _backupCarriesSearchKey(payload, id as String),
    );
    if (reason == null) continue;
    engine['overrideOn'] = false;
    off.add((engine: id, reason: reason));
  }
  return off;
}

String _backupEffectiveSearchUrl(String id, String? text, bool enabled) =>
    enabled && text != null ? text : _backupOfficialSearchUrl(id);

Map<String, dynamic> _backupSearchEngines(Map<String, dynamic> payload) {
  final raw = payload['websearch'];
  if (raw == null) return const {};
  final websearch = raw as Map<String, dynamic>;
  final engines =
      (websearch['engines'] as Map<String, dynamic>?) ?? <String, dynamic>{};
  if (websearch['partial'] == true) return engines;
  // An omitted override for an explicitly listed engine means the official
  // endpoint, not permission to attach its keys to this device's custom proxy.
  for (final rawId in websearch['engineOrder'] as List? ?? const []) {
    final id = rawId as String;
    if (SearchConfigRepo.engineLabels.containsKey(id)) {
      engines.putIfAbsent(id, () => <String, dynamic>{'overrideOn': false});
    }
  }
  websearch['engines'] = engines;
  return engines;
}

Future<List<BackupDestinationChange>> _backupDestinationChanges(
  ConfigService service,
  Map<String, dynamic> payload, {
  Map<String, Provider>? existing,
  Map<String, McpServerConfig>? existingMcp,
}) async {
  if (!payload.containsKey('providers') &&
      !payload.containsKey('websearch') &&
      !payload.containsKey('mcpServers') &&
      !payload.containsKey('settings')) {
    return const [];
  }
  final local =
      existing ??
      (payload.containsKey('providers')
          ? {for (final p in await service._repo.allProviders()) p.id: p}
          : const <String, Provider>{});
  final changes = <BackupDestinationChange>[];
  final ids = <String>{};
  for (final raw in payload['providers'] as List? ?? const []) {
    final provider = service._providerFromJson(
      raw as Map<String, dynamic>,
      secrets: payload['secrets'],
    );
    if (!ids.add(provider.id)) {
      throw const FormatException('Duplicate provider');
    }
    final own = local[provider.id];
    if (own == null || own.baseUrl != provider.baseUrl) {
      changes.add(
        BackupDestinationChange(
          kind: 'provider',
          id: provider.id,
          name: provider.name,
          oldUrl: own?.baseUrl,
          newUrl: provider.baseUrl,
        ),
      );
    }
  }
  final engines = _backupSearchEngines(payload);
  final search = service._search;
  for (final entry in engines.entries) {
    final id = entry.key;
    final incoming = (entry.value as Map).cast<String, dynamic>();
    final text = _backupOverrideText(incoming['baseUrl']);
    // What the restore writes: a text the HTTPS rule refuses comes back
    // switched off (DATA-66 A), so the review shows it off.
    final enabled =
        (incoming['overrideOn'] as bool? ?? false) &&
        _backupOverrideRefusal(
              text,
              withKey: _backupCarriesSearchKey(payload, id),
            ) ==
            null;
    if (!SearchConfigRepo.engineLabels.containsKey(id)) continue;
    final oldText = search == null
        ? null
        : _backupOverrideText(await search.baseUrlTextFor(id));
    final oldEnabled = search == null
        ? false
        : await search.overrideEnabledFor(id);
    if (text != oldText || enabled != oldEnabled) {
      changes.add(
        BackupDestinationChange(
          kind: 'search',
          id: id,
          name: SearchConfigRepo.engineLabel(id),
          oldUrl: _backupEffectiveSearchUrl(id, oldText, oldEnabled),
          newUrl: _backupEffectiveSearchUrl(id, text, enabled),
          oldOverride: oldText,
          newOverride: text,
          oldOverrideEnabled: oldEnabled,
          newOverrideEnabled: enabled,
        ),
      );
    }
  }
  // A new MCP server, or one whose address changes, is a new place the chat
  // can send requests and the restored token to (MCP_PLAN §8). A row without
  // its address (a backup made without keys left it out, DATA-50 A) sends
  // nothing anywhere: a new one waits for the user, an existing one keeps
  // this device's address.
  final mcpRaw = payload['mcpServers'] as List?;
  if (mcpRaw != null && service._mcp != null) {
    final localMcp = existingMcp ?? await _backupLocalMcp(service, payload);
    final mcpIds = <String>{};
    for (final raw in mcpRaw) {
      final server = service._mcpServerFromJson(raw as Map<String, dynamic>);
      if (!mcpIds.add(server.id)) {
        throw const FormatException('Duplicate MCP server');
      }
      final own = localMcp[server.id];
      if (server.needsAddress) continue;
      if (own == null || own.url != server.url) {
        changes.add(
          BackupDestinationChange(
            kind: 'mcp',
            id: server.id,
            name: server.title,
            oldUrl: own == null || own.needsAddress ? null : own.url,
            newUrl: server.url,
          ),
        );
      }
    }
  }
  // The proxy (Settings › Network) carries every connection Buddy makes: a
  // restore that would turn one on, off or point it elsewhere asks first,
  // as a provider's new address does (owner, 2026-11-26, proxy backups B).
  if (await _backupProxyChange(service, payload) case final change?) {
    changes.add(change);
  }
  return changes;
}

/// Whether a backup's [settings] carry Settings › Network's proxy.
bool _backupCarriesProxy(Map<Object?, Object?>? settings) =>
    settings?.keys.any(
      (key) => key is String && ProxySettingsStore.isProxyKey(key),
    ) ??
    false;

/// The proxy change [payload]'s settings would make here, or null: none
/// carried, or the same route (both off counts as the same).
///
/// A proxy turned on that Settings › Network would refuse to turn on (no
/// port or one out of range, a host it can't read, an HTTP user name with
/// a colon, a direct list it can't read: [ProxySettings.validate]) is in
/// no backup Buddy wrote, so the file is damaged and refused before
/// anything is written, as a damaged MCP server row is (UNC-313). Its
/// password isn't in the settings, so it isn't checked: one saved before
/// the page refused such passwords (CH-9 B) still restores, and its plain
/// http requests tunnel (`NetworkProxy.absoluteFormRoute`).
Future<BackupDestinationChange?> _backupProxyChange(
  ConfigService service,
  Map<String, dynamic> payload,
) async {
  final settings = payload['settings'] as Map?;
  final repo = service._settings;
  if (repo == null || !_backupCarriesProxy(settings)) return null;
  final incoming = ProxySettingsStore.fromEntries(settings!.cast());
  if (incoming.enabled && incoming.validate(password: false).isNotEmpty) {
    throw const BackupCorruptException();
  }
  final local = ProxySettingsStore.fromEntries(
    await repo.entriesWithPrefix(ProxySettingsStore.prefix),
  );
  if (incoming.sameRoute(local)) return null;
  String? bypass(ProxySettings s) => s.bypass.isEmpty ? null : s.bypass;
  return BackupDestinationChange(
    kind: 'proxy',
    id: 'proxy',
    name: 'proxy',
    oldUrl: local.enabled ? ProxySettingsStore.describe(local) : null,
    // Empty: the backup's proxy is off, every connection direct.
    newUrl: incoming.enabled ? ProxySettingsStore.describe(incoming) : '',
    oldOverride: local.enabled ? bypass(local) : null,
    newOverride: incoming.enabled ? bypass(incoming) : null,
  );
}

Future<Map<String, McpServerConfig>> _backupLocalMcp(
  ConfigService service,
  Map<String, dynamic> payload,
) async {
  final mcp = service._mcp;
  if (mcp == null || !payload.containsKey('mcpServers')) return const {};
  return {for (final s in await mcp.all()) s.id: s};
}

Future<Set<String>> _resolveBackupDestinations(
  ConfigService service,
  Map<String, dynamic> payload,
  BackupDestinationResolver? resolver,
) async {
  if (resolver == null) return const {};
  final changes = await _backupDestinationChanges(service, payload);
  if (changes.isEmpty) return const {};
  final choices = await resolver(List.unmodifiable(changes));
  final shown = changes.map((change) => change.token).toSet();
  return choices.intersection(shown);
}

Future<void> _filterBackupDestinations(
  ConfigService service,
  Map<String, dynamic> payload,
  Set<String> approved, {
  _BackupApplyContext? context,
}) async {
  if (!const {
    'providers',
    'models',
    'websearch',
    'settings',
    'secrets',
    'mcpServers',
  }.any(payload.containsKey)) {
    return;
  }
  final local =
      payload.containsKey('providers') || payload.containsKey('models')
      ? {for (final p in await service._repo.allProviders()) p.id: p}
      : const <String, Provider>{};
  final localMcp = await _backupLocalMcp(service, payload);
  final changes = await _backupDestinationChanges(
    service,
    payload,
    existing: local,
    existingMcp: localMcp,
  );
  ((payload['websearch'] as Map?)?['engines'] as Map?)?.removeWhere(
    (id, _) => !SearchConfigRepo.engineLabels.containsKey(id),
  );
  // The proxy: kept as this device has it unless its change was approved.
  // Its password (with the keys) restores only with the proxy it belongs
  // to: the backup's proxy restored, approved or the same as here.
  final settingsSection = payload['settings'] as Map?;
  final proxyChange = changes.where((c) => c.kind == 'proxy').firstOrNull;
  final carriesProxy = _backupCarriesProxy(settingsSection);
  final proxyApproved =
      proxyChange == null || approved.contains(proxyChange.token);
  if (carriesProxy) {
    if (!proxyApproved) {
      settingsSection!.removeWhere(
        (key, _) => ProxySettingsStore.isProxyKey(key as String),
      );
    }
    context?.proxyAccepted = proxyApproved;
  }
  final proxyPasswordAccepted =
      context?.proxyAccepted ?? (carriesProxy && proxyApproved);
  final rejectedProviders = context?.rejectedProviders ?? <String>{};
  final rejectedSearch = context?.rejectedSearch ?? <String>{};
  final rejectedMcp = context?.rejectedMcp ?? <String>{};
  for (final change in changes) {
    if (approved.isNotEmpty && approved.contains(change.token)) continue;
    (switch (change.kind) {
      'provider' => rejectedProviders,
      'mcp' => rejectedMcp,
      _ => rejectedSearch,
    }).add(change.id);
  }
  final providers = payload['providers'] as List?;
  providers?.removeWhere((raw) {
    final provider = raw as Map<String, dynamic>;
    final id = provider['id'] as String;
    if (!rejectedProviders.contains(id)) return false;
    final own = local[id];
    if (own == null) {
      context?.declaredProviders.remove(id);
      return true;
    }
    provider['baseUrl'] = own.baseUrl;
    provider['kind'] = own.kind.name;
    provider['extraHeaders'] = own.extraHeaders;
    return false;
  });
  final acceptedIds =
      context?.declaredProviders ??
      {for (final raw in providers ?? const []) (raw as Map)['id'] as String};
  (payload['models'] as List?)?.removeWhere((raw) {
    final id = (raw as Map)['providerId'];
    return context == null && providers == null
        ? !local.containsKey(id)
        : !acceptedIds.contains(id);
  });
  // A declined new server is not added; a declined existing one keeps where
  // it sends requests and its token on this device.
  final mcpServers = payload['mcpServers'] as List?;
  mcpServers?.removeWhere((raw) {
    final server = raw as Map<String, dynamic>;
    final id = server['id'] as String;
    if (!rejectedMcp.contains(id)) return false;
    final own = localMcp[id];
    if (own == null) {
      context?.declaredMcp.remove(id);
      return true;
    }
    server['url'] = own.url;
    server['authKind'] = own.authKind.name;
    server['headerName'] = own.headerName;
    return false;
  });
  final acceptedMcp =
      context?.declaredMcp ??
      {for (final raw in mcpServers ?? const []) (raw as Map)['id'] as String};
  // A declined engine keeps this device's override as it is: the restore
  // leaves it out rather than writing this device's text back, so that text
  // (a draft the HTTPS rule may refuse, LAN-OVERRIDE-CHECK A) is never
  // checked as the backup's.
  final engines = (payload['websearch'] as Map?)?['engines'] as Map?;
  engines?.removeWhere((id, _) => rejectedSearch.contains(id));
  // Endpoints have one consent path. Ordinary preferences must not smuggle a
  // second route (or credentials) around the structured websearch section.
  (payload['settings'] as Map?)?.removeWhere(
    (key, _) =>
        ConfigService._isRedactedFromPlaintext(key as String) ||
        RegExp(r'^search\.[^.]+\.(baseUrl|overrideOn)$').hasMatch(key),
  );
  final secrets = payload['secrets'] as Map?;
  secrets?.removeWhere((key, value) {
    if (key is! String || value is! String) return true;
    if (key == ProxySettingsStore.passwordRef) return !proxyPasswordAccepted;
    final serverId = ConfigSecrets.mcpServerIdFromKeyRef(key);
    if (serverId != null) {
      return !acceptedMcp.contains(serverId) || rejectedMcp.contains(serverId);
    }
    if (key.startsWith('mcp.')) return true;
    final providerId = ConfigSecrets.providerIdFromKeyRef(key);
    if (providerId != null) {
      return !acceptedIds.contains(providerId) ||
          rejectedProviders.contains(providerId);
    }
    final searchId = RegExp(
      r'^search\.([^.]+)\.\d+$',
    ).firstMatch(key)?.group(1);
    if (searchId != null) {
      return (context == null
              ? engines?.containsKey(searchId) != true
              : !context.declaredSearch.contains(searchId)) ||
          rejectedSearch.contains(searchId);
    }
    return !isDeclaredSecretSettingKey(key);
  });
}

Future<Map<String, String>> _backupKeyDestinations(
  ConfigService service,
  Iterable<String> refs,
) async {
  final providers = {
    for (final provider in await service._repo.allProviders())
      provider.keyRef: provider,
  };
  final destinations = <String, String>{};
  final mcp = service._mcp;
  final servers = mcp == null
      ? const <String, McpServerConfig>{}
      : {for (final s in await mcp.all()) s.id: s};
  for (final ref in refs) {
    // The proxy's password belongs to the proxy it was restored with: its
    // type, address and user name, as this device has them once the rows
    // are written.
    if (ref == ProxySettingsStore.passwordRef) {
      final repo = service._settings;
      if (repo == null) continue;
      final proxy = ProxySettingsStore.fromEntries(
        await repo.entriesWithPrefix(ProxySettingsStore.prefix),
      );
      destinations[ref] = jsonEncode([
        proxy.kind.name,
        proxy.host,
        proxy.port,
        proxy.username,
      ]);
      continue;
    }
    final serverId = ConfigSecrets.mcpServerIdFromKeyRef(ref);
    if (serverId != null) {
      final server = servers[serverId];
      // Include None too: a backup key may introduce a sign-in only after
      // it is written. Until then the destination guard snapshots this
      // device's current row; allowed key owners are still checked below.
      if (server != null) {
        destinations[ref] = jsonEncode([
          server.url,
          server.authKind.name,
          server.headerName,
        ]);
      }
      continue;
    }
    if (ref.startsWith('mcp.')) continue;
    final provider = providers[ref];
    if (provider != null) {
      destinations[ref] = jsonEncode([provider.kind.name, provider.baseUrl]);
      continue;
    }
    // Weather's WAQI token goes only to WAQI's own address, which neither
    // this device nor a backup can change (DOC-AB17 B).
    if (ref == WaqiTokenStore.keyRef) {
      destinations[ref] = 'waqi';
      continue;
    }
    final engine = RegExp(r'^search\.([^.]+)\.\d+$').firstMatch(ref)?.group(1);
    if (engine != null && SearchConfigRepo.engineLabels.containsKey(engine)) {
      destinations[ref] = jsonEncode([
        await service._search?.baseUrlTextFor(engine),
        await service._search?.overrideEnabledFor(engine) ?? false,
      ]);
    }
  }
  return destinations;
}

Future<RestoredKeys> _restoreDestinationBoundKeys(
  ConfigService service,
  Map<String, String> keys,
  Map<String, String> expected, {
  Map<String, McpServerConfig> pendingSignIns = const {},
}) async {
  if (keys.isEmpty || service._secrets == null) {
    return (changed: 0, unchanged: 0);
  }
  // The data transaction has committed, but cleanup and UI work can yield
  // before key writes. Hold a fresh database transaction across the destination
  // recheck and keychain writes so no local route edit can redirect those keys.
  return service._repo.transaction(() async {
    final actual = await _backupKeyDestinations(service, keys.keys);
    final servers = {
      for (final s in await service._mcp?.all() ?? const <McpServerConfig>[])
        s.id: s,
    };
    final keyServers = {...servers, ...pendingSignIns};
    final accepted = {
      for (final key in keys.entries)
        if (expected[key.key] != null &&
            actual[key.key] == expected[key.key] &&
            _mcpKeyMatchesRow(key.key, key.value, keyServers))
          key.key: key.value,
    };
    final providerIds = {
      for (final provider in await service._repo.allProviders()) provider.id,
    };
    var changed = 0;
    var unchanged = 0;
    // The server keeps this device's sign-in until the backup's key has
    // actually been written (or was already stored). A locked keyring must
    // never leave this device's token being sent the backup's way (R3).
    for (final MapEntry(key: id, value: incoming) in pendingSignIns.entries) {
      final key = accepted.remove(incoming.keyRef);
      final row = servers[id];
      if (key == null || row == null) continue;
      final result = await service._secrets!.restore(
        {incoming.keyRef: key},
        knownProviderIds: providerIds,
        knownMcpServerIds: {id},
      );
      changed += result.changed;
      unchanged += result.unchanged;
      if (result.changed + result.unchanged == 0) continue;
      await service._mcp!.upsert(
        row.copyWith(
          authKind: incoming.authKind,
          headerName: incoming.headerName,
          clearHeaderName: incoming.headerName == null,
          status: McpServerStatus.unchecked,
        ),
      );
    }
    final rest = await service._secrets!.restore(
      accepted,
      knownProviderIds: providerIds,
      knownMcpServerIds: {
        for (final s in servers.values)
          if (s.hasSecret) s.id,
      },
    );
    return (
      changed: changed + rest.changed,
      unchanged: unchanged + rest.unchanged,
    );
  });
}

/// Whether a key may go to [url]: HTTPS, or plain HTTP only to this device
/// (owner, 2026-11-29, LAN-HTTP C).
bool _isSafeWithKey(String url) {
  try {
    requireSafeRemoteEndpoint(url, withKey: true);
    return true;
  } on EndpointSecurityException {
    return false;
  }
}

/// Whether the secret for [ref] may be stored for its MCP server. For the URL
/// kind the secret IS the endpoint, so it must be the address the user
/// reviewed: the row's URL (scheme, host, port and path), only adding a
/// query. Otherwise a backup could show one host and send every request,
/// with the user's chats, to another. Keys that aren't MCP keys pass.
bool _mcpKeyMatchesRow(
  String ref,
  String secret,
  Map<String, McpServerConfig> servers,
) {
  final id = ConfigSecrets.mcpServerIdFromKeyRef(ref);
  if (id == null) return true;
  final server = servers[id];
  if (server == null) return false;
  if (server.authKind != McpAuthKind.url) return true;
  final key = Uri.tryParse(secret.trim());
  final row = Uri.tryParse(server.url.trim());
  return key != null &&
      row != null &&
      key.userInfo.isEmpty &&
      key.scheme.toLowerCase() == row.scheme.toLowerCase() &&
      key.host.toLowerCase() == row.host.toLowerCase() &&
      key.port == row.port &&
      key.path == row.path;
}
