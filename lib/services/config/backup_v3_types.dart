import 'dart:async';
import 'dart:io';

class WrongPassphrase implements Exception {
  const WrongPassphrase();
}

class BackupCancelled implements Exception {
  const BackupCancelled();
}

class BackupCancellation {
  bool _cancelled = false;
  Completer<void>? _signal;
  Future<void> get whenCancelled => (_signal ??= Completer<void>()).future;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _signal?.complete();
  }

  void check() {
    if (_cancelled) throw const BackupCancelled();
  }
}

enum BackupPhase {
  preparing,
  exporting,
  saving,
  checking,
  restoring,
  finishing,
}

enum BackupKind { settings, providers, chat, drawing, call }

class BackupProgress {
  const BackupProgress({
    required this.phase,
    required this.fraction,
    this.kind,
    this.current = 0,
    this.total = 0,
    this.includesKeys = false,
    this.completedBytes = 0,
    this.totalBytes,
  });
  final BackupPhase phase;
  final BackupKind? kind;
  final int current;
  final int total;
  final double fraction;
  final bool includesKeys;

  /// Plaintext work completed in this phase, never compressed file bytes.
  final int completedBytes;

  /// Exact phase work size; null while preparation has not discovered it yet.
  final int? totalBytes;
}

BackupKind backupKind(String kind) => switch (kind) {
  'chat' => BackupKind.chat,
  'drawing' => BackupKind.drawing,
  'call' => BackupKind.call,
  'providers' ||
  'models' ||
  'tags' ||
  'websearch' ||
  'mcpServers' ||
  'secrets' => BackupKind.providers,
  _ => BackupKind.settings,
};

class BackupRecord {
  const BackupRecord(
    this.bytes, {
    this.files = const [],
    this.jsonPath,
    this.jsonValue,
    this.jsonLength = 0,
  });
  final List<int> bytes;
  final List<String> files;
  final List<Object>? jsonPath;
  final Object? jsonValue;
  final int jsonLength;
}

class BackupEntry {
  const BackupEntry(
    this.id,
    this.kind,
    this.open, {
    this.meta = const {},
    this.records,
    this.jsonHeader,
    this.prepare,
    this.dependencies = const [],
  });

  factory BackupEntry.bytes(
    String id,
    String kind,
    List<int> bytes, {
    Map<String, dynamic> meta = const {},
  }) => BackupEntry(id, kind, () => Stream.value(bytes), meta: meta);

  factory BackupEntry.file(
    String id,
    File file, {
    Map<String, dynamic> meta = const {},
  }) => BackupEntry(id, 'attachment', file.openRead, meta: meta);

  final String id;
  final String kind;
  final Map<String, dynamic> meta;
  final Stream<List<int>> Function() open;
  final List<BackupRecord>? records;
  final Map<String, dynamic>? jsonHeader;
  final Future<BackupEntry> Function()? prepare;
  final List<BackupEntry> dependencies;

  Future<BackupEntry> materialize() => prepare?.call() ?? Future.value(this);
}

class StagedBackupEntry {
  const StagedBackupEntry(
    this.id,
    this.kind,
    this.meta,
    this.file, {
    this.chunk = 0,
    this.size = 0,
  });
  final String id;
  final String kind;
  final Map<String, dynamic> meta;
  final File file;
  final int chunk;
  final int size;
}

typedef BackupDecodeObserver =
    void Function(StagedBackupEntry entry, bool active, int bytes);

class StagedBackup {
  const StagedBackup(this.directory, this.header, this.entries, this.secrets);
  final Directory directory;
  final Map<String, dynamic> header;
  final List<StagedBackupEntry> entries;
  final Map<String, String> secrets;
  Future<void> dispose() async => directory.delete(recursive: true);
}

typedef BackupPlanningObserver =
    void Function(String scope, int livePayloadBytes);
