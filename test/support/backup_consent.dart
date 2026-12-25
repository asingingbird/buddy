import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/services/agents/agent_backup.dart'
    show SkillConflictResolver;
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:path_provider/path_provider.dart';

/// Round-trip fixtures deliberately approve all displayed destinations. Tests
/// of default-keep and individual consent omit this resolver or choose tokens.
Future<Set<String>> approveBackupDestinations(
  List<BackupDestinationChange> changes,
) async => changes.map((change) => change.token).toSet();

/// Build authenticated BDY3 fixtures, then exercise the same import users run.
Future<ImportResult> restoreFixture(
  ConfigService service,
  AppDatabase database,
  String metadata, {
  ImportMode mode = ImportMode.merge,
  bool restoreSecrets = true,
  SkillConflictResolver? resolveSkillConflicts,
  BackupDestinationResolver? resolveDestinations,
}) async {
  final envelope = jsonDecode(metadata) as Map<String, dynamic>;
  final payload = (envelope['payload'] as Map?)?.cast<String, dynamic>() ?? {};
  final temporary = await Directory.systemTemp.createTemp('fixture-bdy3-');
  final file = File('${temporary.path}/fixture.bbk');
  try {
    final entries = <BackupEntry>[];
    final previews = <Map<String, dynamic>>[];
    void add(String id, String kind, Map<String, dynamic> data) {
      final bytes = utf8.encode(jsonEncode(data));
      entries.add(BackupEntry.bytes(id, kind, bytes));
      if (kind == 'chat' || kind == 'call') {
        final row =
            (data[kind == 'chat' ? 'sessions' : 'callSessions'] as List).first
                as Map;
        previews.add({
          'id': id,
          'kind': kind,
          'title': row['title'] ?? '',
          'bytes': bytes.length,
        });
      }
    }

    for (final kind in [
      'settings',
      'agents',
      'savedWords',
      'providers',
      'models',
      'tags',
      'websearch',
    ]) {
      if (payload.containsKey(kind)) add(kind, kind, {kind: payload[kind]});
    }
    for (final raw in payload['sessions'] as List? ?? const []) {
      final row = raw as Map<String, dynamic>;
      add(row['id'] as String, 'chat', {
        'sessions': [row],
      });
    }
    final calls = payload['callSessions'] as List? ?? const [];
    final knownCalls = {for (final row in calls) (row as Map)['id']};
    for (var i = 0; i < calls.length; i++) {
      final row = calls[i] as Map;
      add(row['id'] as String, 'call', {
        'callSessions': [row],
        'callTurns': [
          for (final turn in payload['callTurns'] as List? ?? const [])
            if ((turn as Map)['sessionId'] == row['id'] ||
                i == 0 && !knownCalls.contains(turn['sessionId']))
              turn,
        ],
      });
    }
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: {'exportVersion': envelope['version'], 'entries': previews},
      entries: Stream.fromIterable(entries),
      secrets: (payload['secrets'] as Map?)?.cast<String, String>() ?? const {},
      iterations: 100000,
      temporaryDirectory: temporary,
    );
    return await service.importBackup(
      file,
      'Tr0ubad0ur&3',
      database,
      mode: mode,
      restoreSecrets: restoreSecrets,
      resolveSkillConflicts: resolveSkillConflicts,
      resolveDestinations: resolveDestinations,
      supportDirectory: await getApplicationSupportDirectory(),
    );
  } finally {
    await temporary.delete(recursive: true);
  }
}
