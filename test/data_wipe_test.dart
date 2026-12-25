import 'dart:io';

import 'package:buddy/app/instance_lock.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Keys implements EnumerableSecureKeyStore {
  final values = <String, String>{};

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<Set<String>> keyRefs() async => values.keys.toSet();
}

/// "Delete all data" must leave the device as if Buddy were newly installed:
/// no rows, no keys, no model or attachment files.
void main() {
  late Directory support;
  late Directory temp;
  late Directory documents;
  late AppDatabase db;
  late _Keys keys;

  setUp(() async {
    support = Directory.systemTemp.createTempSync('wipe-support');
    temp = Directory.systemTemp.createTempSync('wipe-temp');
    documents = Directory.systemTemp.createTempSync('wipe-docs');
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();

    await db
        .into(db.providers)
        .insert(
          ProvidersCompanion.insert(
            id: 'p1',
            name: 'Gateway',
            kind: 'openAiCompatible',
            baseUrl: 'https://gateway.example.com',
            keyRef: 'p1.key',
          ),
        );
    await keys.write('p1.key', 'sk-secret');
    await db
        .into(db.appMeta)
        .insert(
          AppMetaCompanion.insert(key: 'search.tavily.count', value: '2'),
        );
    await keys.write('search.tavily.0', 'tvly-1');
    await keys.write('search.tavily.1', 'tvly-2');
    await db
        .into(db.appMeta)
        .insert(AppMetaCompanion.insert(key: 'ui.theme', value: 'dark'));
    await db
        .into(db.appMeta)
        .insert(
          AppMetaCompanion.insert(
            key: 'backup.lastSuccess',
            value: '{"at":1793400000000,"bytes":2048}',
          ),
        );

    for (final name in DataWipe.supportFolders) {
      final file = File(p.join(support.path, name, 'data.bin'));
      await file.create(recursive: true);
      await file.writeAsString('x');
    }
    await File(p.join(support.path, 'secure_store.enc')).writeAsString('x');
    await File(p.join(temp.path, 'clip.wav')).writeAsString('x');
    await File(p.join(documents.path, 'buddy.ba.v19.bak')).writeAsString('x');
    await File(p.join(support.path, 'buddy.ba.v18.bak')).writeAsString('x');
    await File(
      p.join(support.path, 'buddy.ba.v18.bak.created'),
    ).writeAsString('2026-11-01T00:00:00.000Z');
    await File(p.join(documents.path, 'unrelated.txt')).writeAsString('x');
  });

  tearDown(() async {
    await db.close();
    for (final d in [support, temp, documents]) {
      if (d.existsSync()) await d.delete(recursive: true);
    }
  });

  test('queued stale writers cannot repopulate the retired database', () async {
    final wipe = DataWipe(
      db: db,
      keys: keys,
      supportDir: () async {
        await expectLater(
          db
              .into(db.appMeta)
              .insert(
                AppMetaCompanion.insert(
                  key: 'translate.history',
                  value: 'old-history',
                ),
              ),
          throwsA(anything),
        );
        return support;
      },
      tempDir: () async => temp,
      tempIsPrivate: (_) => true,
    );
    final first = wipe.run();
    expect(identical(first, wipe.run()), isTrue);
    expect(await first, 0);
    expect(await db.select(db.appMeta).get(), isEmpty);
  });

  DataWipe wipe() => DataWipe(
    db: db,
    keys: keys,
    supportDir: () async => support,
    tempDir: () async => temp,
    tempIsPrivate: (_) => true,
  );

  test('wipe preserves the instance lock file and kernel ownership', () async {
    final lock = AppInstanceLock();
    await lock.acquire(support);
    try {
      expect(await wipe().run(), 0);
      expect(
        await File(p.join(support.path, AppInstanceLock.fileName)).exists(),
        isTrue,
      );
      final probe = await Process.run('dart', [
        'run',
        'test/support/instance_lock_process.dart',
        support.path,
        'probe',
      ]);
      expect(probe.exitCode, 0, reason: probe.stderr.toString());
      expect(probe.stdout.toString().trim(), 'busy');
    } finally {
      await lock.close();
    }
  });

  test('removes every stored key, including search keys', () async {
    await keys.write('orphan.key', 'lost-provider-secret');
    await keys.write('search.removed.99', 'lost-search-secret');
    expect(await wipe().run(), 0);
    expect(keys.values, isEmpty);
  });

  test('empties every database table', () async {
    await wipe().run();
    for (final table in db.allTables) {
      final count = await db
          .customSelect('SELECT COUNT(*) AS n FROM ${table.actualTableName}')
          .getSingle();
      expect(count.read<int>('n'), 0, reason: table.actualTableName);
    }
  });

  test('deletes model, attachment, audio and log files', () async {
    await wipe().run();
    for (final name in DataWipe.supportFolders) {
      expect(Directory(p.join(support.path, name)).existsSync(), isFalse);
    }
    expect(
      File(p.join(support.path, 'secure_store.enc')).existsSync(),
      isFalse,
    );
    expect(temp.listSync(), isEmpty);
  });

  test('deletes pre-upgrade database copies and nothing else there', () async {
    await wipe().run();
    expect(
      File(p.join(support.path, 'buddy.ba.v18.bak')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(support.path, 'buddy.ba.v18.bak.created')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(documents.path, 'buddy.ba.v19.bak')).existsSync(),
      isTrue,
    );
    expect(File(p.join(documents.path, 'unrelated.txt')).existsSync(), isTrue);
  });

  test('leaves no deleted text in the database file or its WAL', () async {
    final dir = Directory.systemTemp.createTempSync('wipe-file-db');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'buddy.ba');
    final fileDb = AppDatabase(
      NativeDatabase(
        File(path),
        setup: (raw) => raw.execute('PRAGMA journal_mode = WAL'),
      ),
    );
    const marker = 'wipe-marker-7c1f0e';
    for (var i = 0; i < 50; i++) {
      await fileDb
          .into(fileDb.appMeta)
          .insert(AppMetaCompanion.insert(key: 'note.$i', value: marker));
    }

    await DataWipe(
      db: fileDb,
      keys: keys,
      supportDir: () async => support,
      tempDir: () async => temp,
    ).run();
    final leftover = [
      for (final name in ['buddy.ba', 'buddy.ba-wal'])
        if (File(p.join(dir.path, name)).existsSync())
          String.fromCharCodes(File(p.join(dir.path, name)).readAsBytesSync()),
    ].join();
    await fileDb.close();

    expect(leftover, isNot(contains(marker)));
  });

  test('only a fresh connection can write after the wipe', () async {
    await wipe().run();
    await expectLater(
      db
          .into(db.appMeta)
          .insert(AppMetaCompanion.insert(key: 'ui.theme', value: 'light')),
      throwsA(anything),
    );
    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    await fresh
        .into(fresh.appMeta)
        .insert(AppMetaCompanion.insert(key: 'ui.theme', value: 'light'));
    expect((await fresh.select(fresh.appMeta).get()).single.value, 'light');
  });

  test(
    'preserves foreign shared-temp entries when wiping Buddy data',
    () async {
      final foreign = File(p.join(temp.path, 'foreign.txt'));
      await foreign.writeAsString('another application');
      final incoming = Directory(p.join(temp.path, 'incoming'));
      await incoming.create();
      for (final name in ['buddy', 'buddy-share', 'buddy_cloud_tts_old']) {
        await Directory(p.join(temp.path, name)).create();
      }
      final legacyClip = File(p.join(temp.path, 'sherpa_tts_old.wav'));
      await legacyClip.writeAsString('audio');

      await DataWipe(
        db: db,
        keys: keys,
        supportDir: () async => support,
        tempDir: () async => temp,
        tempIsPrivate: (_) => false,
      ).run();

      expect(foreign.existsSync(), isTrue);
      expect(incoming.existsSync(), isTrue);
      expect(legacyClip.existsSync(), isTrue);
      expect(Directory(p.join(temp.path, 'buddy')).existsSync(), isTrue);
      for (final name in ['buddy-share', 'buddy_cloud_tts_old']) {
        expect(Directory(p.join(temp.path, name)).existsSync(), isTrue);
      }
    },
  );

  test(
    'wipe removes encrypted key copies and incomplete migration backups, not locks',
    () async {
      final removed = [
        'secure_store.enc.corrupt.123',
        'secure_store.enc.tmp.123',
        'buddy.ba.v1.bak.tmp',
        'buddy.ba.v1.bak.tmp-journal',
        'buddy.ba.v1.bak-journal',
        'buddy.ba.v2.bak',
        'buddy.ba.v2.bak.created',
      ];
      final kept = ['instance.lock', 'foreign.bak.tmp'];
      for (final name in [...removed, ...kept]) {
        await File(p.join(support.path, name)).writeAsString('private copy');
      }
      expect(await wipe().run(), 0);
      for (final name in removed) {
        expect(
          File(p.join(support.path, name)).existsSync(),
          isFalse,
          reason: name,
        );
      }
      for (final name in kept) {
        expect(
          File(p.join(support.path, name)).existsSync(),
          isTrue,
          reason: name,
        );
      }
    },
  );

  test(
    'wipe removes current-user cache residue without following links or touching shared temp',
    () async {
      final cache = await Directory(p.join(support.path, 'cache')).create();
      final own = Directory(p.join(cache.path, 'buddy-temp-old'));
      await own.create();
      await File(p.join(own.path, 'private.wav')).writeAsString('audio');
      final foreign = await Directory(p.join(temp.path, 'foreign')).create();
      final link = Link(p.join(cache.path, 'buddy-temp-link'));
      if (!Platform.isWindows) await link.create(foreign.path);
      final failures = await DataWipe(
        db: db,
        keys: keys,
        supportDir: () async => support,
        tempDir: () async => temp,
        cacheDir: () async => cache,
        tempIsPrivate: (_) => false,
      ).run();
      expect(failures, 0);
      expect(own.existsSync(), isFalse);
      expect(foreign.existsSync(), isTrue);
      if (!Platform.isWindows) expect(link.existsSync(), isTrue);
    },
  );

  test(
    'on an iOS layout the wipe also empties tmp, keeping only its inbox',
    () async {
      // iOS: getTemporaryDirectory() is Library/Caches, while image_picker,
      // file_selector (asCopy) and the OS-open inbox write into tmp/.
      final caches = temp;
      final tmp = Directory.systemTemp.createTempSync('wipe-ios-tmp');
      addTearDown(() => tmp.delete(recursive: true));
      final photo = File(p.join(tmp.path, 'image_picker_ABC.jpg'));
      final document = File(
        p.join(tmp.path, 'io.github.asingingbird.Buddy-Inbox', 'doc.pdf'),
      );
      final waiting = File(p.join(tmp.path, 'incoming', 'Waiting.bbk'));
      for (final file in [photo, document, waiting]) {
        await file.create(recursive: true);
        await file.writeAsString('private');
      }
      final failures = await DataWipe(
        db: db,
        keys: keys,
        supportDir: () async => support,
        tempDir: () async => caches,
        appTempDir: () async => tmp,
        tempIsPrivate: (_) => true,
      ).run();
      expect(failures, 0);
      expect(caches.listSync(), isEmpty);
      expect(photo.existsSync(), isFalse);
      expect(document.parent.existsSync(), isFalse);
      expect(waiting.existsSync(), isTrue);
      expect(tmp.listSync().map((e) => p.basename(e.path)), ['incoming']);
    },
  );

  group('UNC-86: macOS drop staging', () {
    // A sandboxed Mac's layout: path_provider names the container's
    // Library/Caches/<id> and Library/Application Support/<id>, while the
    // vendored desktop_drop writes each promised file (a photo dragged out
    // of Photos, a Mail attachment) into the container's tmp/Drops/<stamp>.
    late Directory root;
    late Directory data;
    late Directory caches;
    late Directory macSupport;
    late Directory drops;

    setUp(() {
      root = Directory.systemTemp.createTempSync('wipe-mac');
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
      macSupport = Directory(
        p.join(
          data.path,
          'Library',
          'Application Support',
          'io.github.asingingbird.Buddy',
        ),
      )..createSync(recursive: true);
      drops = Directory(p.join(data.path, 'tmp', 'Drops'));
    });

    tearDown(() => root.delete(recursive: true));

    DataWipe macWipe({bool private = true}) => DataWipe(
      db: db,
      keys: keys,
      supportDir: () async => macSupport,
      tempDir: () async => caches,
      tempIsPrivate: (_) => private,
    );

    test('the wipe removes tmp/Drops, and keeps the rest of tmp, other '
        'folders and the instance lock', () async {
      final promised = File(
        p.join(drops.path, '20261126_101500_123Z', 'IMG_0001.HEIC'),
      );
      // Every drop makes a stamped folder; a Finder drop's stays empty.
      final finderDrop = Directory(p.join(drops.path, '20261126_101600_456Z'));
      final otherTemp = File(p.join(data.path, 'tmp', 'Printed.pdf'));
      final outside = File(p.join(root.path, 'tmp', 'Drops', 'x', 'a.png'));
      for (final file in [promised, otherTemp, outside]) {
        await file.create(recursive: true);
        await file.writeAsString('private');
      }
      await finderDrop.create(recursive: true);
      final lock = AppInstanceLock();
      await lock.acquire(macSupport);
      try {
        expect(await macWipe().run(), 0);
        expect(drops.existsSync(), isFalse);
        expect(otherTemp.existsSync(), isTrue);
        expect(outside.existsSync(), isTrue);
        expect(
          File(p.join(macSupport.path, AppInstanceLock.fileName)).existsSync(),
          isTrue,
        );
        final probe = await Process.run('dart', [
          'run',
          'test/support/instance_lock_process.dart',
          macSupport.path,
          'probe',
        ]);
        expect(probe.exitCode, 0, reason: probe.stderr.toString());
        expect(probe.stdout.toString().trim(), 'busy');
      } finally {
        await lock.close();
      }
    });

    test('a Drops link goes, and what it points at stays', () async {
      final target = File(p.join(root.path, 'elsewhere', 'kept.txt'));
      await target.create(recursive: true);
      await target.writeAsString('not Buddy');
      await Directory(p.join(data.path, 'tmp')).create();
      await Link(drops.path).create(target.parent.path);
      expect(await macWipe().run(), 0);
      expect(Link(drops.path).existsSync(), isFalse);
      expect(target.existsSync(), isTrue);
    }, skip: Platform.isWindows);

    test('a shared temporary folder keeps its Drops', () async {
      final promised = File(p.join(drops.path, 'stamp', 'IMG_0001.HEIC'));
      await promised.create(recursive: true);
      await macWipe(private: false).run();
      expect(promised.existsSync(), isTrue);
    });
    // Which layouts name a Drops folder: test/drop_staging_test.dart.
  });

  test('REG-249.5: on an Android layout the wipe empties the picked copies and '
      'keeps the rest of the inbox', () async {
    // Android: cache/incoming holds Open with's and Share's copies, and
    // cache/incoming/picked Buddy's copies of the files the user picked.
    final waiting = File(p.join(temp.path, 'incoming', 'Waiting.bbk'));
    final picked = File(
      p.join(temp.path, 'incoming', 'picked', '1a2b', 'Report.pdf'),
    );
    final backup = File(p.join(temp.path, 'incoming', 'picked', 'Old.bbk'));
    for (final file in [waiting, picked, backup]) {
      await file.create(recursive: true);
      await file.writeAsString('private');
    }
    final failures = await DataWipe(
      db: db,
      keys: keys,
      supportDir: () async => support,
      tempDir: () async => temp,
      tempIsPrivate: (_) => true,
    ).run();
    expect(failures, 0);
    expect(picked.existsSync(), isFalse);
    expect(backup.existsSync(), isFalse);
    expect(
      Directory(p.join(temp.path, 'incoming', 'picked')).existsSync(),
      isFalse,
    );
    expect(waiting.existsSync(), isTrue);
  });
}
