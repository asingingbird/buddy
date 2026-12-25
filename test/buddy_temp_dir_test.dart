import 'dart:io';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.cache);
  final String cache;
  @override
  Future<String?> getApplicationCachePath() async => cache;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('empty-root cleanup recognizes Windows and POSIX lock paths', () {
    expect(isBuddyTempLockPath(r'C:\cache\buddy-temp-1\.buddy-lock'), isTrue);
    expect(isBuddyTempLockPath('/cache/buddy-temp-AbC123/.buddy-lock'), isTrue);
    expect(isBuddyTempLockPath(r'C:\cache\buddy-temp-1\other'), isFalse);
  });
  test(
    'failed temporary directory creation can be retried after recovery',
    () async {
      final previous = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp('buddy-temp-retry-');
      try {
        final blocked = File('${root.path}/blocked');
        await blocked.writeAsString('not a directory');
        PathProviderPlatform.instance = _Paths('${blocked.path}/cache');
        await expectLater(buddyTempDir(), throwsA(isA<FileSystemException>()));
        PathProviderPlatform.instance = _Paths(root.path);
        final recovered = await buddyTempDir();
        expect(await recovered.exists(), isTrue);
      } finally {
        await deleteBuddyTempDir();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      }
    },
  );
  test(
    'temporary files use an exclusive cached private directory, not buddy',
    () async {
      final previous = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp('buddy-temp-test-');
      PathProviderPlatform.instance = _Paths(root.path);
      try {
        final foreign = Link('${root.path}/buddy');
        await foreign.create('/usr/share');
        final first = await buddyTempDir();
        expect(first.path, startsWith('${root.path}/buddy-temp-'));
        expect((await buddyTempDir()).path, first.path);
        expect((await first.stat()).mode & 0x1ff, 0x1c0);
        expect(
          await FileSystemEntity.type(first.path, followLinks: false),
          FileSystemEntityType.directory,
        );
        final clip = File('${first.path}/clip.wav');
        await clip.writeAsBytes([1, 2, 3]);
        await deleteBuddyTempDir();
        expect(await clip.exists(), isFalse);
        expect(await foreign.target(), '/usr/share');
        final next = await buddyTempDir();
        expect(next.path, isNot(first.path));
      } finally {
        await deleteBuddyTempDir();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );
  test(
    'inactive root matching covers POSIX and Windows temp suffixes',
    () async {
      final cache = await Directory.systemTemp.createTemp('buddy-suffix-test-');
      try {
        final current = await Directory(
          '${cache.path}/buddy-temp-CURRENT1',
        ).create();
        final accepted = [
          'AbC123',
          'f',
          '12345',
          'abcdef',
          '123abcd',
          'ffffffff',
        ];
        final rejected = ['abcdefghi', '123456789', 'abcdefgZ', 'abcd_', ''];
        for (final suffix in [...accepted, ...rejected]) {
          await Directory('${cache.path}/buddy-temp-$suffix').create();
        }
        final visited = <String>[];
        await scavengeInactiveBuddyTempRoots(current, (root) async {
          visited.add(root.uri.pathSegments.where((s) => s.isNotEmpty).last);
        });
        expect(visited, unorderedEquals(accepted.map((s) => 'buddy-temp-$s')));
        expect(await current.exists(), isTrue);
        for (final suffix in accepted) {
          expect(
            await Directory('${cache.path}/buddy-temp-$suffix').exists(),
            isFalse,
          );
        }
        for (final suffix in rejected) {
          expect(
            await Directory('${cache.path}/buddy-temp-$suffix').exists(),
            isTrue,
          );
        }
      } finally {
        await cache.delete(recursive: true);
      }
    },
  );

  test(
    'startup cleans previous speech share and SQLite residue without allocating a root',
    () async {
      final previousPaths = PathProviderPlatform.instance;
      final cache = await Directory.systemTemp.createTemp(
        'buddy-restart-test-',
      );
      PathProviderPlatform.instance = _Paths(cache.path);
      try {
        final previous = await Directory(
          '${cache.path}/buddy-temp-123abcde',
        ).create();
        final stale = File('${previous.path}/sherpa_tts_123.wav');
        await stale.writeAsString('abandoned local audio');
        await stale.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final cloud = await Directory(
          '${previous.path}/buddy_cloud_tts_old',
        ).create();
        final cloudClip = File('${cloud.path}/clip.wav');
        await cloudClip.writeAsString('abandoned cloud audio');
        await cloudClip.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final share = await Directory(
          '${previous.path}/buddy-share/document-old',
        ).create(recursive: true);
        final sharedDocument = File('${share.path}/chat.html');
        await sharedDocument.writeAsString('private shared export');
        await sharedDocument.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final sqliteTemp = File('${previous.path}/etilqs_123');
        await sqliteTemp.writeAsString('SQLite temporary data');
        await sqliteTemp.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final empty = await Directory(
          '${cache.path}/buddy-temp-EMPTY1',
        ).create();
        await File('${empty.path}/.buddy-lock').writeAsString('');
        final preserved = await Directory(
          '${cache.path}/buddy-temp-AbC123',
        ).create();
        final fresh = File('${preserved.path}/sherpa_tts_456.wav');
        await fresh.writeAsString('fresh audio');
        final unrelated = File('${cache.path}/notes.txt');
        await unrelated.writeAsString('not a speech clip');
        await unrelated.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final freshShare = await Directory(
          '${preserved.path}/buddy-share/document-new',
        ).create(recursive: true);
        final recentDocument = File('${freshShare.path}/chat.html');
        await recentDocument.writeAsString('recent share may still be open');
        final linked = Link('${preserved.path}/sherpa_tts_789.wav');
        if (!Platform.isWindows) await linked.create(unrelated.path);
        await scavengeBuddyTempCache();
        expect(await stale.exists(), isFalse);
        expect(await cloud.exists(), isFalse);
        expect(
          await previous.exists(),
          isFalse,
          reason: 'empty inactive roots are pruned',
        );
        expect(await empty.exists(), isFalse);
        expect(await sqliteTemp.exists(), isFalse);
        expect(await share.exists(), isFalse);
        expect(
          await cache
              .list(followLinks: false)
              .where((entry) => entry is Directory)
              .length,
          1,
          reason: 'startup cleanup must not allocate a new private root',
        );
        expect(await fresh.readAsString(), 'fresh audio');
        expect(await unrelated.readAsString(), 'not a speech clip');
        expect(
          await recentDocument.readAsString(),
          'recent share may still be open',
        );
        if (!Platform.isWindows) expect(await linked.target(), unrelated.path);
      } finally {
        await deleteBuddyTempDir();
        PathProviderPlatform.instance = previousPaths;
        await cache.delete(recursive: true);
      }
    },
  );

  test(
    'local root acquisition cleans prior WAVs and startup preserves its current root',
    () async {
      final previousPaths = PathProviderPlatform.instance;
      final cache = await Directory.systemTemp.createTemp(
        'buddy-local-temp-test-',
      );
      PathProviderPlatform.instance = _Paths(cache.path);
      try {
        final previous = await Directory(
          '${cache.path}/buddy-temp-OLD111',
        ).create();
        final abandoned = File('${previous.path}/sherpa_tts_123.wav');
        await abandoned.writeAsString('old local clip');
        await abandoned.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        final current = await buddyTempDir();
        expect(await previous.exists(), isFalse);
        final playing = File('${current.path}/sherpa_tts_456.wav');
        await playing.writeAsString('this process owns the clip');
        await playing.setLastModified(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
        await scavengeBuddyTempCache();
        expect(await playing.readAsString(), 'this process owns the clip');
      } finally {
        await deleteBuddyTempDir();
        PathProviderPlatform.instance = previousPaths;
        await cache.delete(recursive: true);
      }
    },
  );

  test(
    'startup cache cleanup ignores missing and unwritable cache paths',
    () async {
      final previousPaths = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp(
        'buddy-no-cache-test-',
      );
      try {
        final absent = Directory('${root.path}/missing');
        PathProviderPlatform.instance = _Paths(absent.path);
        await scavengeBuddyTempCache();
        expect(await absent.exists(), isFalse);
        final blocked = File('${root.path}/blocked');
        await blocked.writeAsString('not a cache directory');
        PathProviderPlatform.instance = _Paths('${blocked.path}/cache');
        await scavengeBuddyTempCache();
        expect(await blocked.readAsString(), 'not a cache directory');
      } finally {
        PathProviderPlatform.instance = previousPaths;
        await root.delete(recursive: true);
      }
    },
  );

  test('startup preserves another process local clips and lock', () async {
    final previousPaths = PathProviderPlatform.instance;
    final cache = await Directory.systemTemp.createTemp(
      'buddy-live-temp-test-',
    );
    PathProviderPlatform.instance = _Paths(cache.path);
    Process? owner;
    try {
      final live = await Directory('${cache.path}/buddy-temp-LIVE11').create();
      final clip = File('${live.path}/sherpa_tts_123.wav');
      await clip.writeAsString('playing in another instance');
      await clip.setLastModified(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      owner = await Process.start('dart', [
        'test/support/buddy_temp_lock.dart',
        '${live.path}/.buddy-lock',
      ]);
      await owner.stdout.first;
      await scavengeBuddyTempCache();
      expect(await clip.readAsString(), 'playing in another instance');
      expect(await File('${live.path}/.buddy-lock').exists(), isTrue);
    } finally {
      if (owner != null) {
        owner.stdin.writeln('release');
        await owner.stdin.close();
        await owner.exitCode;
      }
      await deleteBuddyTempDir();
      PathProviderPlatform.instance = previousPaths;
      await cache.delete(recursive: true);
    }
  }, skip: !Platform.isLinux);
}
