import 'dart:io';

import 'package:buddy/core/buddy_path_provider_linux.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/private_data_directory.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_linux/path_provider_linux.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:xdg_directories/xdg_directories.dart' as xdg;

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements EnumerableSecureKeyStore {
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<Set<String>> keyRefs() async => {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('canonical Linux storage', () {
    late Directory root;
    late PathProviderPlatform previous;
    late xdg.EnvironmentAccessor? previousEnvironment;

    setUp(() async {
      previous = PathProviderPlatform.instance;
      previousEnvironment = xdg.xdgEnvironmentOverride;
      root = await Directory.systemTemp.createTemp('buddy-storage-policy-');
      xdg.xdgEnvironmentOverride = (key) => switch (key) {
        'HOME' => root.path,
        'XDG_DATA_HOME' => '${root.path}/data',
        'XDG_CACHE_HOME' => '${root.path}/cache',
        _ => null,
      };
      PathProviderPlatform.instance = PathProviderLinux.private(
        executableName: 'buddy',
        applicationId: 'io.github.asingingbird.buddy',
      );
    });

    tearDown(() async {
      await deleteBuddyTempDir();
      PathProviderPlatform.instance = previous;
      xdg.xdgEnvironmentOverride = previousEnvironment;
      await root.delete(recursive: true);
    });

    test(
      'clean first launch creates canonical support and cache only',
      () async {
        final support = await privateDataDirectory();
        final cache = await getApplicationCacheDirectory();
        expect(PathProviderPlatform.instance, isA<BuddyPathProviderLinux>());
        expect(support.path, '${root.path}/data/io.github.asingingbird.buddy');
        expect(cache.path, '${root.path}/cache/io.github.asingingbird.buddy');
        expect((await support.stat()).mode & 0x1ff, 0x1c0);
        expect(await Directory('${root.path}/data/buddy').exists(), isFalse);
        expect(await Directory('${root.path}/cache/buddy').exists(), isFalse);
      },
    );

    test(
      'existing legacy data is neither adopted, chmodded nor cleaned',
      () async {
        final legacy = Directory('${root.path}/data/buddy');
        final legacyCache = Directory('${root.path}/cache/buddy');
        for (final directory in [legacy, legacyCache]) {
          await directory.create(recursive: true);
          await Process.run('chmod', ['755', directory.path]);
        }
        final foreignFiles = <File>[];
        for (final name in ['import_staging', 'attachments', 'speech_models']) {
          final file = File('${legacy.path}/$name/foreign.txt');
          await file.create(recursive: true);
          await file.writeAsString('untouched legacy data');
          foreignFiles.add(file);
        }
        final oldDatabase = File('${legacy.path}/buddy.sqlite');
        await oldDatabase.writeAsString('genuine or unrelated legacy database');
        final oldKey = File('${legacy.path}/secure_store.enc');
        await oldKey.writeAsString('legacy key');
        final oldClip = File('${legacyCache.path}/buddy-temp-ABC123/clip.wav');
        await oldClip.create(recursive: true);
        await oldClip.writeAsString('legacy audio');

        final support = await privateDataDirectory();
        for (final name in ['buddy.sqlite', 'buddy.ba']) {
          expect(await File('${support.path}/$name').exists(), isFalse);
        }
        expect(
          await File('${support.path}/secure_store.enc').exists(),
          isFalse,
        );
        final canonicalFile = File('${support.path}/attachments/owned.txt');
        await canonicalFile.create(recursive: true);
        await canonicalFile.writeAsString('Buddy data');
        final temp = await buddyTempDir();
        expect(
          temp.parent.path,
          '${root.path}/cache/io.github.asingingbird.buddy',
        );
        final db = AppDatabase(NativeDatabase.memory());
        try {
          expect(await DataWipe(db: db, keys: _Keys()).run(), 0);
        } finally {
          await db.close();
        }
        expect(await canonicalFile.exists(), isFalse);
        expect(await temp.exists(), isFalse);
        for (final file in foreignFiles) {
          expect(await file.readAsString(), 'untouched legacy data');
        }
        expect(
          await oldDatabase.readAsString(),
          'genuine or unrelated legacy database',
        );
        expect(await oldKey.readAsString(), 'legacy key');
        expect(await oldClip.readAsString(), 'legacy audio');
        for (final directory in [legacy, legacyCache]) {
          expect((await directory.stat()).mode & 0x1ff, 0x1ed);
        }
      },
    );

    test('Linux never treats the entire temporary root as owned', () async {
      await privateDataDirectory();
      final temporary = await getTemporaryDirectory();
      expect(buddyTempIsPrivate(temporary), isFalse);
      // This must also hold when run inside Flatpak: only canonical cache
      // roots are eligible, not an older `buddy` folder elsewhere in /tmp.
      expect(buddyTempIsPrivate(Directory('${root.path}/tmp')), isFalse);
    });

    test('preparation leaves injected platform paths in place', () async {
      final fake = _Paths('${root.path}/test-support');
      PathProviderPlatform.instance = fake;
      expect((await privateDataDirectory()).path, fake.path);
      expect(PathProviderPlatform.instance, same(fake));
    });
  }, skip: !Platform.isLinux);
}
