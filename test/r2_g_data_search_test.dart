import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('r2-search');
    file = File('${dir.path}/buddy.sqlite');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> seed() async {
    final db = AppDatabase(NativeDatabase(file));
    await db
        .into(db.sessions)
        .insert(SessionsCompanion.insert(id: 's', createdAt: 1, updatedAt: 1));
    await db
        .into(db.messages)
        .insert(
          MessagesCompanion.insert(
            id: 'm',
            sessionId: 's',
            role: 'user',
            createdAt: 1,
            parts: jsonEncode([
              {'t': 'text', 'text': 'hello\nPython install\n今天天气很好，我们去公园散步'},
              {'t': 'file', 'name': 'hidden.pdf', 'mime': 'application/pdf'},
            ]),
          ),
        );
    await db.close();
  }

  for (final query in ['Python', '天气很好', '公园', '园', '天气 公园', 'Python 天气']) {
    test(
      'text search finds $query after reopening the current database',
      () async {
        await seed();
        final db = AppDatabase(NativeDatabase(file));
        addTearDown(db.close);
        final found = await SessionRepo(db).searchSessions(query);
        expect(found.map((s) => s.id), ['s']);
      },
    );
  }

  test('search excludes JSON metadata', () async {
    await seed();
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    expect(await SessionRepo(db).searchSessions('text'), isEmpty);
    expect(await SessionRepo(db).searchSessions('hidden'), isEmpty);
  });

  test(
    'short search matches literal percent and underscore, not wildcards',
    () async {
      await seed();
      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);
      final repo = SessionRepo(db);
      expect(await repo.searchSessions('%_'), isEmpty);
      await db.customStatement('UPDATE messages SET parts = ? WHERE id = ?', [
        jsonEncode([
          {'t': 'text', 'text': 'literal %_ 天气'},
        ]),
        'm',
      ]);
      expect((await repo.searchSessions('%_ 天气')).map((row) => row.id), ['s']);
      expect(await repo.searchSessions('天气 公园'), isEmpty);
    },
  );

  test('multiword title search requires every word in that title', () async {
    await seed();
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.customStatement('UPDATE sessions SET title = ? WHERE id = ?', [
      '旅行 天气 建议',
      's',
    ]);
    expect(
      (await SessionRepo(db).searchSessions('旅行 建议')).map((row) => row.id),
      ['s'],
    );
    expect(await SessionRepo(db).searchSessions('旅行 缺少'), isEmpty);
  });

  test(
    'text update and delete keep the index synchronized after vacuum',
    () async {
      await seed();
      final db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);
      await db.customStatement('VACUUM');
      await db.customStatement('UPDATE messages SET parts = ? WHERE id = ?', [
        jsonEncode([
          {'t': 'text', 'text': '春天樱花开放'},
        ]),
        'm',
      ]);
      final repo = SessionRepo(db);
      expect((await repo.searchSessions('樱花')).map((s) => s.id), ['s']);
      expect(await repo.searchSessions('Python'), isEmpty);
      await db.customStatement("DELETE FROM messages WHERE id = 'm'");
      expect(await repo.searchSessions('樱花'), isEmpty);
      expect(await db.customSelect('SELECT * FROM message_fts').get(), isEmpty);
    },
  );

  test('bundled SQLite supports trigram', () {
    final raw = sqlite3.openInMemory();
    addTearDown(raw.close);
    raw.execute(
      "CREATE VIRTUAL TABLE probe USING fts5(body, tokenize='trigram')",
    );
    raw.execute("INSERT INTO probe VALUES ('今天天气很好')");
    expect(
      raw.select("SELECT body FROM probe WHERE probe MATCH '天气很'"),
      hasLength(1),
    );
  });

  test('stable search keys survive message rowid renumbering', () async {
    await seed();
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final before = await db.customSelect('SELECT rowid FROM message_fts').get();
    await db.customStatement("UPDATE messages SET rowid = 100 WHERE id = 'm'");
    await db.customStatement('VACUUM');
    await db.customStatement('UPDATE messages SET parts = ? WHERE id = ?', [
      jsonEncode([
        {'t': 'text', 'text': 'stable needle'},
      ]),
      'm',
    ]);
    final after = await db.customSelect('SELECT rowid FROM message_fts').get();
    expect(after.single.data, before.single.data);
    expect((await SessionRepo(db).searchSessions('needle')).map((s) => s.id), [
      's',
    ]);
  });
}
