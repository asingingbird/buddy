import 'dart:io';

import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// A schema upgrade rewrites tables in place, so the database must be copied
/// first: if the upgrade fails, the copy is the user's only way back.
void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('db-backup');
    path = p.join(dir.path, 'buddy.sqlite');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Database open({required int version}) {
    final db = sqlite3.open(path);
    db.execute('CREATE TABLE IF NOT EXISTS notes (body TEXT)');
    db.execute("INSERT INTO notes VALUES ('keep me')");
    db.userVersion = version;
    return db;
  }

  List<String> backups() => [
    for (final f in dir.listSync())
      if (p.basename(f.path).endsWith('.bak')) p.basename(f.path),
  ]..sort();

  test('copies the database before an upgrade', () {
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20);
    db.close();

    expect(backups(), ['buddy.sqlite.v18.bak']);
    final copy = sqlite3.open(p.join(dir.path, 'buddy.sqlite.v18.bak'));
    addTearDown(copy.close);
    expect(copy.select('SELECT body FROM notes').single['body'], 'keep me');
    expect(copy.userVersion, 18);
  });

  test('does nothing when the schema is already current', () {
    final db = open(version: 20);
    PreMigrationBackup.run(db, targetVersion: 20);
    db.close();
    expect(backups(), isEmpty);
  });

  test('does nothing for a brand-new database', () {
    final db = sqlite3.open(path);
    PreMigrationBackup.run(db, targetVersion: 20);
    db.close();
    expect(backups(), isEmpty);
  });

  test('does nothing for an in-memory database', () {
    final db = sqlite3.openInMemory()..userVersion = 5;
    expect(
      () => PreMigrationBackup.run(db, targetVersion: 20),
      returnsNormally,
    );
    db.close();
    expect(backups(), isEmpty);
  });

  test('keeps every recovery copy within the window, regardless of mtime', () {
    final created = DateTime.utc(2026, 11, 1);
    for (final version in [15, 16, 17, 18]) {
      final db = open(version: version);
      PreMigrationBackup.run(db, targetVersion: 20, now: created);
      db.close();
      File('$path.v$version.bak').setLastModifiedSync(DateTime.utc(2000));
    }
    PreMigrationBackup.expire(path, now: created.add(const Duration(days: 6)));
    expect(backups(), [
      'buddy.sqlite.v15.bak',
      'buddy.sqlite.v16.bak',
      'buddy.sqlite.v17.bak',
      'buddy.sqlite.v18.bak',
    ]);
  });

  test('expires only beyond seven days using recorded creation time', () {
    final created = DateTime.utc(2026, 11, 1);
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20, now: created);
    db.close();
    final copy = File('$path.v18.bak');
    copy.setLastModifiedSync(created.add(const Duration(days: 30)));
    PreMigrationBackup.expire(path, now: created.add(const Duration(days: 7)));
    expect(copy.existsSync(), isTrue);
    PreMigrationBackup.expire(
      path,
      now: created.add(const Duration(days: 7, microseconds: 1)),
    );
    expect(copy.existsSync(), isFalse);
    expect(File('${copy.path}.created').existsSync(), isFalse);
  });

  test('deletion and manual restore do not reset copy creation time', () {
    final created = DateTime.utc(2026, 11, 1);
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20, now: created);
    db.execute('DELETE FROM notes');
    expect(db.select('SELECT * FROM notes'), isEmpty);
    db.close();
    final copy = File('$path.v18.bak');
    copy.copySync(path);
    final restored = sqlite3.open(path);
    expect(restored.select('SELECT body FROM notes').single['body'], 'keep me');
    PreMigrationBackup.run(
      restored,
      targetVersion: 20,
      now: created.add(const Duration(days: 6)),
    );
    restored.close();
    PreMigrationBackup.expire(path, now: created.add(const Duration(days: 6)));
    expect(copy.existsSync(), isTrue);
    PreMigrationBackup.expire(path, now: created.add(const Duration(days: 8)));
    expect(copy.existsSync(), isFalse);
  });

  test('legacy copies get one durable window, never inferred from mtime', () {
    final created = DateTime.utc(2026, 11, 1);
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20, now: created);
    db.close();
    File('$path.v18.bak.created').deleteSync();
    final adopted = created.add(const Duration(days: 10));
    PreMigrationBackup.expire(path, now: adopted);
    expect(backups(), isNotEmpty);
    PreMigrationBackup.expire(path, now: adopted.add(const Duration(days: 8)));
    expect(backups(), isEmpty);
  });

  test('a copy recorded ahead of the clock gets seven days from now', () {
    final now = DateTime.utc(2026, 11, 6);
    final db = open(version: 18);
    // Made while the clock ran a year fast, then corrected.
    PreMigrationBackup.run(db, targetVersion: 20, now: DateTime.utc(2027, 11));
    db.close();
    final copy = File('$path.v18.bak');
    PreMigrationBackup.expire(path, now: now);
    expect(copy.existsSync(), isTrue);
    PreMigrationBackup.expire(path, now: now.add(const Duration(days: 7)));
    expect(copy.existsSync(), isTrue);
    PreMigrationBackup.expire(
      path,
      now: now.add(const Duration(days: 7, microseconds: 1)),
    );
    expect(copy.existsSync(), isFalse);
    expect(File('${copy.path}.created').existsSync(), isFalse);
  });

  test('a copy whose final rename failed is removed by the next open', () {
    final created = DateTime.utc(2026, 11, 1);
    // A non-empty directory at the copy's name makes the rename fail.
    File(p.join('$path.v18.bak', 'blocker')).createSync(recursive: true);
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20, now: created);
    db.close();
    final leftover = File('$path.v18.bak.tmp');
    final record = File('$path.v18.bak.created');
    expect(leftover.existsSync(), isTrue);
    expect(record.existsSync(), isTrue);
    PreMigrationBackup.expire(path, now: created);
    expect(leftover.existsSync(), isFalse);
    expect(record.existsSync(), isFalse);
    expect(Directory('$path.v18.bak').existsSync(), isTrue);
  });

  test('backup creation alone never expires copies on a failed open', () {
    final db = open(version: 18);
    PreMigrationBackup.run(db, targetVersion: 20, now: DateTime.utc(2000));
    PreMigrationBackup.run(db, targetVersion: 20);
    db.close();
    expect(backups(), ['buddy.sqlite.v18.bak']);
  });
}
