import 'dart:io';

import 'package:buddy/ui/reveal_in_file_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// [revealInFileManager] per platform, through its process seam: each test
/// sees the commands a real reveal would run, and nothing is launched.
void main() {
  late Directory root;
  late String log;
  late List<List<String>> ran;

  /// Answers each command with the next of [exits]: an exit code, or null for
  /// a command that isn't installed. The commands are recorded in [ran].
  void answer(List<int?> exits) {
    var next = 0;
    revealProcessRunner = (executable, arguments) async {
      ran.add([executable, ...arguments]);
      final exit = exits[next++];
      if (exit == null) throw ProcessException(executable, arguments);
      return ProcessResult(0, exit, '', '');
    };
  }

  /// Runs [body] as [platform], restoring the real platform after.
  Future<void> as(TargetPlatform platform, Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('buddy-reveal-');
    // A space and shell syntax in the path: an argument, never a command.
    final folder = Directory(p.join(root.path, r'logs $(touch x) & me'))
      ..createSync();
    log = p.join(folder.path, 'buddy.log');
    File(log).writeAsStringSync('line\n');
    ran = [];
  });

  tearDown(() {
    revealProcessRunner = null;
    revealFolderLauncher = null;
    root.deleteSync(recursive: true);
  });

  group('Linux', () {
    List<String> showItems(String path) => [
      'dbus-send',
      '--session',
      '--print-reply',
      '--dest=org.freedesktop.FileManager1',
      '--type=method_call',
      '/org/freedesktop/FileManager1',
      'org.freedesktop.FileManager1.ShowItems',
      'array:string:${Uri.file(path)}',
      'string:',
    ];

    test('asks the file manager to show the file, selected', () async {
      await as(TargetPlatform.linux, () async {
        answer([0]);
        expect(await revealInFileManager(log), RevealResult.shown);
        expect(ran, [showItems(log)]);
        // The whole path, encoded as a file URI, in the one item.
        expect(
          ran.single[7],
          'array:string:${Uri.file(root.path)}'
          r'/logs%20$(touch%20x)%20&%20me/buddy.log',
        );
      });
    });

    test('a comma in the path stays inside the one item', () async {
      await as(TargetPlatform.linux, () async {
        final folder = Directory(p.join(root.path, 'a,b'))..createSync();
        final file = File(p.join(folder.path, 'buddy.log'))
          ..writeAsStringSync('');
        answer([0]);
        expect(await revealInFileManager(file.path), RevealResult.shown);
        // dbus-send would split `a,b` into two items.
        expect(ran.single[7], endsWith('/a%2Cb/buddy.log'));
        expect(ran.single[7], isNot(contains(',')));
      });
    });

    test('without the FileManager1 service, opens the folder', () async {
      await as(TargetPlatform.linux, () async {
        answer([1, 0]);
        expect(await revealInFileManager(log), RevealResult.shown);
        expect(ran, [
          showItems(log),
          ['xdg-open', p.dirname(log)],
        ]);
      });
    });

    test('without dbus-send, opens the folder', () async {
      await as(TargetPlatform.linux, () async {
        answer([null, 0]);
        expect(await revealInFileManager(log), RevealResult.shown);
        expect(ran.last, ['xdg-open', p.dirname(log)]);
      });
    });

    test('fails when neither can show it', () async {
      await as(TargetPlatform.linux, () async {
        answer([1, 3]);
        expect(await revealInFileManager(log), RevealResult.failed);
        answer([null, null]);
        expect(await revealInFileManager(log), RevealResult.failed);
      });
    });
  });

  group('macOS', () {
    test('reveals the file in Finder', () async {
      await as(TargetPlatform.macOS, () async {
        answer([0]);
        expect(await revealInFileManager(log), RevealResult.shown);
        expect(ran, [
          ['open', '-R', log],
        ]);
      });
    });

    test('fails when open fails', () async {
      await as(TargetPlatform.macOS, () async {
        answer([1]);
        expect(await revealInFileManager(log), RevealResult.failed);
      });
    });
  });

  group('Windows', () {
    test(
      'selects the file in Explorer, whatever Explorer exits with',
      () async {
        await as(TargetPlatform.windows, () async {
          // Explorer exits 1 after showing the file.
          answer([1]);
          expect(await revealInFileManager(log), RevealResult.shown);
          expect(ran, [
            ['explorer.exe', '/select,', log],
          ]);
        });
      },
    );

    test('fails when Explorer cannot start', () async {
      await as(TargetPlatform.windows, () async {
        answer([null]);
        expect(await revealInFileManager(log), RevealResult.failed);
      });
    });

    test('opens the folder of a path Explorer would split', () async {
      // Explorer splits at a comma, a semicolon and an equals sign; a user
      // folder such as "Smith, J" puts a comma in the log's path.
      for (final name in const ['a;b', 'a,b', 'a=b']) {
        await as(TargetPlatform.windows, () async {
          final folder = Directory(p.join(root.path, name))..createSync();
          final file = File(p.join(folder.path, 'buddy.log'))
            ..writeAsStringSync('');
          final opened = <Uri>[];
          revealFolderLauncher = (uri) async {
            opened.add(uri);
            return true;
          };
          answer([]);
          expect(
            await revealInFileManager(file.path),
            RevealResult.shown,
            reason: name,
          );
          expect(opened, [Uri.directory(folder.path)], reason: name);
          expect(ran, isEmpty, reason: name);

          revealFolderLauncher = (_) async => false;
          expect(
            await revealInFileManager(file.path),
            RevealResult.failed,
            reason: name,
          );
        });
      }
    });
  });

  test('a missing file runs nothing on any desktop', () async {
    for (final platform in const [
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      await as(platform, () async {
        answer([0, 0]);
        final gone = p.join(root.path, 'gone.log');
        expect(await revealInFileManager(gone), RevealResult.missing);
        expect(ran, isEmpty, reason: '$platform');
      });
    }
  });

  test('a phone has no file manager to show it', () async {
    for (final platform in const [TargetPlatform.android, TargetPlatform.iOS]) {
      await as(platform, () async {
        answer([0]);
        expect(canRevealInFileManager, isFalse);
        expect(await revealInFileManager(log), RevealResult.failed);
        expect(ran, isEmpty, reason: '$platform');
      });
    }
    for (final platform in const [
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      await as(platform, () async {
        expect(canRevealInFileManager, isTrue, reason: '$platform');
      });
    }
  });
}
