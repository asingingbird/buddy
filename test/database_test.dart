import 'dart:io';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _DatabasePaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _DatabasePaths(this.root);
  final Directory root;
  @override
  Future<String?> getApplicationSupportPath() async => '${root.path}/support';
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      '${root.path}/documents';
  @override
  Future<String?> getApplicationCachePath() async => '${root.path}/cache';
  @override
  Future<String?> getTemporaryPath() async => '${root.path}/temp';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'default database opens in support, not Documents, and persists',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'buddy-database-path-',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _DatabasePaths(root);
      addTearDown(() async {
        await deleteBuddyTempDir();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      });
      final live = AppDatabase();
      try {
        await live
            .into(live.appMeta)
            .insert(
              const AppMetaCompanion(
                key: Value('path-test'),
                value: Value('persisted'),
              ),
            );
        final databases = await live.customSelect('PRAGMA database_list').get();
        expect(
          databases
              .singleWhere((row) => row.read<String>('name') == 'main')
              .read<String>('file'),
          '${root.path}/support/buddy.ba',
        );
        expect(await Directory('${root.path}/documents').exists(), isFalse);
      } finally {
        await live.close();
      }
      final reopened = AppDatabase();
      try {
        expect(
          (await reopened.select(reopened.appMeta).getSingle()).value,
          'persisted',
        );
      } finally {
        await reopened.close();
      }
    },
  );

  test('a buddy.sqlite in the folder is neither read nor renamed: Buddy '
      'was never released with that name (owner, 2026-11-21)', () async {
    final root = await Directory.systemTemp.createTemp('buddy-database-name-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _DatabasePaths(root);
    addTearDown(() async {
      await deleteBuddyTempDir();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
    final support = await Directory('${root.path}/support').create();
    final other = File('${support.path}/buddy.sqlite');
    final before = AppDatabase(NativeDatabase(other));
    await before
        .into(before.appMeta)
        .insert(
          const AppMetaCompanion(key: Value('kept'), value: Value('yes')),
        );
    await before.close();
    final bytes = other.readAsBytesSync();

    final live = AppDatabase();
    try {
      expect(
        await (live.select(
          live.appMeta,
        )..where((row) => row.key.equals('kept'))).get(),
        isEmpty,
      );
      final databases = await live.customSelect('PRAGMA database_list').get();
      expect(
        databases
            .singleWhere((row) => row.read<String>('name') == 'main')
            .read<String>('file'),
        '${support.path}/buddy.ba',
      );
    } finally {
      await live.close();
    }
    expect(other.readAsBytesSync(), bytes);
  });

  group('in-memory database', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('AppMeta round-trips a key/value', () async {
      await db
          .into(db.appMeta)
          .insert(
            const AppMetaCompanion(key: Value('locale'), value: Value('zh')),
          );

      final row = await (db.select(
        db.appMeta,
      )..where((t) => t.key.equals('locale'))).getSingle();

      expect(row.value, 'zh');
    });

    test('fresh database has the current version and full schema', () async {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final tables = await db
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
          .get();
      final names = tables.map((r) => r.read<String>('name')).toSet();
      expect(names, {
        for (final table in db.allTables) table.actualTableName,
        'message_search_keys',
        'message_fts',
        'message_fts_data',
        'message_fts_idx',
        'message_fts_content',
        'message_fts_docsize',
        'message_fts_config',
        'sqlite_sequence',
      });
      for (final table in db.allTables) {
        final columns = await db
            .customSelect('PRAGMA table_info(${table.actualTableName})')
            .get();
        expect(columns.map((r) => r.read<String>('name')).toSet(), {
          for (final column in table.$columns) column.$name,
        }, reason: table.actualTableName);
      }
    });

    test('FTS5 message_fts is queryable after a message insert', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db
          .into(db.sessions)
          .insert(
            SessionsCompanion.insert(id: 's1', createdAt: now, updatedAt: now),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'm1',
              sessionId: 's1',
              role: 'user',
              parts: '[{"t":"text","text":"hello ocean world"}]',
              createdAt: now,
            ),
          );

      final hits = await db
          .customSelect(
            "SELECT id FROM message_fts WHERE message_fts MATCH 'ocean'",
          )
          .get();

      expect(hits.map((r) => r.read<String>('id')), contains('m1'));
    });
  });
}
