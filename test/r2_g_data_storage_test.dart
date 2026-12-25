import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('r2-storage');
    path = '${dir.path}/secure_store.enc';
  });
  tearDown(() => dir.deleteSync(recursive: true));
  final hw = LinuxHardwareId(
    sources: HardwareSources(
      machineId: () async => 'machine',
      uid: () => 1000,
      cpuModel: () async => 'cpu',
      boardId: () async => 'board',
      primaryMac: () async => 'mac',
      rootDiskId: () async => 'disk',
    ),
  );
  FileSecureKeyStore store() =>
      FileSecureKeyStore(resolvePath: () async => path, hardwareId: hw);

  test('concurrent reads await the same initial load', () async {
    await store().write('key', 'secret');
    final gate = Completer<String>();
    final s = FileSecureKeyStore(
      resolvePath: () => gate.future,
      hardwareId: hw,
    );
    final first = s.read('key');
    final second = s.has('key');
    gate.complete(path);
    expect(await first, 'secret');
    expect(await second, isTrue);
  });

  test('concurrent writes persist every key on cold reload', () async {
    final s = store();
    await Future.wait([
      for (var i = 0; i < 12; i++) s.write('key$i', 'secret$i'),
    ]);
    final fresh = store();
    expect(await fresh.keyRefs(), {for (var i = 0; i < 12; i++) 'key$i'});
    expect(await fresh.read('key11'), 'secret11');
  });

  test(
    'unreadable store fails without replacing data and retries load',
    () async {
      final directory = Directory(path)..createSync();
      final s = store();
      await expectLater(
        s.write('new', 'secret'),
        throwsA(isA<FileSystemException>()),
      );
      directory.deleteSync();
      await store().write('old', 'keep');
      await s.write('new', 'secret');
      expect(await store().read('old'), 'keep');
    },
  );

  test('corrupt store is preserved aside before starting fresh', () async {
    File(path).writeAsStringSync('{broken');
    await store().write('new', 'secret');
    final aside = dir.listSync().whereType<File>().where(
      (f) => f.path.contains('.corrupt.'),
    );
    expect(aside, hasLength(1));
    expect(aside.single.readAsStringSync(), '{broken');
    expect(await store().read('new'), 'secret');
  });

  test('temporary files are private before writing secrets', () async {
    // In a folder others may read (the test's own temp folder is made
    // 0700 already), so it is the store that makes it private.
    final folder = Directory('${dir.path}/store')..createSync();
    Process.runSync('chmod', ['755', folder.path]);
    final file = '${folder.path}/secure_store.enc';
    final s = FileSecureKeyStore(resolvePath: () async => file, hardwareId: hw);
    final watch = _FolderModeAtTemporaryFile(folder.path);
    int mode(String path) => FileStat.statSync(path).mode & 0x1ff;

    await IOOverrides.runWithIOOverrides(() => s.write('key', 'secret'), watch);
    expect(mode(folder.path), 0x1c0);
    expect(mode(file), 0x180);
    // Opened up again between writes: private again before the next.
    Process.runSync('chmod', ['755', folder.path]);
    await IOOverrides.runWithIOOverrides(() => s.write('key', 'other'), watch);

    // The temporary file is written before its own chmod 600, so the folder
    // is what keeps it from other accounts: 0700 each time one is made.
    expect(watch.modes, [0x1c0, 0x1c0]);
    expect(mode(folder.path), 0x1c0);
    expect(mode(file), 0x180);
  });

  test(
    'stale temporary backup and journal are replaced by a complete copy',
    () {
      final db = sqlite3.open('${dir.path}/buddy.sqlite');
      addTearDown(db.close);
      db.execute('CREATE TABLE notes(body TEXT)');
      db.execute("INSERT INTO notes VALUES ('keep')");
      db.userVersion = 22;
      final target = '${dir.path}/buddy.sqlite.v22.bak';
      File('$target.tmp').writeAsStringSync('partial');
      File('$target.tmp-journal').writeAsStringSync('journal');
      PreMigrationBackup.run(db, targetVersion: 23);
      final copy = sqlite3.open(target);
      addTearDown(copy.close);
      expect(copy.select('SELECT body FROM notes').single['body'], 'keep');
      expect(File('$target.tmp').existsSync(), isFalse);
      expect(File('$target.tmp-journal').existsSync(), isFalse);
    },
  );

  test('corrupt existing backup is retaken', () {
    final db = sqlite3.open('${dir.path}/buddy.sqlite');
    addTearDown(db.close);
    db.execute('CREATE TABLE notes(body TEXT)');
    db.execute("INSERT INTO notes VALUES ('keep')");
    db.userVersion = 22;
    final target = '${dir.path}/buddy.sqlite.v22.bak';
    File(target).writeAsStringSync('malformed');
    PreMigrationBackup.run(db, targetVersion: 23);
    final copy = sqlite3.open(target);
    addTearDown(copy.close);
    expect(copy.select('SELECT body FROM notes').single['body'], 'keep');
  });
}

/// Notes the mode of [folder] each time a temporary file is made in it.
final class _FolderModeAtTemporaryFile extends IOOverrides {
  _FolderModeAtTemporaryFile(this.folder);
  final String folder;
  final modes = <int>[];

  @override
  File createFile(String path) {
    if (path.startsWith('$folder/') && path.contains('.tmp.')) {
      modes.add(FileStat.statSync(folder).mode & 0x1ff);
    }
    return super.createFile(path);
  }
}
