import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_turn.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _RacingRepo extends CallRepo {
  _RacingRepo(super.db, {required super.deleteAudio});
  Future<bool>? clipUpdate;
  final _callerZone = Zone.current;
  bool race = false;

  @override
  Future<List<CallTurnRow>> turnRowsFor(String sessionId) async {
    final rows = await super.turnRowsFor(sessionId);
    if (race) {
      race = false;
      clipUpdate = _callerZone.run(() => updateTurnAudioPath('u', 'clip'));
      await pumpEventQueue();
    }
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('an interrupted grammar check reloads with retryable failure', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CallRepo(db);
    await repo.saveSession(
      sessionId: 's',
      language: 'en',
      turns: [
        const CallTurn(
          id: 'u',
          role: Role.user,
          text: 'Hello',
          grammarFailed: true,
          grammarError: 'Interrupted',
        ),
      ],
    );

    final turn = (await repo.loadTurns('s')).single;

    expect(turn.grammarAttempts, 0);
    expect(turn.grammarFailed, isTrue);
    expect(turn.grammarError, 'Interrupted');
    expect(turn.reviewed, isFalse);
  });

  test('explicit reviewed grammar state round-trips a pass', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CallRepo(db);
    await repo.saveSession(
      sessionId: 's',
      language: 'en',
      turns: [
        const CallTurn(id: 'u', role: Role.user, text: 'Hello', reviewed: true),
      ],
    );

    final turn = (await repo.loadTurns('s')).single;

    expect(turn.reviewed, isTrue);
    expect(turn.grammarFailed, isFalse);
    expect(turn.grammarAttempts, 0);
  });

  test(
    'a clip update racing deletion is rejected or its clip is deleted',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final deleted = <String>[];
      final repo = _RacingRepo(
        db,
        deleteAudio: (ref) async => deleted.add(ref),
      );
      await repo.saveSession(
        sessionId: 's',
        language: 'en',
        turns: [const CallTurn(id: 'u', role: Role.user, text: 'Hello')],
      );
      repo.race = true;

      await repo.deleteSession('s');

      final updated = await repo.clipUpdate;
      expect(updated == false || deleted.contains('clip'), isTrue);
    },
  );
}
