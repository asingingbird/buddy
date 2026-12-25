import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final legacyColumns in [false, true]) {
    test(
      'real file opens when stamped v1 (legacy columns=$legacyColumns)',
      () async {
        final root = await Directory.systemTemp.createTemp('migration-stamp-');
        final file = File('${root.path}/buddy.sqlite');
        addTearDown(() => root.delete(recursive: true));
        var db = AppDatabase(NativeDatabase(file));
        await db.customStatement(
          'INSERT INTO skills(id, name, instructions, origin, created_at, updated_at) '
          "VALUES ('skill', 'My skill', 'Rules', 'imported', 11, 22)",
        );
        if (legacyColumns) {
          await db.customStatement(
            "ALTER TABLE skills ADD COLUMN knowledge TEXT NOT NULL DEFAULT ''",
          );
          await db.customStatement(
            "ALTER TABLE skills ADD COLUMN tools TEXT NOT NULL DEFAULT '[]'",
          );
          await db.customStatement(
            "UPDATE skills SET knowledge = 'Reference', tools = '[\"web\"]'",
          );
        }
        final before =
            (await db.customSelect('SELECT * FROM skills').getSingle()).data;
        await db.close();
        final raw = sqlite3.open(file.path);
        raw.execute('PRAGMA user_version = 1');
        raw.close();
        db = AppDatabase(
          NativeDatabase.createBackgroundConnection(
            file,
            setup: (raw) => PreMigrationBackup.run(
              raw,
              targetVersion: AppDatabase.currentSchemaVersion,
            ),
          ),
        );
        try {
          final after =
              (await db.customSelect('SELECT * FROM skills').getSingle()).data;
          expect(after['id'], 'skill');
          expect(
            after['instructions'],
            legacyColumns ? 'Rules\n\n### Reference\nReference' : 'Rules',
          );
          if (!legacyColumns) {
            expect(
              after,
              before,
              reason: 'a previously completed cutover is not applied twice',
            );
          }
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .read<int>('user_version'),
            AppDatabase.currentSchemaVersion,
          );
        } finally {
          await db.close();
        }
      },
    );
  }
}
