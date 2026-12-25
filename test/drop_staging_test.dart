import 'dart:io';

import 'package:buddy/core/drop_staging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// UNC-86: a sandboxed Mac's desktop_drop stages every drop in the
/// container's `tmp/Drops/<stamp>`; at launch Buddy removes those older than a
/// day (owner, 2026-11-26, "Mac drop folder" B), and Delete all data removes
/// them all (test/data_wipe_test.dart).
void main() {
  // A sandboxed Mac's layout: path_provider names the container's
  // Library/Caches/<id> as the temporary directory, while the plugin writes
  // into the container's tmp/Drops.
  late Directory root;
  late Directory data;
  late Directory caches;
  late Directory drops;

  setUp(() {
    root = Directory.systemTemp.createTempSync('drop-staging');
    data = Directory(
      p.join(
        root.path,
        'Library',
        'Containers',
        'io.github.asingingbird.Buddy',
        'Data',
      ),
    );
    caches = Directory(
      p.join(data.path, 'Library', 'Caches', 'io.github.asingingbird.Buddy'),
    )..createSync(recursive: true);
    drops = Directory(p.join(data.path, 'tmp', 'Drops'));
  });

  tearDown(() => root.delete(recursive: true));

  Future<int> sweep({bool private = true, Directory? temp}) => sweepStagedDrops(
    tempDir: () async => temp ?? caches,
    tempIsPrivate: (_) => private,
  );

  /// Sets [path]'s own modified time [age] ago: a folder's too, which
  /// dart:io can't. touch -t is POSIX.
  Future<void> age(String path, Duration age) async {
    final t = DateTime.now().subtract(age);
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${t.year}${two(t.month)}${two(t.day)}${two(t.hour)}'
        '${two(t.minute)}.${two(t.second)}';
    final result = await Process.run('touch', ['-m', '-t', stamp, path]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
  }

  Future<File> write(String path) async {
    final file = File(path);
    await file.create(recursive: true);
    await file.writeAsString('private');
    return file;
  }

  group('UNC-86: staged drops at launch', () {
    test(
      'drops older than a day go, newer ones stay, and nothing else in tmp',
      () async {
        final old = Directory(p.join(drops.path, '20261120_101500_123Z'));
        await write(p.join(old.path, 'IMG_0001.HEIC'));
        await age(old.path, const Duration(days: 2));
        // Every drop makes a folder; a Finder drop's stays empty.
        final oldEmpty = Directory(p.join(drops.path, '20261124_090000_000Z'));
        await oldEmpty.create(recursive: true);
        await age(oldEmpty.path, const Duration(hours: 25));
        final recent = Directory(p.join(drops.path, '20261125_120000_000Z'));
        await write(p.join(recent.path, 'Notes.txt'));
        await age(recent.path, const Duration(hours: 23));
        // A promised photo may keep its original's time: its folder's counts.
        final fresh = await write(
          p.join(drops.path, '20261126_101500_000Z', 'IMG_0002.HEIC'),
        );
        await fresh.setLastModified(
          DateTime.now().subtract(const Duration(days: 30)),
        );
        final otherTemp = await write(p.join(data.path, 'tmp', 'Printed.pdf'));
        await otherTemp.setLastModified(
          DateTime.now().subtract(const Duration(days: 3)),
        );
        final outside = Directory(p.join(root.path, 'tmp', 'Drops', 'old'));
        await write(p.join(outside.path, 'a.png'));
        await age(outside.path, const Duration(days: 3));

        expect(await sweep(), 0);
        expect(old.existsSync(), isFalse);
        expect(oldEmpty.existsSync(), isFalse);
        expect(recent.listSync(), hasLength(1));
        expect(fresh.existsSync(), isTrue);
        expect(otherTemp.existsSync(), isTrue);
        expect(outside.listSync(), hasLength(1));
        expect(drops.existsSync(), isTrue);
      },
      skip: Platform.isWindows,
    );

    test('links in Drops go, and what they point at stays', () async {
      final elsewhere = Directory(p.join(root.path, 'elsewhere', 'old'));
      final kept = await write(p.join(elsewhere.path, 'kept.txt'));
      await age(elsewhere.path, const Duration(days: 3));
      await drops.create(recursive: true);
      final toFolder = Link(p.join(drops.path, 'folder'));
      await toFolder.create(elsewhere.path);
      final toFile = Link(p.join(drops.path, 'file'));
      await toFile.create(kept.path);
      final dangling = Link(p.join(drops.path, 'dangling'));
      await dangling.create(p.join(root.path, 'gone'));

      expect(await sweep(), 0);
      expect(drops.listSync(), isEmpty);
      expect(kept.existsSync(), isTrue);
      expect(elsewhere.existsSync(), isTrue);
    }, skip: Platform.isWindows);

    test('a Drops link goes, and its target is never listed', () async {
      final elsewhere = Directory(p.join(root.path, 'elsewhere'));
      final old = Directory(p.join(elsewhere.path, 'old'));
      await write(p.join(old.path, 'kept.txt'));
      await age(old.path, const Duration(days: 3));
      await Directory(p.join(data.path, 'tmp')).create(recursive: true);
      await Link(drops.path).create(elsewhere.path);

      expect(await sweep(), 0);
      expect(
        FileSystemEntity.typeSync(drops.path, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(old.listSync(), hasLength(1));
    }, skip: Platform.isWindows);

    test('a missing Drops folder stays missing', () async {
      final tmp = await Directory(p.join(data.path, 'tmp')).create();
      final other = await write(p.join(tmp.path, 'Printed.pdf'));
      expect(await sweep(), 0);
      expect(drops.existsSync(), isFalse);
      expect(tmp.listSync().map((e) => e.path), [other.path]);
      // Not even tmp/ is made.
      await tmp.delete(recursive: true);
      expect(await sweep(), 0);
      expect(tmp.existsSync(), isFalse);
    });

    test(
      'a shared temporary folder, or any other layout, is left alone',
      () async {
        final old = Directory(p.join(drops.path, 'old'));
        await write(p.join(old.path, 'IMG_0001.HEIC'));
        await age(old.path, const Duration(days: 3));
        expect(await sweep(private: false), 0);
        expect(old.existsSync(), isTrue);
        // An unsandboxed Mac's own Caches folder, beside the user's shared
        // temporary folder.
        final unsandboxed = Directory(
          p.join(
            root.path,
            'Library',
            'Caches',
            'io.github.asingingbird.Buddy',
          ),
        )..createSync(recursive: true);
        final shared = Directory(p.join(root.path, 'tmp', 'Drops', 'old'));
        await write(p.join(shared.path, 'a.png'));
        await age(shared.path, const Duration(days: 3));
        expect(await sweep(temp: unsandboxed), 0);
        expect(shared.existsSync(), isTrue);
      },
      skip: Platform.isWindows,
    );

    test('only a container layout names a Drops folder', () {
      Directory? dropsFor(String path) =>
          sandboxDropStaging(Directory(p.joinAll(p.posix.split(path))));
      expect(
        p.equals(
          dropsFor(
            '/Users/u/Library/Containers/io.github.asingingbird.Buddy/Data/'
            'Library/Caches/io.github.asingingbird.Buddy',
          )!.path,
          p.joinAll(
            p.posix.split(
              '/Users/u/Library/Containers/io.github.asingingbird.Buddy/Data/tmp/Drops',
            ),
          ),
        ),
        isTrue,
      );
      for (final path in [
        // An unsandboxed Mac: its temporary folder is the user's, shared.
        '/Users/u/Library/Caches/io.github.asingingbird.Buddy',
        // Not a container's Data, or a folder of the user's own.
        '/Users/u/Library/Containers/io.github.asingingbird.Buddy/Library/Caches',
        '/Users/u/Containers/io.github.asingingbird.Buddy/Data/Library/Caches',
        // iOS, the iOS Simulator and Android.
        '/var/mobile/Containers/Data/Application/0A1B/Library/Caches',
        '/Users/u/Library/Developer/CoreSimulator/Devices/9F/data/'
            'Containers/Data/Application/0A1B/Library/Caches',
        '/data/user/0/io.github.asingingbird.buddy/cache',
      ]) {
        expect(dropsFor(path), isNull, reason: path);
      }
    });

    testWidgets('the sweep waits for the first frame, and a failure is only '
        'logged', (tester) async {
      var runs = 0;
      sweepStagedDropsAfterFirstFrame(
        sweep: () async {
          runs++;
          throw const FileSystemException('busy');
        },
      );
      expect(runs, 0);
      await tester.pumpWidget(const SizedBox());
      expect(runs, 1);
      await tester.pump();
      expect(runs, 1);
    });

    test('a Mac launch sweeps once the instance lock is held', () {
      final startup = File('lib/main.dart').readAsStringSync();
      expect(startup, contains('await preparation;\n    prepared = true;'));
      expect(
        startup,
        contains(
          'if (Platform.isMacOS && prepared) sweepStagedDropsAfterFirstFrame();',
        ),
      );
      expect(
        startup.indexOf('sweepStagedDropsAfterFirstFrame()'),
        greaterThan(startup.indexOf('runApp(')),
      );
    });
  });
}
