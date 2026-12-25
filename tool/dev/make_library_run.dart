// The part of tool/dev/make_library.dart that needs the Flutter engine. Not a
// test: `dart run tool/dev/make_library.dart ...` starts it under
// `flutter test` and passes what to do in the environment (a test run has no
// command line of its own). See tool/dev/README.md.
//
// It checks every path again, with the same rules as the launcher, before it
// writes anything.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'make_library_core.dart';
import 'make_library_safety.dart';

// Set by tool/dev/make_library.dart, which keeps its own copy of the names.
const _modeVar = 'BUDDY_LIBRARY_MODE'; // library | backup
const _pathVar = 'BUDDY_LIBRARY_PATH'; // the folder (library) or file (backup)
const _sizeVar = 'BUDDY_LIBRARY_SIZE_MIB';
const _seedVar = 'BUDDY_LIBRARY_SEED';
const _chatsVar = 'BUDDY_LIBRARY_CHATS';
const _passphraseVar = 'BUDDY_LIBRARY_PASSPHRASE';
const _reportVar = 'BUDDY_LIBRARY_REPORT';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('make library', () async {
    final env = Platform.environment;
    final mode = env[_modeVar];
    final path = env[_pathVar];
    final reportPath = env[_reportVar];
    final size = int.tryParse(env[_sizeVar] ?? '');
    final seed = int.tryParse(env[_seedVar] ?? '1');
    if (mode == null ||
        path == null ||
        reportPath == null ||
        size == null ||
        seed == null) {
      fail('Start this with: dart run tool/dev/make_library.dart --help');
    }
    final chats = int.tryParse(env[_chatsVar] ?? '');
    final report = File(reportPath);
    final home = homeFolder(env);
    if (home == null) {
      await report.writeAsString('ERROR: no HOME in the environment.\n');
      return;
    }
    try {
      if (mode == 'library') {
        final refusal = refuseDataFolder(path, home: home);
        if (refusal != null) {
          await report.writeAsString('ERROR: $refusal\n');
          return;
        }
        // The app's data folder inside the one given: the folder an XDG data
        // home holds it in. Judged again, as the folder it really is.
        final support = Directory(
          p.join(canonicalPath(path), libraryFolderName),
        );
        final inner = refuseDataFolder(support.path, home: home);
        if (inner != null) {
          await report.writeAsString('ERROR: $inner\n');
          return;
        }
        final made = await writeLibrary(
          support,
          sizeMiB: size,
          seed: seed,
          chats: chats,
        );
        await report.writeAsString(
          '${made.describe()}\n\n'
          '${libraryLaunchNote(canonicalPath(path))}',
        );
      } else if (mode == 'backup') {
        final passphrase = env[_passphraseVar];
        if (passphrase == null || passphrase.isEmpty) {
          await report.writeAsString('ERROR: no passphrase given.\n');
          return;
        }
        final refusal = refuseBackupFile(path, home: home);
        if (refusal != null) {
          await report.writeAsString('ERROR: $refusal\n');
          return;
        }
        final work = Directory.systemTemp.createTempSync('buddy-library-');
        try {
          final made = await writeBackup(
            File(canonicalPath(path)),
            work,
            sizeMiB: size,
            seed: seed,
            chats: chats,
            passphrase: passphrase,
          );
          await report.writeAsString('${made.describe()}\n');
        } finally {
          // Only the folder this run made a moment ago.
          work.deleteSync(recursive: true);
        }
      } else {
        await report.writeAsString('ERROR: unknown mode $mode.\n');
      }
    } on Object catch (error) {
      await report.writeAsString('ERROR: $error\n');
    }
  }, timeout: Timeout.none);
}
