import 'package:buddy/data/db/database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unindexed updates do not write the FTS table', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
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
            parts: '[{"t":"text","text":"ocean"}]',
            createdAt: 1,
          ),
        );
    await db.customStatement('DROP TABLE message_fts');

    await db.customStatement(
      "UPDATE messages SET selected_version = 1 WHERE id = 'm'",
    );

    expect((await db.select(db.messages).get()).single.selectedVersion, 1);
  });
}
