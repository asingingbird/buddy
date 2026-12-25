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

/// UNC-334 B (owner, 2026-11-16): History search finds words in every version
/// of a reply, in Chat and the Workshop alike. The message index takes each
/// version's text with the same NUL filter as the parts; schema v10 rebuilds
/// the triggers and reindexes what is already stored.

const _marker = '\u0000buddy-attached-chat\nUser: lighthouse';

// Titles contain none of the searched words (a title match lists a session
// whatever its messages hold).
Future<void> _seed(AppDatabase db) async {
  final repo = SessionRepo(db);
  for (final kind in [SessionKind.chat, SessionKind.workshop]) {
    final id = kind.name;
    await repo.upsertSession(
      SessionRow(
        id: id,
        title: 'Coach',
        kind: kind,
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await repo.insertMessage(
      StoredMessage(
        id: '${id}_1',
        sessionId: id,
        createdAt: 1,
        message: Message(
          role: Role.user,
          parts: [
            if (kind == SessionKind.workshop) const TextPart(_marker),
            const TextPart('Make me a coach'),
          ],
        ),
      ),
    );
    // Retry gave the reply a second version, the one shown.
    await repo.insertMessage(
      StoredMessage(
        id: '${id}_2',
        sessionId: id,
        createdAt: 2,
        message: const Message(
          role: Role.assistant,
          parts: [TextPart('Here is a calm, friendly coach.')],
        ),
        versions: const [
          StoredMessageVersion(text: 'Here is a coach with a pirate voice.'),
          StoredMessageVersion(text: 'Here is a calm, friendly coach.'),
          StoredMessageVersion(text: '$_marker harbour'),
        ],
        selectedVersion: 1,
      ),
    );
  }
}

Future<Set<String>> _search(AppDatabase db, String query, SessionKind kind) =>
    SessionRepo(db)
        .searchSessions(query, kind: kind)
        .then((rows) => {for (final s in rows) s.id});

/// Every version's words find the session, in both kinds; hidden marker text
/// finds nothing, in a request's parts or in a version.
Future<void> _expectEveryVersion(AppDatabase db) async {
  for (final kind in [SessionKind.chat, SessionKind.workshop]) {
    for (final word in ['pirate', 'pirate voice', 'calm', 'friendly coach']) {
      expect(await _search(db, word, kind), {kind.name}, reason: word);
    }
    for (final word in ['lighthouse', 'harbour', 'buddy-attached']) {
      expect(await _search(db, word, kind), isEmpty, reason: word);
    }
  }
}

// Schema 9's index body and the two triggers that wrote it, verbatim.
const _v9Body =
    "(SELECT coalesce(group_concat(json_extract(value, '\$.text'), char(10)), '') "
    "FROM json_each(new.parts) WHERE json_extract(value, '\$.t') = 'text' "
    "AND substr(hex(json_extract(value, '\$.text')), 1, 2) <> '00')";

/// Makes [file] what a v9 build left: the old triggers, an index holding only
/// the shown version, stamped 9.
void _makeV9(File file) {
  final raw = sqlite.sqlite3.open(file.path);
  raw
    ..execute('DROP TRIGGER messages_ai')
    ..execute('DROP TRIGGER messages_au')
    ..execute(
      'CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN '
      'INSERT INTO message_search_keys(id) VALUES (new.id); '
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'VALUES ((SELECT search_id FROM message_search_keys WHERE id = new.id), '
      'new.id, new.session_id, $_v9Body); END',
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
      'new.id, new.session_id, $_v9Body); END',
    )
    ..execute('DELETE FROM message_fts')
    ..execute(
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'SELECT k.search_id, m.id, m.session_id, '
      '${_v9Body.replaceAll('new.', 'm.')} '
      'FROM messages m JOIN message_search_keys k ON k.id = m.id',
    )
    ..execute('PRAGMA user_version = 9')
    ..close();
}

int _indexed(sqlite.Database raw, String word) => raw.select(
  'SELECT id FROM message_fts WHERE message_fts MATCH ?',
  ['"$word"'],
).length;

/// A v9 build opening its own file: no upgrade, so its index stays as is.
class _V9Database extends AppDatabase {
  _V9Database(File file) : super(NativeDatabase(file));
  @override
  int get schemaVersion => 9;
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
    root = await Directory.systemTemp.createTemp('search-versions-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test("a word only in a reply's hidden version finds its session, in Chat "
      'and the Workshop', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _seed(db);
    await _expectEveryVersion(db);
  });

  test('switching versions, or a version saved alone, keeps every version '
      'searchable', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _seed(db);
    final repo = SessionRepo(db);
    final reply = (await repo.messagesFor('chat')).last;
    // The pager back on version 1: its text becomes the shown parts.
    await repo.insertMessage(
      StoredMessage(
        id: reply.id,
        sessionId: reply.sessionId,
        createdAt: reply.createdAt,
        message: const Message(
          role: Role.assistant,
          parts: [TextPart('Here is a coach with a pirate voice.')],
        ),
        versions: reply.versions,
      ),
    );
    await _expectEveryVersion(db);

    // A version list changed with the parts untouched is indexed again.
    await db.customStatement(
      'UPDATE messages SET versions = json_insert(versions, \'\$[#]\', '
      "json_object('text', 'A coach who loves tea.')) WHERE id = 'chat_2'",
    );
    expect(await _search(db, 'loves tea', SessionKind.chat), {'chat'});
    expect(await _search(db, 'pirate', SessionKind.chat), {'chat'});
  });

  test('a v9 database is reindexed at v10, data kept, after a pre-upgrade '
      'copy that keeps the old index', () async {
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await _seed(db);
    final before = [
      for (final m in await db.select(db.messages).get()) m.toJson(),
    ];
    await db.close();
    _makeV9(file);

    final old = sqlite.sqlite3.open(file.path);
    expect(_indexed(old, 'pirate'), 0);
    expect(_indexed(old, 'calm'), 2);
    old.close();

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
      expect(version.read<int>('user_version'), 10);
      expect([
        for (final m in await db.select(db.messages).get()) m.toJson(),
      ], before);
      expect(
        (await SessionRepo(
          db,
        ).allSessions(kind: SessionKind.workshop)).single.title,
        'Coach',
      );
      await _expectEveryVersion(db);
      // The new triggers write the new body for replies saved later.
      await SessionRepo(db).insertMessage(
        const StoredMessage(
          id: 'workshop_3',
          sessionId: 'workshop',
          createdAt: 3,
          message: Message(
            role: Role.assistant,
            parts: [TextPart('Shown one')],
          ),
          versions: [
            StoredMessageVersion(text: 'An umbrella first'),
            StoredMessageVersion(text: 'Shown one'),
          ],
          selectedVersion: 1,
        ),
      );
      expect(await _search(db, 'umbrella', SessionKind.workshop), {'workshop'});
    } finally {
      await db.close();
    }

    final copy = sqlite.sqlite3.open('${file.path}.v9.bak');
    addTearDown(copy.close);
    expect(copy.userVersion, 9);
    expect(copy.select('SELECT id FROM messages'), hasLength(4));
    expect(_indexed(copy, 'pirate'), 0);
  });

  test(
    'a backup from a v9 build restores with every version searchable',
    () async {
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
      _makeV9(file);
      final old = _V9Database(file);
      addTearDown(old.close);
      expect(await _search(old, 'pirate', SessionKind.chat), isEmpty);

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
          await _expectEveryVersion(target);
        } finally {
          await target.close();
        }
      }
    },
  );
}
