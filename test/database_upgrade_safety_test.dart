import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/db/private_data_directory.dart';
import 'package:drift/drift.dart' show Migrator;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

class _UpgradeDatabase extends AppDatabase {
  _UpgradeDatabase(File file, this.fail) : super(NativeDatabase(file));
  final bool fail;
  @override
  int get schemaVersion => AppDatabase.currentSchemaVersion + 1;
  @override
  Future<void> upgradeSchema(Migrator migrator, int from, int to) async {
    await customStatement('CREATE TABLE migration_probe (value TEXT)');
    await customStatement("INSERT INTO migration_probe VALUES ('complete')");
    if (fail) throw StateError('second migration step failed');
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'failed upgrade rolls back, can retry, and its copy keeps 7 days from the upgraded open',
    () async {
      final root = await Directory.systemTemp.createTemp('upgrade-atomic-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/buddy.sqlite');
      final base = AppDatabase(NativeDatabase(file));
      await base
          .into(base.appMeta)
          .insert(AppMetaCompanion.insert(key: 'history', value: 'keep me'));
      await base.close();
      final snapshotDb = sqlite.sqlite3.open(file.path);
      PreMigrationBackup.run(
        snapshotDb,
        targetVersion: AppDatabase.currentSchemaVersion + 1,
        now: DateTime.utc(2000),
      );
      snapshotDb.close();
      final recovery = File(
        '${file.path}.v${AppDatabase.currentSchemaVersion}.bak',
      );
      final failed = _UpgradeDatabase(file, true);
      await expectLater(
        failed.customSelect('SELECT 1').get(),
        throwsStateError,
      );
      await failed.close();
      final unchanged = sqlite.sqlite3.open(file.path);
      expect(
        recovery.existsSync(),
        isTrue,
        reason: 'failed open must preserve even expired recovery copies',
      );
      expect(unchanged.userVersion, AppDatabase.currentSchemaVersion);
      expect(
        unchanged.select(
          "SELECT name FROM sqlite_master WHERE name = 'migration_probe'",
        ),
        isEmpty,
      );
      expect(
        unchanged
            .select("SELECT value FROM app_meta WHERE key = 'history'")
            .single['value'],
        'keep me',
      );
      unchanged.close();
      final retry = _UpgradeDatabase(file, false);
      expect(
        (await retry.customSelect('SELECT value FROM migration_probe').get())
            .single
            .read<String>('value'),
        'complete',
      );
      await retry.close();
      expect(
        recovery.existsSync(),
        isTrue,
        reason: 'the upgraded open starts the copy window, not expiry',
      );
      final record = File('${recovery.path}.created');
      final stamp = record.readAsStringSync();
      final restamped = DateTime.parse(stamp);
      expect(
        DateTime.now().toUtc().difference(restamped),
        lessThan(const Duration(minutes: 1)),
      );
      final upgraded = sqlite.sqlite3.open(file.path);
      expect(upgraded.userVersion, AppDatabase.currentSchemaVersion + 1);
      upgraded.close();
      final later = _UpgradeDatabase(file, false);
      await later.customSelect('SELECT 1').get();
      await later.close();
      expect(
        record.readAsStringSync(),
        stamp,
        reason: 'only the upgraded open restamps the copy',
      );
      PreMigrationBackup.expire(
        file.path,
        now: restamped.add(PreMigrationBackup.retention),
      );
      expect(recovery.existsSync(), isTrue);
      PreMigrationBackup.expire(
        file.path,
        now: restamped.add(
          PreMigrationBackup.retention + const Duration(seconds: 1),
        ),
      );
      expect(recovery.existsSync(), isFalse);
    },
  );

  test(
    'Linux data directory is private before a key or history file is opened',
    () async {
      final root = await Directory.systemTemp.createTemp('private-data-');
      final data = await Directory('${root.path}/buddy').create();
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(data.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      });
      await Process.run('chmod', ['755', data.path]);
      final secured = await privateDataDirectory();
      final mode = await Process.run('stat', ['-c', '%a', secured.path]);
      expect(mode.exitCode, 0);
      expect((mode.stdout as String).trim(), '700');
      expect(
        secured.listSync(),
        isEmpty,
        reason: 'privacy is established before opening a user file',
      );
    },
    skip: !Platform.isLinux,
  );
}
