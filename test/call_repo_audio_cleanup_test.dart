import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// An [AppDatabase] whose transactions can be made to fail on demand, so a
/// test can stand up the exact moment the row delete fails AFTER the audio
/// refs were captured.
class _FlakyDb extends AppDatabase {
  _FlakyDb([super.executor]);

  bool failTransactions = false;

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    if (failTransactions) {
      return Future.error(StateError('injected transaction failure'));
    }
    return super.transaction(action, requireNew: requireNew);
  }
}

/// Deleting a call session must take its turn audio with it: these are real
/// files under the app-support dir, and a replay reference must never outlive
/// the row that named it.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  List<CallTurn> turns() => const [
    CallTurn(id: 'u1', role: Role.user, text: 'hello', audioPath: 'ref-u1'),
    CallTurn(id: 'a1', role: Role.assistant, text: 'hi there'),
    CallTurn(id: 'u2', role: Role.user, text: 'again', audioPath: 'ref-u2'),
  ];

  test('deleteSession deletes every referenced turn audio clip', () async {
    final deletedAudio = <String>[];
    final repo = CallRepo(
      db,
      deleteAudio: (ref) async => deletedAudio.add(ref),
      sweepAudio: (_) async {},
    );
    await repo.saveSession(sessionId: 's1', language: 'en', turns: turns());

    await repo.deleteSession('s1');

    expect(
      deletedAudio,
      containsAll(['ref-u1', 'ref-u2']),
      reason: 'each persisted audioPath must be deleted with its session',
    );
    expect(deletedAudio, hasLength(2), reason: 'turns without audio have none');
    expect(await repo.listSessions(), isEmpty);
    expect(await repo.loadTurns('s1'), isEmpty);
  });

  test('a failed session row delete preserves the referenced audio', () async {
    final flaky = _FlakyDb(NativeDatabase.memory());
    addTearDown(flaky.close);
    final deletedAudio = <String>[];
    final repo = CallRepo(
      flaky,
      deleteAudio: (ref) async => deletedAudio.add(ref),
      sweepAudio: (_) async {},
    );
    await repo.saveSession(sessionId: 's1', language: 'en', turns: turns());

    flaky.failTransactions = true;
    await expectLater(repo.deleteSession('s1'), throwsStateError);

    expect(
      deletedAudio,
      isEmpty,
      reason:
          'the row delete never committed, so every replay reference '
          'is still live — deleting the clips would strand the rows',
    );
    expect(
      await repo.loadTurns('s1'),
      hasLength(3),
      reason: 'the failed transaction rolled back: the rows survive',
    );
    // Recovery: once the database works again, the same delete takes the
    // audio with the rows.
    flaky.failTransactions = false;
    await repo.deleteSession('s1');
    expect(deletedAudio, containsAll(['ref-u1', 'ref-u2']));
    expect(await repo.listSessions(), isEmpty);
  });

  test(
    'deleteSession of an audio-less session touches no audio seam',
    () async {
      final deletedAudio = <String>[];
      final repo = CallRepo(
        db,
        deleteAudio: (ref) async => deletedAudio.add(ref),
        sweepAudio: (_) async {},
      );
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: const [CallTurn(id: 'u1', role: Role.user, text: 'quiet')],
      );

      await repo.deleteSession('s1');

      expect(deletedAudio, isEmpty);
      expect(await repo.listSessions(), isEmpty);
    },
  );

  test('sweepOrphanedAudio sweeps everything no turn row references', () async {
    Set<String>? kept;
    final repo = CallRepo(
      db,
      deleteAudio: (_) async {},
      sweepAudio: (keep) async => kept = keep,
    );
    await repo.saveSession(sessionId: 's1', language: 'en', turns: turns());
    await repo.saveSession(
      sessionId: 's2',
      language: 'en',
      turns: const [
        CallTurn(id: 'u9', role: Role.user, text: 'other', audioPath: 'ref-u9'),
      ],
    );

    await repo.sweepOrphanedAudio();

    expect(kept, {
      'ref-u1',
      'ref-u2',
      'ref-u9',
    }, reason: 'the sweep keeps exactly the refs surviving rows point at');
  });

  test('updateTurnAudioPath persists a late-arriving audio ref', () async {
    final repo = CallRepo(db, deleteAudio: (_) async {});
    await repo.saveSession(sessionId: 's1', language: 'en', turns: turns());

    final updated = await repo.updateTurnAudioPath('a1', 'ref-a1');

    expect(updated, isTrue);
    final reloaded = await repo.loadTurns('s1');
    expect(reloaded.firstWhere((t) => t.id == 'a1').audioPath, 'ref-a1');
    // Untouched turns keep their refs.
    expect(reloaded.firstWhere((t) => t.id == 'u1').audioPath, 'ref-u1');
  });

  test('updateTurnAudioPath is false when the row is gone', () async {
    final repo = CallRepo(db, deleteAudio: (_) async {});
    expect(await repo.updateTurnAudioPath('nope', 'ref'), isFalse);
  });
}
