part of 'config_service.dart';

class _BackupApplyContext {
  _BackupApplyContext(
    this.approved,
    this.declaredProviders,
    this.declaredSearch,
    this.declaredMcp,
  );
  final Set<String> approved;
  final Set<String> declaredProviders;
  final Set<String> declaredSearch;

  /// MCP server ids the file declares, less the new ones the user declined.
  final Set<String> declaredMcp;

  /// Whether the backup's proxy (Settings › Network) is restored, its change
  /// approved or none needed: only then does its password restore with the
  /// keys. Set as the settings are applied, which is before the keys.
  bool proxyAccepted = false;
  final replaced = <String>{};
  final rejectedProviders = <String>{};
  final rejectedSearch = <String>{};
  final rejectedMcp = <String>{};
  final skillChoices = <String, SkillConflictChoice>{};
  bool retainWeather = false;
  bool retainLookups = false;

  /// The backup's MCP server keys this restore writes (API keys restored),
  /// by key ref: a server already here takes the sign-in its key was made
  /// for (REG-256 follow-up R1).
  Map<String, String> mcpKeys = const {};

  /// The backup's provider key refs this restore writes (API keys
  /// restored): a provider already here taking one takes the backup's
  /// address with it (REG-321.2 B).
  Set<String> providerKeys = const {};

  /// Backup sign-ins for servers already here, to apply only after the
  /// corresponding backup key is successfully restored (R3).
  final pendingSignIns = <String, McpServerConfig>{};

  /// The backup's new servers it had switched off in Settings (before
  /// schema v9): each packet turns them off in every conversation and agent
  /// written so far.
  final mcpSwitchedOff = <String>{};

  /// What this restore found before it wrote anything (see
  /// [_RestoreBaseline] and [AgentRestoreBaseline]), read by the first chunk.
  _RestoreBaseline? baseline;
  AgentRestoreBaseline? agentBaseline;
}

/// Tags, providers and models as they stood before a restore wrote any, so
/// its summary counts only the rows it added or changed. Replace deletes rows
/// before it writes them back, and a large backup writes them across several
/// chunks, so each chunk compares with this, and each row counts once.
class _RestoreBaseline {
  _RestoreBaseline._(this._rows);

  final Map<String, String> _rows;
  final _counted = <String>{};

  static Future<_RestoreBaseline> read(ConfigService service) async =>
      _RestoreBaseline._(await _rowsOf(service));

  /// Every tag, provider, model and MCP server row by `kind:id`, as the
  /// backup would carry it. A provider's key preview is left out: it follows
  /// the key, which the summary counts on its own.
  static Future<Map<String, String>> _rowsOf(ConfigService service) async => {
    for (final t in await service._repo.allTags())
      'tag:${t.id}': jsonEncode(service._tagToJson(t)),
    for (final p in await service._repo.allProviders())
      'provider:${p.id}': jsonEncode({
        ...service._providerToJson(p),
        'keyRef': p.keyRef,
      }),
    for (final m in await service._repo.allModels())
      'model:${m.id}': jsonEncode(service._modelToJson(m)),
    for (final s in await service._mcp?.all() ?? const <McpServerConfig>[])
      'mcp:${s.id}': jsonEncode({
        ...service._mcpServerToJson(s, withKeys: true),
        'url': s.url,
      }),
  };

  /// How many of the rows just written ([keys], `kind:id`) are new or differ
  /// from the baseline, by kind (`tag`, `provider`, `model`, `mcp`). A row
  /// already counted by an earlier chunk isn't counted again.
  Future<Map<String, int>> changed(
    ConfigService service,
    List<String> keys,
  ) async {
    if (keys.isEmpty) return const {};
    final now = await _rowsOf(service);
    final counts = <String, int>{};
    for (final key in keys) {
      final row = now[key];
      if (row == null || row == _rows[key] || !_counted.add(key)) continue;
      final kind = key.substring(0, key.indexOf(':'));
      counts[kind] = (counts[kind] ?? 0) + 1;
    }
    return counts;
  }
}

Future<void> _withBackupData(
  StagedBackupEntry entry,
  BackupDecodeObserver? observer,
  Future<void> Function(Map<String, dynamic>) apply,
) async {
  final size = await entry.file.length();
  observer?.call(entry, true, size);
  try {
    await apply(await _readBackupData(entry));
  } finally {
    observer?.call(entry, false, size);
  }
}

Future<void> _withBackupChat(
  ConfigService service,
  StagedBackupEntry entry,
  Map<String, dynamic> preview,
  BackupDecodeObserver? observer,
  Future<void> Function(Map<String, dynamic>, List<Map<String, dynamic>>) apply,
) => _withBackupData(entry, observer, (data) async {
  if (data.keys.any((key) => key != 'sessions')) {
    throw const BackupCorruptException();
  }
  final sessions = data['sessions'] as List;
  final expected = entry.id.startsWith('chat:')
      ? entry.id.substring(5)
      : entry.id;
  if (sessions.length != 1 ||
      (sessions.single as Map)['id'] as String != expected) {
    throw const BackupCorruptException();
  }
  final raw = (sessions.single as Map).cast<String, dynamic>();
  raw['title'] = preview['title'];
  final messages = (raw['messages'] as List? ?? const [])
      .cast<Map<String, dynamic>>();
  final ids = <String>{};
  for (final message in messages) {
    if (!ids.add(message['id'] as String)) throw const BackupCorruptException();
    service._sessions.partsFromJson(message['parts'] as List);
    message['incomplete'] as bool?;
    message['createdAt'] as num?;
  }
  await apply(raw, messages);
});

Future<ImportResult> _restoreBackupChat(
  ConfigService service,
  List<StagedBackupEntry> packets,
  Map<String, dynamic> preview,
  Map<String, String> fileIds,
  Map<String, List<SessionRow>> historyIndex,
  List<Future<void> Function()> cleanups,
  BackupCancellation? cancellation,
  BackupDecodeObserver? observer,
  MergeCopyTitle copyTitle,
) async {
  Map<String, dynamic>? header;
  String? firstUser;
  var incomingCount = 0;
  var expectedRecord = 0;
  final messageIds = <String>{};
  for (final packet in packets) {
    cancellation?.check();
    if (packet.meta['firstRecord'] != null &&
        packet.meta['firstRecord'] != expectedRecord) {
      throw const BackupCorruptException();
    }
    await _withBackupChat(service, packet, preview, observer, (
      raw,
      messages,
    ) async {
      final identity = {...raw}..remove('messages');
      if (header != null && jsonEncode(header) != jsonEncode(identity)) {
        throw const BackupCorruptException();
      }
      header ??= identity;
      for (final message in messages) {
        if (!messageIds.add(message['id'] as String)) {
          throw const BackupCorruptException();
        }
        if (firstUser == null && message['role'] == 'user') {
          firstUser = service._incomingText(message);
        }
      }
      incomingCount += messages.length;
    });
    expectedRecord += packet.meta['jsonRecords'] as int? ?? 1;
  }
  final rawHeader = header!;
  final fingerprint =
      '${SessionKind.parse(rawHeader['kind'] as String?).name}|'
      '${service._historyBodyFingerprint(firstUser, rawHeader['title'] as String? ?? '', (rawHeader['createdAt'] as num?)?.toInt() ?? 0)}';
  final incomingId = rawHeader['id'] as String;
  final sameId = await service._sessions.sessionById(incomingId);
  final sameKind =
      sameId?.kind == SessionKind.parse(rawHeader['kind'] as String?);
  final candidates = <SessionRow>[
    if (sameKind) ?sameId,
    ...?historyIndex[fingerprint]?.where((row) => row.id != incomingId),
  ];
  SessionRow? local;
  var decision = candidates.isEmpty && sameId == null
      ? _Decision.add
      : _Decision.fork;
  // A merge never shows a hidden reply: a Hide on either message of a matched
  // pair carries over, and a Hide alone never makes the chats divergent.
  var hideLocal = const <String>[];
  var keepHidden = const <String>{};
  // The pictures a skipped conversation's copy here lacks and the backup
  // has: each message's, as this device's id to the restored one.
  var repairLocal = const <String, (Map<String, String>, List<String>)>{};
  for (final candidate in candidates) {
    final iterator = StreamIterator(
      service._sessions.streamMessagesFor(candidate.id),
    );
    var compared = 0;
    var exhausted = false;
    var diverged = false;
    final localToHide = <String>[];
    final incomingToHide = <String>{};
    final localToRepair = <String, (Map<String, String>, List<String>)>{};
    try {
      for (final packet in packets) {
        if (diverged || exhausted) break;
        await _withBackupChat(service, packet, preview, observer, (
          _,
          messages,
        ) async {
          for (final message in messages) {
            cancellation?.check();
            if (!await iterator.moveNext()) {
              exhausted = true;
              break;
            }
            compared++;
            final repairs =
                service._sameBackupMessage(iterator.current, message)
                ? await _sameBackupMedia(
                    service,
                    iterator.current,
                    message,
                    fileIds,
                  )
                : null;
            if (repairs == null) {
              diverged = true;
              break;
            }
            if (repairs.isNotEmpty) {
              localToRepair[iterator.current.id] = (
                repairs,
                [
                  for (final part in iterator.current.message.parts)
                    if (switch (part) {
                          ImagePart(:final fileId) => fileId,
                          FilePart(:final fileId) => fileId,
                          _ => null,
                        }
                        case final id? when repairs.containsKey(id))
                      id,
                ],
              );
            }
            final hidden = message['hidden'] == true;
            if (hidden && !iterator.current.hidden) {
              localToHide.add(iterator.current.id);
            } else if (!hidden && iterator.current.hidden) {
              incomingToHide.add(message['id'] as String);
            }
          }
        });
      }
      if (!diverged && !exhausted) {
        decision = _Decision.skip;
        hideLocal = localToHide;
        repairLocal = localToRepair;
        break;
      }
      if (!diverged &&
          exhausted &&
          incomingCount > compared &&
          candidate.id == incomingId) {
        local = candidate;
        decision = _Decision.update;
        keepHidden = incomingToHide;
      }
    } finally {
      await iterator.cancel();
    }
  }
  if (decision == _Decision.skip) {
    for (final id in hideLocal) {
      await service._sessions.setMessageHidden(id, true);
    }
    // The backup's pictures take the place of those missing here: each
    // restored file gains a reference per use, and each missing one gives
    // its back once the restore commits.
    final released = <String>[];
    for (final MapEntry(key: messageId, value: (ids, uses))
        in repairLocal.entries) {
      await service._sessions.repointAttachments(messageId, ids);
      for (final id in uses) {
        await service._attachments.incRef(ids[id]!);
        released.add(id);
      }
    }
    if (released.isNotEmpty) {
      cleanups.add(() async {
        for (final id in released) {
          await service._attachments.decRef(id);
        }
      });
    }
    final changed = hideLocal.isNotEmpty || repairLocal.isNotEmpty;
    return ImportResult(
      providers: 0,
      models: 0,
      tags: 0,
      sessionsUpdated: changed ? 1 : 0,
      sessionsSkipped: changed ? 0 : 1,
    );
  }
  if (decision == _Decision.update && local != null) {
    // Release only one turn's media list at a time after commit; stage a small
    // log so neither a transcript nor all of its attachment occurrences linger.
    final log = File('${packets.first.file.path}.replaced');
    final sink = log.openWrite();
    try {
      await for (final message in service._sessions.streamMessagesFor(
        local.id,
      )) {
        for (final part in message.message.parts) {
          final id = switch (part) {
            ImagePart(:final fileId) => fileId,
            FilePart(:final fileId) => fileId,
            _ => null,
          };
          if (id != null) sink.writeln(id);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    cleanups.add(() async {
      await for (final id
          in log
              .openRead()
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        await service._attachments.decRef(id);
      }
      await log.delete();
    });
    await service._sessions.deleteSession(local.id);
  }
  SessionRow? written;
  for (final packet in packets) {
    cancellation?.check();
    await _withBackupChat(service, packet, preview, observer, (
      raw,
      messages,
    ) async {
      for (final message in messages) {
        if (keepHidden.contains(message['id'])) message['hidden'] = true;
      }
      final used = <String>{};
      final fresh = written == null;
      written = await service._writeSession(
        raw,
        messages,
        fileIds,
        used,
        copyTitle: fresh && decision == _Decision.fork ? copyTitle : null,
        appendTo: written,
        forkMessages: decision == _Decision.fork,
      );
      for (final id in used) {
        await service._attachments.incRef(id);
      }
    });
  }
  final updatedCandidates = historyIndex.putIfAbsent(fingerprint, () => []);
  updatedCandidates.removeWhere((row) => row.id == written!.id);
  updatedCandidates.add(written!);
  return ImportResult(
    providers: 0,
    models: 0,
    tags: 0,
    sessionsNew: decision == _Decision.add ? 1 : 0,
    sessionsUpdated: decision == _Decision.update ? 1 : 0,
    sessionsForked: decision == _Decision.fork ? 1 : 0,
  );
}

/// Whether [local]'s images and files are [incoming]'s: null when they
/// differ, else the pictures to repair, as this device's id to the restored
/// one. A file missing here (no row or no file) that the backup brings is
/// the same file, to repair from the backup's copy.
Future<Map<String, String>?> _sameBackupMedia(
  ConfigService service,
  StoredMessage local,
  Map<String, dynamic> incoming,
  Map<String, String> fileIds,
) async {
  final own = service._sessions
      .partsToJson(local.message.parts)
      .where((part) => part['t'] == 'image' || part['t'] == 'file')
      .toList();
  final other = (incoming['parts'] as List)
      .whereType<Map<String, dynamic>>()
      .where((part) => part['t'] == 'image' || part['t'] == 'file')
      .toList();
  if (own.length != other.length) return null;
  final repairs = <String, String>{};
  for (var i = 0; i < own.length; i++) {
    if (own[i]['t'] != other[i]['t']) return null;
    final a = own[i]['fileId'] as String;
    final b = fileIds[other[i]['fileId']] ?? other[i]['fileId'] as String;
    if (a == b) continue;
    Future<File?> stored(String id) async {
      final path = await service._attachments.backingPath(id);
      return path != null && await File(path).exists() ? File(path) : null;
    }

    final aFile = await stored(a), bFile = await stored(b);
    if (bFile == null) return null;
    if (aFile == null) {
      // Only a file this restore brings repairs one missing here.
      final earlier = repairs[a];
      if (a.isEmpty ||
          !fileIds.containsKey(other[i]['fileId']) ||
          (earlier != null && earlier != b)) {
        return null;
      }
      repairs[a] = b;
      continue;
    }
    if (await aFile.length() != await bFile.length()) return null;
    if (await sha256.bind(aFile.openRead()).first !=
        await sha256.bind(bFile.openRead()).first) {
      return null;
    }
  }
  return repairs;
}

Future<_BackupApplyContext> _prepareBackupChunks(
  ConfigService service,
  StagedBackup staged,
  BackupDestinationResolver? resolver,
  BackupDecodeObserver? observer,
  BackupCancellation? cancellation,
) async {
  final providers = <String>{};
  final search = <String>{};
  final mcp = <String>{};
  final changes = <BackupDestinationChange>[];
  final routes = <String, String>{};
  for (final entry in staged.entries) {
    cancellation?.check();
    if (const {'chat', 'call', 'drawing', 'attachment'}.contains(entry.kind)) {
      continue;
    }
    if (!const {
      'providers',
      'models',
      'tags',
      'settings',
      'websearch',
      'agents',
      'savedWords',
      'mcpServers',
    }.contains(entry.kind)) {
      throw const BackupCorruptException();
    }
    await _withBackupData(entry, observer, (data) async {
      if (data.length != 1 || !data.containsKey(entry.kind)) {
        throw const BackupCorruptException();
      }
      if (entry.kind == 'settings' &&
          entry.meta['scope'] == 'providers' &&
          (data['settings'] as Map).keys.any(
            (key) => !(key as String).startsWith('search.'),
          )) {
        throw const BackupCorruptException();
      }
      for (final raw in data['providers'] as List? ?? const []) {
        if (!providers.add((raw as Map)['id'] as String)) {
          throw const BackupCorruptException();
        }
      }
      for (final raw in data['mcpServers'] as List? ?? const []) {
        if (!mcp.add((raw as Map)['id'] as String)) {
          throw const BackupCorruptException();
        }
      }
      if (data.containsKey('websearch')) {
        search.addAll(_backupSearchEngines(data).keys);
      }
      for (final change in await _backupDestinationChanges(service, data)) {
        final key = '${change.kind}:${change.id}';
        if (routes[key] != null && routes[key] != change.token) {
          throw const BackupCorruptException();
        }
        if (routes[key] == null) changes.add(change);
        routes[key] = change.token;
      }
    });
  }
  final approved = resolver == null || changes.isEmpty
      ? <String>{}
      : (await resolver(
          List.unmodifiable(changes),
        )).intersection(changes.map((change) => change.token).toSet());
  cancellation?.check();
  return _BackupApplyContext(approved, providers, search, mcp);
}

Future<void> _applyBackupMetadata(
  ConfigService service,
  List<StagedBackupEntry> entries,
  _BackupApplyContext context,
  ImportMode mode,
  Map<String, String> fileIds,
  List<Future<void> Function()> cleanups,
  List<ImportResult> results,
  BackupCancellation? cancellation,
  BackupDecodeObserver? observer,
) async {
  for (final scopeKind in [BackupKind.settings, BackupKind.providers]) {
    for (final kind in [
      'settings',
      'agents:skills',
      'agents:agents',
      'savedWords',
      'providers',
      'models',
      'tags',
      'websearch',
      'mcpServers',
    ]) {
      for (final entry in entries) {
        if (entry.kind != kind.split(':').first) continue;
        if (backupKind(entry.meta['scope'] as String? ?? entry.kind) !=
            scopeKind) {
          continue;
        }
        cancellation?.check();
        await _withBackupData(entry, observer, (data) async {
          if (kind.startsWith('agents:')) {
            final section = data['agents'] as Map<String, dynamic>;
            // Freeze inherited legacy Web while the original Skill payloads
            // still exist, before split restoration replaces them with rows.
            final canonicalAgents = AgentBackup.parse(section)!.agents;
            section['agents'] = canonicalAgents;
            if (kind == 'agents:skills') {
              section['agents'] = <Object?>[];
              for (final raw in section['skills'] as List? ?? const []) {
                final skill = raw as Map<String, dynamic>;
                final avatar = skill['avatar'];
                if (avatar is String && avatar.startsWith('file:')) {
                  final id = fileIds[avatar.substring(5)];
                  skill['avatar'] = id == null ? '' : 'file:$id';
                  if (id != null) await service._attachments.incRef(id);
                }
              }
            } else {
              final skills = <Map<String, dynamic>>[];
              final seen = <String>{};
              for (final raw in section['agents'] as List? ?? const []) {
                final agent = raw as Map<String, dynamic>;
                final ids = <String>[];
                for (final rawId in agent['skillIds'] as List? ?? const []) {
                  final id = service._skillIdMap[rawId] ?? rawId as String;
                  final skill = await service._agents?.skillById(id);
                  if (skill == null) continue;
                  ids.add(id);
                  if (seen.add(id)) {
                    skills.add({...AgentSchema.emitSkill(skill), 'id': id});
                  }
                }
                agent['skillIds'] = ids;
                final avatar = agent['avatar'];
                if (avatar is String && avatar.startsWith('file:')) {
                  final id = fileIds[avatar.substring(5)];
                  agent['avatar'] = id == null ? '' : 'file:$id';
                  if (id != null) await service._attachments.incRef(id);
                }
              }
              section['skills'] = skills;
            }
          }
          results.add(
            await service._importConfig(
              _backupEnvelope(data),
              mode: mode,
              stagedFileIds: fileIds,
              afterCommit: cleanups,
              chunkContext: context,
            ),
          );
        });
      }
    }
  }
  final settings = service._settings;
  if (context.retainLookups && settings != null) {
    // As Weather's below: both the words and their pins are merged by now.
    final words = await settings.getString('dictionary.recentLookups');
    if (words != null) {
      final pins = await settings.getString('dictionary.recentLookups.pinned');
      final (kept, keys) = retainRecentLookups(
        (jsonDecode(words) as List).whereType<String>().toList(),
        pins == null
            ? const <String>[]
            : (jsonDecode(pins) as List).whereType<String>().toList(),
      );
      await settings.setAll({
        'dictionary.recentLookups': jsonEncode(kept),
        'dictionary.recentLookups.pinned': jsonEncode(keys),
      });
    }
  }
  if (context.retainWeather && settings != null) {
    // Both records have now been merged. Applying the cap earlier would lose
    // incoming places whose pins lived in a subsequent chunk.
    final cities = await settings.getString('weather.recentCities');
    if (cities != null) {
      final pins = await settings.getString('weather.recentCities.pinned');
      final (retained, keys) = retainRecentCities(
        (jsonDecode(cities) as List)
            .map(GeoCity.fromJson)
            .whereType<GeoCity>()
            .toList(),
        pins == null
            ? const <String>[]
            : (jsonDecode(pins) as List).whereType<String>().toList(),
      );
      await settings.setAll({
        'weather.recentCities': jsonEncode([
          for (final city in retained) city.toJson(),
        ]),
        'weather.recentCities.pinned': jsonEncode(keys),
      });
    }
  }
}
