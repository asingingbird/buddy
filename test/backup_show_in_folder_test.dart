import 'dart:io';

import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/ui/reveal_in_file_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// DATA-58.1 (owner, 2026-11-25, A): Back up's Show in folder uses the
/// app's one reveal, as About's Debug log does: on Windows Explorer opens
/// once with the backup selected, whatever it exits with, and the folder
/// opens on its own only when the reveal fails. Every command goes through
/// the reveal's seams, so nothing is launched.
void main() {
  late Directory root;
  late String backup;
  late List<List<String>> ran;
  late List<Uri> opened;

  /// Answers each command with the next of [exits]: an exit code, or null
  /// for a command that can't start.
  void answer(List<int?> exits) {
    var next = 0;
    revealProcessRunner = (executable, arguments) async {
      ran.add([executable, ...arguments]);
      final exit = exits[next++];
      if (exit == null) throw ProcessException(executable, arguments);
      return ProcessResult(0, exit, '', '');
    };
  }

  Future<void> as(TargetPlatform platform, Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('buddy-show-backup-');
    backup = p.join(root.path, 'buddy_20261125-153012.bbk');
    File(backup).writeAsBytesSync(const [1, 2, 3]);
    ran = [];
    opened = [];
    revealFolderLauncher = (uri) async {
      opened.add(uri);
      return true;
    };
  });

  tearDown(() {
    revealProcessRunner = null;
    revealFolderLauncher = null;
    root.deleteSync(recursive: true);
  });

  test('Windows: Explorer selects the backup once, and no folder window '
      'follows when it exits 1', () async {
    await as(TargetPlatform.windows, () async {
      // Explorer exits 1 after showing the file.
      answer([1]);
      await showBackupFile(backup);
      expect(ran, [
        ['explorer.exe', '/select,', backup],
      ]);
      expect(opened, isEmpty);
    });
  });

  test('Windows: the folder opens once when Explorer cannot start', () async {
    await as(TargetPlatform.windows, () async {
      answer([null]);
      await showBackupFile(backup);
      expect(ran, hasLength(1));
      expect(opened, [Uri.directory(root.path)]);
    });
  });

  test('Linux and macOS show the backup selected as before, and open its '
      'folder only when that fails', () async {
    await as(TargetPlatform.linux, () async {
      answer([0]);
      await showBackupFile(backup);
      expect(ran.single.first, 'dbus-send');
      expect(ran.single, contains('org.freedesktop.FileManager1.ShowItems'));
      expect(opened, isEmpty);
    });
    ran.clear();
    await as(TargetPlatform.macOS, () async {
      answer([0]);
      await showBackupFile(backup);
      expect(ran, [
        ['open', '-R', backup],
      ]);
      expect(opened, isEmpty);
    });
    ran.clear();
    // The macOS sandbox refuses `open -R` on a file the save grant covers.
    await as(TargetPlatform.macOS, () async {
      answer([null]);
      await showBackupFile(backup);
      expect(opened, [Uri.directory(root.path)]);
    });
  });

  test('a backup moved away since opens its folder', () async {
    await as(TargetPlatform.windows, () async {
      File(backup).renameSync(p.join(root.path, 'elsewhere.bbk'));
      answer(const []);
      await showBackupFile(backup);
      expect(ran, isEmpty);
      expect(opened, [Uri.directory(root.path)]);
    });
  });

  test('DESIGN.md says Show in folder uses the one reveal', () {
    expect(
      File('DESIGN.md').readAsStringSync().replaceAll(RegExp(r'\s+'), ' '),
      contains(
        "Show in folder uses the app's one reveal (`revealInFileManager`, "
        "as About's Debug log does)",
      ),
    );
  });
}
