import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// AGT-43.1 A (owner, 2026-11-15): Workshop History's search indexes only
/// what the user typed and the helper replied. The hidden parts of a request,
/// text parts starting with NUL (an attached chat with its transcript, its
/// label and the outside-content mark), are left out; schema v8 reindexes
/// existing messages, inside the upgrade the pre-migration copy covers.

// The parts as WorkshopController._storedMessage writes them.
const _attachMarker = '\u0000buddy-attached-chat\n';
const _outsideSources = '\u0000\u0001s';
const _labelMarker = '\u0000\u0002';
const _label = 'Nov 15 morning';
const _transcript = 'User: hello, is coffee bad for sleep?\n\nAgent: Lisbon';

// Titles contain none of the searched words (a title match lists a session
// whatever its messages hold).
const _sessions = {
  'attached': 'Drafts',
  'label': 'Weekly plan',
  'zh': '整理',
  'plain': 'Packing',
};

Future<void> _seed(AppDatabase db) async {
  final repo = SessionRepo(db);
  for (final MapEntry(key: id, value: title) in _sessions.entries) {
    await repo.upsertSession(
      SessionRow(
        id: id,
        title: title,
        kind: SessionKind.workshop,
        createdAt: 1,
        updatedAt: 1,
      ),
    );
  }
  Future<void> request(String session, List<String> parts) =>
      repo.insertMessage(
        StoredMessage(
          id: '${session}_1',
          sessionId: session,
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [for (final p in parts) TextPart(p)],
          ),
        ),
      );
  await request('attached', [
    '$_attachMarker$_transcript',
    _outsideSources,
    'Fix it so replies cite sources',
  ]);
  await request('label', [
    '$_attachMarker$_transcript',
    '$_labelMarker$_label',
    'Fix it, shorter please',
  ]);
  await request('zh', ['$_attachMarker$_transcript', '修复 引用']);
  await request('plain', ['Fix it before the trip']);
  await repo.insertMessage(
    const StoredMessage(
      id: 'attached_2',
      sessionId: 'attached',
      createdAt: 2,
      message: Message(
        role: Role.assistant,
        parts: [TextPart('A sharper version of the agent')],
      ),
    ),
  );
}

Future<Set<String>> _search(AppDatabase db, String query) async => {
  for (final s in await SessionRepo(
    db,
  ).searchSessions(query, kind: SessionKind.workshop))
    s.id,
};

/// What the user typed and the helper replied finds the session; the hidden
/// parts' words find nothing.
Future<void> _expectTypedWordsOnly(AppDatabase db) async {
  expect(await _search(db, 'it'), {'attached', 'label', 'plain'});
  expect(await _search(db, 'Fix it'), {'attached', 'label', 'plain'});
  expect(await _search(db, '修复'), {'zh'});
  expect(await _search(db, 'replies cite'), {'attached'});
  expect(await _search(db, 'shorter'), {'label'});
  expect(await _search(db, 'sharper'), {'attached'});
  for (final word in [
    'buddy',
    'attached',
    'chat',
    'Nov',
    'morning',
    'hello',
    'coffee',
    'is',
    'Lisbon',
    'User',
  ]) {
    expect(await _search(db, word), isEmpty, reason: word);
  }
  // "agent" is in the helper's reply, not only in the transcript's labels.
  expect(await _search(db, 'Agent'), {'attached'});
}

// Schema 7's index body and the two triggers that wrote it, verbatim.
const _v7Body =
    "(SELECT coalesce(group_concat(json_extract(value, '\$.text'), char(10)), '') "
    "FROM json_each(new.parts) WHERE json_extract(value, '\$.t') = 'text')";

/// Makes [file] what a v7 build left: the old triggers, an index holding
/// every text part, stamped 7.
void _makeV7(File file) {
  final raw = sqlite.sqlite3.open(file.path);
  raw
    ..execute('DROP TRIGGER messages_ai')
    ..execute('DROP TRIGGER messages_au')
    ..execute(
      'CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN '
      'INSERT INTO message_search_keys(id) VALUES (new.id); '
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'VALUES ((SELECT search_id FROM message_search_keys WHERE id = new.id), '
      'new.id, new.session_id, $_v7Body); END',
    )
    ..execute(
      'CREATE TRIGGER messages_au '
      'AFTER UPDATE OF id, session_id, parts ON messages '
      'WHEN old.id IS NOT new.id '
      'OR old.session_id IS NOT new.session_id OR old.parts IS NOT new.parts BEGIN '
      'DELETE FROM message_fts WHERE rowid = '
      '(SELECT search_id FROM message_search_keys WHERE id = old.id); '
      'UPDATE message_search_keys SET id = new.id WHERE id = old.id; '
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'VALUES ((SELECT search_id FROM message_search_keys WHERE id = new.id), '
      'new.id, new.session_id, $_v7Body); END',
    )
    ..execute('DELETE FROM message_fts')
    ..execute(
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'SELECT k.search_id, m.id, m.session_id, '
      '${_v7Body.replaceAll('new.', 'm.')} '
      'FROM messages m JOIN message_search_keys k ON k.id = m.id',
    )
    ..execute('PRAGMA user_version = 7')
    ..close();
}

int _indexed(sqlite.Database raw, String word) => raw.select(
  'SELECT id FROM message_fts WHERE message_fts MATCH ?',
  ['"$word"'],
).length;

/// A v7 build opening its own file: no upgrade, so its index stays as is.
class _V7Database extends AppDatabase {
  _V7Database(File file) : super(NativeDatabase(file));
  @override
  int get schemaVersion => 7;
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('workshop-markers-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test("a request's hidden parts stay out of History's search", () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _seed(db);
    await _expectTypedWordsOnly(db);
  });

  test('saving a request again keeps its hidden parts out', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _seed(db);
    await SessionRepo(db).insertMessage(
      const StoredMessage(
        id: 'plain_1',
        sessionId: 'plain',
        createdAt: 1,
        message: Message(
          role: Role.user,
          parts: [
            TextPart('$_labelMarker$_label'),
            TextPart('Fix it before the trip'),
          ],
        ),
      ),
    );
    expect(await _search(db, 'morning'), isEmpty);
    expect(await _search(db, 'Fix it'), {'attached', 'label', 'plain'});
  });

  test('a v7 database is reindexed at v8, after a pre-upgrade copy that keeps '
      'the old index', () async {
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await _seed(db);
    await db.close();
    _makeV7(file);

    db = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      await _expectTypedWordsOnly(db);
      // The new triggers write the new body for messages saved later.
      await SessionRepo(db).insertMessage(
        const StoredMessage(
          id: 'plain_2',
          sessionId: 'plain',
          createdAt: 3,
          message: Message(
            role: Role.user,
            parts: [
              TextPart('$_labelMarker$_label'),
              TextPart('Add an umbrella'),
            ],
          ),
        ),
      );
      expect(await _search(db, 'morning'), isEmpty);
      expect(await _search(db, 'umbrella'), {'plain'});
    } finally {
      await db.close();
    }

    final copy = sqlite.sqlite3.open('${file.path}.v7.bak');
    addTearDown(copy.close);
    expect(copy.userVersion, 7);
    expect(copy.select('SELECT id FROM messages'), hasLength(5));
    // The copy is the file as v7 left it, marker words still indexed.
    expect(_indexed(copy, 'buddy'), 3);
  });

  test('a backup from a v7 build restores searchable without the hidden '
      'parts', () async {
    final keys = _Keys();
    ConfigService config(AppDatabase db) => ConfigService(
      ProviderRepo(db),
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      SearchConfigRepo(SettingsRepo(db), keys),
      SettingsRepo(db),
      null,
      CallRepo(db),
      keys,
    );
    final file = File('${root.path}/old.sqlite');
    final seeded = AppDatabase(NativeDatabase(file));
    await _seed(seeded);
    await seeded.close();
    _makeV7(file);
    final old = _V7Database(file);
    addTearDown(old.close);
    expect(await _search(old, 'buddy'), {'attached', 'label', 'zh'});

    final backup = File('${root.path}/old.bbk');
    final plan = await config(old).prepareBackup(
      const BackupSelection(providers: false, secrets: false, chatIds: null),
    );
    await config(
      old,
    ).exportBackup(backup, plan, 'Tr0ubad0ur&3', iterations: 100000);

    for (final mode in ImportMode.values) {
      final target = AppDatabase(NativeDatabase.memory());
      try {
        await config(
          target,
        ).importBackup(backup, 'Tr0ubad0ur&3', target, mode: mode);
        await _expectTypedWordsOnly(target);
      } finally {
        await target.close();
      }
    }
  });
}
