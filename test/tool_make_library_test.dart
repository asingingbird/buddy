// Tests of tool/dev/make_library.dart: the safety refusals, the same seed
// giving the same library, the sizes, and a backup that Buddy's own import
// opens with its passphrase.
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:buddy/services/config/backup_v3_types.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../tool/dev/make_library_core.dart';
import '../tool/dev/make_library_safety.dart';
import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// Every file under [dir]: its relative path and the hash of its bytes.
Map<String, String> manifest(Directory dir) => {
  for (final file in dir.listSync(recursive: true).whereType<File>())
    p.relative(file.path, from: dir.path): sha256
        .convert(file.readAsBytesSync())
        .toString(),
};

int treeBytes(Directory dir) => dir
    .listSync(recursive: true)
    .whereType<File>()
    .fold(0, (sum, file) => sum + file.lengthSync());

const _passphrase = 'Tr0ubad0ur&3';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('make-library-test-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  group('safety', () {
    late String home;
    late List<String> real;
    setUp(() {
      home = p.join(root.path, 'home');
      Directory(home).createSync();
      real = realDataFolders(home, const {});
    });

    test('the Linux data folder is on the protected list', () {
      expect(
        realDataFolders('/home/someone', const {}),
        containsAll([
          '/home/someone/.local/share/io.github.asingingbird.buddy',
        ]),
      );
    });

    for (final id in ['io.github.asingingbird.buddy']) {
      test('refuses the real folder $id, a missing one included', () {
        final folder = p.join(home, '.local', 'share', id);
        expect(
          refuseDataFolder(folder, home: home, env: const {}),
          contains('real data folder'),
        );
        Directory(folder).createSync(recursive: true);
        expect(
          refuseDataFolder(folder, home: home, env: const {}),
          contains('real data folder'),
        );
      });

      test('refuses a path inside $id and a ../ way into it', () {
        final folder = p.join(home, '.local', 'share', id);
        Directory(folder).createSync(recursive: true);
        expect(
          refuseDataFolder(
            p.join(folder, 'attachments'),
            home: home,
            env: const {},
          ),
          contains('real data folder'),
        );
        final sneaky = p.join(
          root.path,
          'elsewhere',
          '..',
          'home',
          '.local',
          'share',
          id,
          'x',
        );
        expect(
          refuseDataFolder(sneaky, home: home, env: const {}),
          contains('real data folder'),
        );
        expect(
          refuseBackupFile(p.join(folder, 'x.bbk'), home: home, env: const {}),
          contains('inside'),
        );
      });

      test('refuses a symbolic link into $id', () {
        final folder = p.join(home, '.local', 'share', id);
        Directory(folder).createSync(recursive: true);
        final link = p.join(root.path, 'innocent');
        Link(link).createSync(folder);
        expect(
          refuseDataFolder(link, home: home, env: const {}),
          contains('real data folder'),
        );
        expect(
          refuseDataFolder(p.join(link, 'newer'), home: home, env: const {}),
          contains('real data folder'),
        );
        expect(
          refuseBackupFile(p.join(link, 'x.bbk'), home: home, env: const {}),
          contains('inside'),
        );
      });
    }

    test('refuses a folder that holds a real folder', () {
      expect(
        refuseDataFolder(
          p.join(home, '.local', 'share'),
          home: home,
          env: const {},
        ),
        contains('holds'),
      );
      expect(
        refuseDataFolder(home, home: home, env: const {}),
        contains('holds'),
      );
    });

    test('refuses an XDG_DATA_HOME folder of the environment', () {
      final xdg = p.join(root.path, 'xdg');
      expect(
        refuseDataFolder(
          p.join(xdg, 'io.github.asingingbird.buddy'),
          home: home,
          env: {'XDG_DATA_HOME': xdg},
        ),
        contains('real data folder'),
      );
    });

    test('refuses a folder that is not empty and a file', () {
      final full = Directory(p.join(root.path, 'full'))..createSync();
      File(p.join(full.path, 'x')).writeAsStringSync('x');
      expect(
        refuseDataFolder(full.path, home: home, env: const {}),
        contains('not empty'),
      );
      expect(
        refuseDataFolder(p.join(full.path, 'x'), home: home, env: const {}),
        contains('not a folder'),
      );
      expect(refuseDataFolder('', home: home, env: const {}), isNotNull);
    });

    test('refuses a backup file that exists or has no folder', () {
      final file = File(p.join(root.path, 'old.bbk'))..writeAsStringSync('x');
      expect(
        refuseBackupFile(file.path, home: home, env: const {}),
        contains('exists'),
      );
      expect(
        refuseBackupFile(
          p.join(root.path, 'nowhere', 'x.bbk'),
          home: home,
          env: const {},
        ),
        contains('folder does not exist'),
      );
    });

    test('accepts a missing or an empty folder and a new file', () {
      expect(
        refuseDataFolder(p.join(root.path, 'new'), home: home, env: const {}),
        isNull,
      );
      final empty = Directory(p.join(root.path, 'empty'))..createSync();
      expect(refuseDataFolder(empty.path, home: home, env: const {}), isNull);
      expect(
        refuseBackupFile(
          p.join(root.path, 'new.bbk'),
          home: home,
          env: const {},
        ),
        isNull,
      );
      expect(real, isNotEmpty);
    });

    test('the command refuses a real folder and writes nothing', () async {
      final folder = p.join(
        home,
        '.local',
        'share',
        'io.github.asingingbird.buddy',
      );
      final result = await Process.run(
        'dart',
        [
          'run',
          'tool/dev/make_library.dart',
          'library',
          folder,
          '--size-mib',
          '1',
        ],
        environment: {'HOME': home},
      );
      expect(result.exitCode, 2, reason: '${result.stderr}');
      expect(result.stderr, contains('real data folder'));
      expect(Directory(folder).existsSync(), isFalse);
      final backup = await Process.run(
        'dart',
        [
          'run',
          'tool/dev/make_library.dart',
          'backup',
          p.join(
            home,
            '.local',
            'share',
            'io.github.asingingbird.buddy',
            'a.bbk',
          ),
          '--size-mib',
          '1',
        ],
        environment: {'HOME': home, 'BUDDY_LIBRARY_PASSPHRASE': _passphrase},
      );
      expect(backup.exitCode, 2, reason: '${backup.stderr}');
      expect(
        Directory(p.join(home, '.local', 'share')).existsSync()
            ? Directory(p.join(home, '.local', 'share')).listSync()
            : const <FileSystemEntity>[],
        isEmpty,
        reason: 'nothing was written into the data folders',
      );
    });
  });

  group('library', () {
    test(
      'the same seed writes the same library, another seed another',
      () async {
        final a = await writeLibrary(
          Directory(p.join(root.path, 'a', libraryFolderName)),
          sizeMiB: 3,
          seed: 7,
        );
        final b = await writeLibrary(
          Directory(p.join(root.path, 'b', libraryFolderName)),
          sizeMiB: 3,
          seed: 7,
        );
        final c = await writeLibrary(
          Directory(p.join(root.path, 'c', libraryFolderName)),
          sizeMiB: 3,
          seed: 8,
        );
        final first = manifest(Directory(a.dataFolder));
        expect(first.length, greaterThan(10));
        expect(manifest(Directory(b.dataFolder)), first);
        expect(manifest(Directory(c.dataFolder)), isNot(first));
        expect(b.describe(), a.describe().replaceAll('/a/', '/b/'));
      },
    );

    test('is the size asked for and the report tells the truth', () async {
      for (final size in [2, 6]) {
        final dir = Directory(p.join(root.path, 's$size', libraryFolderName));
        final report = await writeLibrary(dir, sizeMiB: size, seed: 3);
        final asked = size * 1024 * 1024;
        expect(treeBytes(dir), report.totalBytes);
        expect(
          (report.totalBytes - asked).abs(),
          lessThan(asked * 0.02),
          reason: report.describe(),
        );
        final pictures = Directory(p.join(dir.path, 'attachments'));
        final clips = Directory(p.join(dir.path, 'call_audio'));
        expect(pictures.listSync().length, report.pictures);
        expect(treeBytes(pictures), report.pictureBytes);
        expect(clips.listSync().length, report.clips);
        expect(treeBytes(clips), report.clipBytes);
        expect(
          File(p.join(dir.path, 'buddy.ba')).lengthSync(),
          report.databaseBytes,
        );
        expect(report.pictureBytes, greaterThan(asked * 0.6));
        expect(report.chats, greaterThanOrEqualTo(2));
        expect(report.messages, greaterThan(report.chats * 4));
        expect(report.callSessions, greaterThan(0));
      }
    });

    test(
      'is a database the app opens, every picture and clip in place',
      () async {
        final dir = Directory(p.join(root.path, 'open', libraryFolderName));
        final report = await writeLibrary(dir, sizeMiB: 3, seed: 5);
        final database = AppDatabase(
          NativeDatabase(File(p.join(dir.path, 'buddy.ba'))),
        );
        addTearDown(database.close);
        final sessions = await SessionRepo(database).allSessions(kind: null);
        expect(sessions.length, report.chats);
        var messages = 0;
        var referenced = <String>{};
        for (final session in sessions) {
          final stored = await SessionRepo(database).messagesFor(session.id);
          messages += stored.length;
          referenced.addAll(
            await SessionRepo(database).attachmentIdsFor(session.id),
          );
        }
        expect(messages, report.messages);
        final rows = await database.select(database.attachments).get();
        expect(rows.length, report.pictures);
        expect(referenced, rows.map((r) => r.id).toSet());
        for (final row in rows) {
          expect(row.refCount, 1);
          expect(
            row.bytes,
            File(p.join(dir.path, 'attachments', row.path)).lengthSync(),
          );
          expect(row.width, isNotNull);
        }
        final calls = CallRepo(database);
        expect((await calls.allSessionRows()).length, report.callSessions);
        final turns = await calls.allTurnRows();
        expect(turns.length, report.callTurns);
        for (final path in await calls.audioPaths()) {
          expect(
            File(p.join(dir.path, 'call_audio', path)).existsSync(),
            isTrue,
          );
        }
      },
    );

    test('a few big chats hold the pictures when asked', () async {
      final dir = Directory(p.join(root.path, 'two', libraryFolderName));
      final report = await writeLibrary(dir, sizeMiB: 4, seed: 2, chats: 2);
      expect(report.chats, 2);
      expect(report.largestChatPictureBytes, greaterThan(1024 * 1024));
      expect(report.largestChatPictureBytes, lessThan(report.pictureBytes));
    });

    test('refuses a folder that is not empty', () async {
      final dir = Directory(p.join(root.path, 'busy'))..createSync();
      File(p.join(dir.path, 'x')).writeAsStringSync('x');
      await expectLater(writeLibrary(dir, sizeMiB: 1), throwsStateError);
      expect(dir.listSync().length, 1);
    });

    test('the report, the usage and the README say to quit Buddy first and '
        'name both XDG folders', () async {
      // DATA-68 line 4: Linux Buddy runs once in a session, so a launch with
      // other XDG folders while it runs only brings it forward, on the
      // library it already has.
      expect(
        libraryLaunchNote('/tmp/buddy-big/data'),
        allOf(
          startsWith('Quit Buddy first'),
          contains(
            '  XDG_DATA_HOME=/tmp/buddy-big/data '
            'XDG_CACHE_HOME=/tmp/buddy-big/cache <Buddy>\n',
          ),
        ),
      );
      // The runner's report ends with it.
      expect(
        File('tool/dev/make_library_run.dart').readAsStringSync(),
        contains('libraryLaunchNote(canonicalPath(path))'),
      );
      final help = await Process.run('dart', [
        'run',
        'tool/dev/make_library.dart',
        '--help',
      ]);
      expect(help.exitCode, 0, reason: '${help.stderr}');
      expect(
        help.stdout,
        allOf(
          contains('quit Buddy'),
          contains('XDG_DATA_HOME=<folder>'),
          contains('XDG_CACHE_HOME='),
        ),
      );
      expect(
        File('tool/dev/README.md').readAsStringSync(),
        contains('# quit Buddy first'),
      );
    });
  });

  group('backup', () {
    test('opens with Buddy\'s own import and the passphrase', () async {
      // The suite's stand-in key derivation is in force here; the tool
      // must use the real one itself, or the app would not open its file.
      final previousKey = backupKeyDerivation;
      addTearDown(() => backupKeyDerivation = previousKey);
      final out = File(p.join(root.path, 'big.bbk'));
      final work = Directory(p.join(root.path, 'work'))..createSync();
      final report = await writeBackup(
        out,
        work,
        sizeMiB: 3,
        seed: 4,
        passphrase: _passphrase,
        iterations: 100000,
      );
      expect(backupKeyDerivation, same(previousKey));
      backupKeyDerivation = backupPbkdf2Key;
      expect(report.fileBytes, out.lengthSync());
      // Each chat and each Call session is a history of its own, cut into
      // chunks of at most 256 MiB.
      expect(report.chunks, report.library.chats + report.library.callSessions);
      // The library of the backup was 3 MiB and a pictures-only backup holds
      // the pictures: the file is about that big.
      expect(report.fileBytes, greaterThan(2 * 1024 * 1024));
      expect(report.fileBytes, lessThan(4 * 1024 * 1024));

      final target = Directory(p.join(root.path, 'target'))..createSync();
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(target.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final keys = _Keys();
      final settings = SettingsRepo(database);
      final service = ConfigService(
        ProviderRepo(database),
        SessionRepo(database),
        DrawingsRepo(database),
        AttachmentStore(database),
        SearchConfigRepo(settings, keys),
        settings,
        null,
        CallRepo(database),
        keys,
      );
      await expectLater(
        service.importBackup(
          out,
          'Wr0ng-passphrase!',
          database,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<WrongPassphrase>()),
      );
      final result = await service.importBackup(
        out,
        _passphrase,
        database,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.sessionsNew, report.library.chats);
      expect(result.callSessions, report.library.callSessions);
      expect(result.callTurns, report.library.callTurns);
      final restored = Directory(p.join(target.path, 'attachments'));
      expect(restored.listSync().length, report.library.pictures);
      final clips = Directory(p.join(target.path, 'call_audio'));
      expect(clips.listSync().whereType<File>().length, report.library.clips);
    });

    test('refuses a weak passphrase before writing anything', () async {
      final out = File(p.join(root.path, 'weak.bbk'));
      final work = Directory(p.join(root.path, 'work2'))..createSync();
      await expectLater(
        writeBackup(out, work, sizeMiB: 1, passphrase: 'short'),
        throwsArgumentError,
      );
      expect(work.listSync(), isEmpty);
      expect(out.existsSync(), isFalse);
    });

    test('never overwrites a file', () async {
      final out = File(p.join(root.path, 'there.bbk'))..writeAsStringSync('x');
      await expectLater(
        writeBackup(
          out,
          Directory(p.join(root.path, 'work3'))..createSync(),
          sizeMiB: 1,
          passphrase: _passphrase,
        ),
        throwsStateError,
      );
      expect(out.readAsStringSync(), 'x');
    });
  });
}
