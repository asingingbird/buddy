part of 'config_service.dart';

Future<void> _afterBackupCommit(Future<void> Function() action) async {
  try {
    await action();
  } on Object catch (error) {
    AppLog.logLazy('backup', () => 'post-commit backup step failed: $error');
  }
}

/// Each attachment [value] names, once per occurrence.
List<String> _backupFileOccurrences(Object? value) =>
    AttachmentReferences.idsIn(value);

Future<Map<String, dynamic>> _readBackupData(StagedBackupEntry entry) {
  final path = entry.file.path;
  return Isolate.run(
    () async =>
        jsonDecode(await File(path).readAsString()) as Map<String, dynamic>,
  );
}

String _backupEnvelope(Map<String, dynamic> payload) => jsonEncode({
  'version': ConfigService.exportVersion,
  'payload': payload,
  'payloadSha256': ConfigService._digestOf(payload),
});

ImportResult _sumBackupResults(List<ImportResult> results, RestoredKeys keys) {
  int sum(int Function(ImportResult) field) =>
      results.fold(0, (total, result) => total + field(result));
  return ImportResult(
    providers: sum((r) => r.providers),
    models: sum((r) => r.models),
    tags: sum((r) => r.tags),
    sessionsNew: sum((r) => r.sessionsNew),
    sessionsUpdated: sum((r) => r.sessionsUpdated),
    sessionsSkipped: sum((r) => r.sessionsSkipped),
    sessionsForked: sum((r) => r.sessionsForked),
    drawings: sum((r) => r.drawings),
    savedWords: sum((r) => r.savedWords),
    callSessions: sum((r) => r.callSessions),
    callTurns: sum((r) => r.callTurns),
    agents: sum((r) => r.agents),
    skills: sum((r) => r.skills),
    mcpServers: sum((r) => r.mcpServers),
    notRestored: [for (final r in results) ...r.notRestored],
    searchOverridesOff: [for (final r in results) ...r.searchOverridesOff],
    secrets: sum((r) => r.secrets) + keys.changed,
    secretsUnchanged: sum((r) => r.secretsUnchanged) + keys.unchanged,
  );
}
