part of 'config_service.dart';

class BackupPlan {
  const BackupPlan(this.entries, this.header, this.secrets);
  final List<BackupEntry> entries;
  final Map<String, dynamic> header;
  final Map<String, String> secrets;
}

BackupEntry _lazyBackupEntry(
  ConfigService service,
  String id,
  String kind,
  Future<Map<String, dynamic>> Function() load, {
  bool textOnly = false,
  Map<String, dynamic> meta = const {},
}) {
  Stream<List<int>> open() async* {
    final data = await load();
    yield await _encodeBackupData(textOnly ? _withoutBackupFiles(data) : data);
  }

  return BackupEntry(
    id,
    kind,
    open,
    meta: meta,
    prepare: () async {
      final data = await load();
      final selected = textOnly ? _withoutBackupFiles(data) : data;
      final layout = await _backupRecords(selected);
      final files = <String, Map<String, dynamic>>{};
      _collectBackupFiles(selected, files);
      if (kind == 'settings') {
        for (final fileId in AttachmentReferences.idsInSettings(
          (selected['settings'] as Map).cast<String, dynamic>(),
        )) {
          files[fileId] = const {};
        }
      }
      final dependencies = <BackupEntry>[];
      for (final fileId in files.keys) {
        if (fileId.startsWith('call-audio:')) {
          // A recording the Call-start sweep set aside comes back: a turn
          // being backed up names it.
          final file = await turnAudioFile(fileId.substring(11));
          if (file != null && await file.exists()) {
            dependencies.add(
              BackupEntry.file(
                fileId,
                file,
                meta: const {'mime': 'audio/wav', 'callAudio': true},
              ),
            );
          }
        } else {
          final path = await service._attachments.backingPath(fileId);
          if (path == null || !await File(path).exists()) continue;
          final metadata = await service._attachments.metadata(fileId);
          dependencies.add(
            BackupEntry.file(
              fileId,
              File(path),
              meta: {
                'mime': metadata?.mime ?? 'application/octet-stream',
                'width': metadata?.width,
                'height': metadata?.height,
              },
            ),
          );
        }
      }
      return BackupEntry(
        id,
        kind,
        open,
        meta: meta,
        records: layout.records,
        jsonHeader: layout.header,
        dependencies: dependencies,
      );
    },
  );
}

Future<Map<String, dynamic>> _loadBackupSection(
  ConfigService service,
  String kind,
  BackupSelection selection,
) async {
  if (kind == 'settings' && !selection.settings) {
    return {
      'settings': {
        for (final entry
            in (await service._settings?.allEntries() ?? <String, String>{})
                .entries)
          if (entry.key.startsWith('search.') &&
              !ConfigService._isRedactedFromPlaintext(entry.key))
            entry.key: entry.value,
      },
    };
  }
  final providers = const {
    'providers',
    'models',
    'tags',
    'websearch',
    'mcpServers',
  }.contains(kind);
  final envelope =
      jsonDecode(
            await service.exportConfig(
              includeProviders: providers,
              includeSettings: !providers,
              withKeys: selection.secrets,
            ),
          )
          as Map;
  return {kind: (envelope['payload'] as Map)[kind]};
}

extension StreamedBackupExport on ConfigService {
  Future<BackupPlan> prepareBackup(
    BackupSelection selection, {
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
    Map<String, Map<String, dynamic>> previewSizes = const {},
    void Function(Map<String, int>)? onEstimatedSectionSizes,
  }) async {
    onProgress?.call(
      const BackupProgress(phase: BackupPhase.preparing, fraction: 0),
    );
    final entries = <BackupEntry>[];
    final previews = <Map<String, dynamic>>[];
    final envelope =
        jsonDecode(
              await exportConfig(
                includeProviders: selection.providers || selection.secrets,
                includeSettings: selection.settings,
                withKeys: selection.secrets,
              ),
            )
            as Map<String, dynamic>;
    final payload = envelope['payload'] as Map<String, dynamic>;
    if (selection.secrets && !selection.settings && _settings != null) {
      payload['settings'] = {
        for (final item in (await _settings.allEntries()).entries)
          if (item.key.startsWith('search.') &&
              !ConfigService._isRedactedFromPlaintext(item.key))
            item.key: item.value,
      };
    }
    payload.remove('attachments');
    for (final section in payload.entries) {
      final kind = section.key;
      entries.add(
        _lazyBackupEntry(
          this,
          'section:$kind',
          kind,
          () => _loadBackupSection(this, kind, selection),
          meta: {
            if (kind == 'settings' && !selection.settings) 'scope': 'providers',
          },
        ),
      );
    }
    Future<void> addHistory(
      String id,
      String kind,
      String title,
      Future<Map<String, dynamic>> Function() load, {
      SessionKind sessionKind = SessionKind.chat,
    }) async {
      cancellation?.check();
      final textOnly = selection.textOnly.contains('$kind:$id');
      entries.add(
        _lazyBackupEntry(this, '$kind:$id', kind, load, textOnly: textOnly),
      );
      // A Workshop session is marked, so the history list can name an
      // untitled one as the Workshop does; a reader without the field (an
      // older Buddy, or a backup made before it) treats it as a chat
      // (DATA-47.1).
      final identity = {
        'id': id,
        'kind': kind,
        if (sessionKind != SessionKind.chat) 'sessionKind': sessionKind.name,
        'title': title,
      };
      final cached = previewSizes['$kind:$id'];
      if (cached != null) {
        final size = cached[textOnly ? 'textBytes' : 'bytes'] as int;
        previews.add({
          ...identity,
          'bytes': size,
          'textBytes': cached['textBytes'],
          'textOnly': textOnly,
        });
        return;
      }
      final local = <String, Map<String, dynamic>>{};
      final data = await load();
      _collectBackupFiles(data, local);
      var size = (await _encodeBackupData(
        textOnly ? _withoutBackupFiles(data) : data,
      )).length;
      if (!textOnly) {
        for (final fileId in local.keys) {
          final path = fileId.startsWith('call-audio:')
              ? (await turnAudioFile(fileId.substring(11)))?.path
              : await _attachments.backingPath(fileId);
          if (path != null && await File(path).exists()) {
            size += await File(path).length();
          }
        }
      }
      previews.add({
        ...identity,
        'bytes': size,
        'textBytes': (await _encodeBackupData(
          _withoutBackupFiles(data),
        )).length,
        'textOnly': textOnly,
      });
    }

    for (final session in await _sessions.allSessions(kind: null)) {
      if (selection.chatIds != null &&
          !selection.chatIds!.contains(session.id)) {
        continue;
      }
      await addHistory(
        session.id,
        'chat',
        session.title,
        () async => {
          'sessions': [await _sessionToJson(session, <String, dynamic>{})],
        },
        sessionKind: session.kind,
      );
    }
    for (final session in (await _drawings.backupSessionTitles()).entries) {
      final id = session.key;
      if (selection.drawIds != null && !selection.drawIds!.contains(id)) {
        continue;
      }
      await addHistory(
        id,
        'drawing',
        session.value,
        () async => {
          'drawings': [
            for (final drawing in (await _drawings.forSession(id)).reversed)
              {
                'id': drawing.id,
                'sessionId': drawing.sessionId,
                'sessionTitle': drawing.sessionTitle,
                'prompt': drawing.prompt,
                'modelRef': drawing.modelRef,
                'size': drawing.size,
                'request': drawing.request,
                'parentId': drawing.parentId,
                'createdAt': drawing.createdAt,
                'attachmentId': drawing.attachmentId,
              },
          ],
        },
      );
    }
    final calls = _calls;
    if (calls != null) {
      for (final session in await calls.allSessionRows()) {
        if (selection.callIds != null &&
            !selection.callIds!.contains(session.id)) {
          continue;
        }
        await addHistory(
          session.id,
          'call',
          session.title,
          () async => {
            'callSessions': [_callSessionToJson(session)],
            'callTurns': [
              for (final turn in await calls.turnRowsFor(session.id))
                {
                  ..._callTurnToJson(turn),
                  'audioPath': null,
                  if ((turn.audioPath == null
                          ? null
                          : turnAudioClipName(turn.audioPath!))
                      case final name?)
                    'audioAttachment': 'call-audio:$name',
                },
            ],
          },
        );
      }
    }
    final secrets = <String, String>{};
    if (selection.secrets) {
      final collector = _secrets;
      if (collector != null) {
        secrets.addAll(
          await collector.collect(
            providerIds: (await _repo.allProviders()).map(
              (provider) => provider.id,
            ),
            mcpServerIds: [
              for (final s in await _mcp?.all() ?? const <McpServerConfig>[])
                if (s.hasSecret) s.id,
            ],
            // Only with the proxy's settings (App settings), as a restore
            // writes it only with them (DATA-62.7 A).
            proxyPassword: selection.settings,
          ),
        );
      }
      if (_settings != null) {
        for (final item in (await _settings.allEntries()).entries) {
          // A credential the settings table still holds: a WAQI token an
          // earlier build saved there, until launch moves it to the key
          // store, whose copy wins (DOC-AB17 B).
          if (ConfigService._isSecretKey(item.key) && item.value.isNotEmpty) {
            secrets.putIfAbsent(item.key, () => item.value);
          }
        }
      }
    }
    if (onEstimatedSectionSizes != null) {
      onEstimatedSectionSizes(
        await _backupSectionPreviewSizes(
          this,
          payload,
          selection,
          secrets,
          cancellation,
        ),
      );
    }
    return BackupPlan(entries, {
      'exportVersion': ConfigService.exportVersion,
      'app': 'Buddy',
      'created': DateTime.now().toUtc().toIso8601String(),
      'sections': {
        'providers': selection.providers || selection.secrets,
        'settings': selection.settings,
        'secrets': selection.secrets,
      },
      'entries': previews,
      'secretCount': secrets.length,
    }, secrets);
  }
}

// UI estimates share the metadata snapshot, without adding fields to the file.
Future<Map<String, int>> _backupSectionPreviewSizes(
  ConfigService service,
  Map<String, dynamic> payload,
  BackupSelection selection,
  Map<String, String> secrets,
  BackupCancellation? cancellation,
) async {
  final groups = <String, Map<String, dynamic>>{
    'settings': {},
    'providers': {},
  };
  for (final entry in payload.entries) {
    final scope =
        (entry.key == 'settings' && !selection.settings) ||
            backupKind(entry.key) == BackupKind.providers
        ? 'providers'
        : 'settings';
    groups[scope]![entry.key] = entry.value;
  }
  if (secrets.isNotEmpty) groups['providers']!['secrets'] = secrets;
  cancellation?.check();
  final sizes = await _sectionMetadataSizes(groups);
  for (final group in groups.entries) {
    final files = <String, Map<String, dynamic>>{};
    _collectBackupFiles(group.value, files);
    if (group.value['settings'] case final Map<String, dynamic> settings) {
      for (final id in AttachmentReferences.idsInSettings(settings)) {
        files[id] = const {};
      }
    }
    for (final id in files.keys) {
      cancellation?.check();
      final path = await service._attachments.backingPath(id);
      if (path != null) {
        final file = File(path);
        if (await file.exists()) {
          sizes[group.key] = sizes[group.key]! + await file.length();
        }
      }
    }
  }
  cancellation?.check();
  return sizes;
}

Future<Map<String, int>> _sectionMetadataSizes(
  Map<String, Map<String, dynamic>> groups,
) => Isolate.run(() {
  final encoder = JsonUtf8Encoder();
  final sizes = <String, int>{};
  for (final group in groups.entries) {
    final sink = _BackupSizeSink();
    if (group.value.isNotEmpty) {
      encoder.startChunkedConversion(sink)
        ..add(group.value)
        ..close();
    }
    sizes[group.key] = sink.bytes;
  }
  return sizes;
});

// Counting the codec's chunks avoids retaining another copy of large settings.
class _BackupSizeSink implements Sink<List<int>> {
  int bytes = 0;
  @override
  void add(List<int> data) => bytes += data.length;
  @override
  void close() {}
}
