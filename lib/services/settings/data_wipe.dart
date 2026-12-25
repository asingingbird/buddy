import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../app/instance_lock.dart';
import '../../core/buddy_temp_dir.dart';
import '../../core/drop_staging.dart';
import '../../data/db/database.dart' show AppDatabase;
import '../../data/db/database_provider.dart';
import '../../data/repos/mcp_server_repo.dart' show McpServerConfig;
import '../../data/secure/secure_key_store.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../../features/chat/chat_controller.dart';
import '../../features/models/model_download_coordinator.dart';
import '../network/proxy_settings_store.dart';
import '../search/search_config.dart';
import '../weather/waqi_token_store.dart';

final dataWipeProvider = Provider<DataWipe>(
  (ref) => DataWipe(
    db: ref.read(appDatabaseProvider),
    keys: ref.read(secureKeyStoreProvider),
    beforeWipe: () async {
      await ref.read(chatControllerProvider.notifier).retireStreams();
      await ref
          .read(modelDownloadCoordinatorProvider.notifier)
          .retireDownloads();
    },
  ),
);

/// Erases everything Buddy has stored on this device, as if it had just been
/// installed: conversations and every other row in the database, API keys and
/// tokens, downloaded models, attachments, recordings and logs.
///
/// The order matters. Secrets go FIRST: the store's own list (orphans
/// included) plus whatever the providers table, search configuration and
/// mcp_servers table still name, so all must exist. Then the database is
/// emptied (mcp_servers with every other table), and last
/// the files.
class DataWipe {
  DataWipe({
    required this.db,
    required this.keys,
    this._beforeWipe,
    Future<Directory> Function()? supportDir,
    Future<Directory> Function()? tempDir,
    Future<Directory> Function()? cacheDir,
    Future<Directory> Function()? appTempDir,
    bool Function(Directory)? tempIsPrivate,
  }) : _supportDir = supportDir ?? getApplicationSupportDirectory,
       _tempDir = tempDir ?? getTemporaryDirectory,
       _tempIsPrivate = tempIsPrivate ?? buddyTempIsPrivate,
       _cacheDir =
           cacheDir ?? (tempDir == null ? getApplicationCacheDirectory : null),
       _appTempDir =
           appTempDir ??
           (tempDir == null && Platform.isIOS
               ? () async => Directory.systemTemp
               : null);

  final AppDatabase db;
  final SecureKeyStore keys;
  final Future<Directory> Function() _supportDir;
  final Future<Directory> Function() _tempDir;
  final bool Function(Directory) _tempIsPrivate;
  final Future<Directory> Function()? _cacheDir;

  /// iOS only: the app's own `tmp/` (`NSTemporaryDirectory()`, which Dart's
  /// [Directory.systemTemp] follows through `TMPDIR`). path_provider's
  /// temporary directory is `Library/Caches` there, while image_picker,
  /// file_selector's copies and the OS-open inbox all write into `tmp/`.
  final Future<Directory> Function()? _appTempDir;
  final Future<void> Function()? _beforeWipe;

  /// Folders under the app-support directory that hold user data.
  @visibleForTesting
  static const supportFolders = [
    'attachments',
    'call_audio',
    'on_device_models',
    'speech_models',
    'ocr_models',
    'logs',
    // A backup import unpacks here and removes it when done; a crash
    // mid-import leaves it behind, and it may hold decrypted history.
    'import_staging',
  ];

  /// Files under the app-support directory that hold user data.
  @visibleForTesting
  static const supportFiles = [
    'secure_store.enc',
    // Names the files an interrupted backup import moved into place.
    'import_staging.installed',
  ];

  /// Runs the wipe. Each step is best-effort: a locked keyring or a busy file
  /// must not stop the rest from being erased, so failures are counted and
  /// returned rather than thrown.
  Future<int>? _running;

  Future<int> run() => _running ??= _run();

  Future<int> _run() async {
    // Deletion cannot race an old install that recreates its parent directory.
    // Unlike best-effort erasure below, this safety barrier must finish first.
    await _beforeWipe?.call();
    var failures = 0;
    // Every slot the store can list (orphans included), plus every slot the
    // rows still name: a store that cannot list, or a listing that fails
    // (a locked keyring), still loses the keys it can be pointed at.
    final refs = <String>{};
    try {
      refs.addAll(await _referencedSecretRefs());
    } on Object {
      failures++;
    }
    final store = keys;
    if (store is EnumerableSecureKeyStore) {
      try {
        refs.addAll(await store.keyRefs());
      } on Object {
        failures++;
      }
    }
    for (final ref in refs) {
      try {
        await keys.delete(ref);
      } on Object {
        failures++;
      }
    }
    try {
      await _clearDatabase();
    } on Object {
      failures++;
    }
    final support = await _supportDir();
    for (final name in supportFolders) {
      failures += await _delete(Directory(p.join(support.path, name)));
    }
    for (final name in supportFiles) {
      failures += await _delete(File(p.join(support.path, name)));
    }
    if (await support.exists()) {
      await for (final entity in support.list(followLinks: false)) {
        final name = p.basename(entity.path);
        // Unlinking a held lock would let a second process lock a fresh inode.
        if (name == AppInstanceLock.fileName) continue;
        if (name.startsWith('secure_store.enc.') ||
            name.startsWith('backup-export-')) {
          failures += await _delete(entity);
        }
      }
    }
    try {
      await deleteBuddyTempDir();
    } on Object {
      failures++;
    }
    final temp = await _tempDir();
    if (_tempIsPrivate(temp)) {
      failures += await _clearContents(temp);
      final appTempDir = _appTempDir;
      if (appTempDir != null) {
        try {
          final appTemp = await appTempDir();
          if (!p.equals(appTemp.path, temp.path)) {
            failures += await _clearContents(appTemp);
          }
        } on Object {
          failures++;
        }
      }
      // A sandboxed Mac's staged drops, all of them (UNC-86).
      final drops = sandboxDropStaging(temp);
      if (drops != null) failures += await _delete(drops);
    }
    final cacheDir = _cacheDir;
    if (cacheDir != null) {
      try {
        final cache = await cacheDir();
        if (await cache.exists()) {
          await for (final entity in cache.list(followLinks: false)) {
            if (entity is Directory &&
                p.basename(entity.path).startsWith('buddy-temp-')) {
              failures += await _delete(entity);
            }
          }
        }
      } on Object {
        failures++;
      }
    }
    failures += await _deleteDatabaseBackups(support);
    return failures;
  }

  /// Every keyring entry the rows still name: one per provider, one per
  /// stored search-engine key, and one per MCP server (`mcp.<id>.key`). Read
  /// before the database is emptied.
  Future<Set<String>> _referencedSecretRefs() async {
    // The proxy's password (Settings › Network) and Weather's WAQI token,
    // whether or not they are set.
    final refs = <String>{
      ProxySettingsStore.passwordRef,
      WaqiTokenStore.keyRef,
    };
    for (final row in await db.select(db.providers).get()) {
      if (row.keyRef.isNotEmpty) refs.add(row.keyRef);
    }
    for (final row in await db.select(db.mcpServers).get()) {
      refs.add(McpServerConfig.keyRefFor(row.id));
    }
    for (final row in await db.select(db.appMeta).get()) {
      final count = _searchKeyCount.firstMatch(row.key);
      if (count == null) continue;
      final n = int.tryParse(row.value) ?? 0;
      for (var i = 0; i < n; i++) {
        refs.add(SearchConfigRepo.keyRef(count.group(1)!, i));
      }
    }
    return refs;
  }

  static final RegExp _searchKeyCount = RegExp(r'^search\.([^.]+)\.count$');

  /// The copies kept from before each schema upgrade, which hold the same
  /// history as the database, under its name (`buddy.ba.v<N>.bak`). They
  /// live in the app-support folder.
  Future<int> _deleteDatabaseBackups(Directory dir) async {
    if (!await dir.exists()) return 0;
    var failures = 0;
    await for (final entity in dir.list()) {
      final name = p.basename(entity.path);
      if (entity is File &&
          RegExp(
            r'^buddy\.ba\.v\d+\.bak(?:\.created|\.tmp.*)?'
            r'(?:-journal)?$',
          ).hasMatch(name)) {
        failures += await _delete(entity);
      }
    }
    return failures;
  }

  /// Deletes every row of every table, children before parents, and the chat
  /// search index, in one transaction.
  ///
  /// A DELETE only marks pages free: the old text stays readable in the file
  /// until VACUUM rewrites it without them. The database currently uses a
  /// rollback journal; the checkpoints matter only if WAL mode is enabled.
  Future<void> _clearDatabase() async {
    await db.transaction(() async {
      await db.customStatement('PRAGMA defer_foreign_keys = ON');
      await db.customStatement('DELETE FROM message_fts');
      for (final table in db.allTables.toList().reversed) {
        await db.delete(table).go();
      }
      // TEMP triggers belong to this retiring connection only. Install the
      // fence in the same transaction as deletion, so queued stale writers
      // cannot repopulate any table between clearing rows and restarting.
      for (final table in db.allTables) {
        final name = table.actualTableName;
        for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
          await db.customStatement(
            'CREATE TEMP TRIGGER "wipe_${name}_$operation" '
            'BEFORE $operation ON "$name" BEGIN '
            "SELECT RAISE(ABORT, 'Database retired by data wipe'); END",
          );
        }
      }
    });
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  Future<int> _delete(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) await entity.delete(recursive: true);
      return 0;
    } on Object {
      return 1;
    }
  }

  Future<int> _clearContents(Directory dir) async {
    if (!await dir.exists()) return 0;
    var failures = 0;
    await for (final entity in dir.list(followLinks: false)) {
      // Android's runner copies externally opened files into the temporary
      // (cache) directory's incoming/, iOS's into tmp/incoming. These belong
      // to the next importer, not the retiring profile. Preserve the inbox,
      // including native copies not yet delivered to Dart or still being
      // streamed while the wipe runs; never recurse into it. Its picked/
      // holds Buddy's copies of the files this profile picked (documents,
      // agents, skills, backups), which no importer waits for: they go
      // (REG-249 line 5).
      if (entity is Directory && p.basename(entity.path) == 'incoming') {
        failures += await _delete(Directory(p.join(entity.path, 'picked')));
        continue;
      }
      failures += await _delete(entity);
    }
    return failures;
  }
}
