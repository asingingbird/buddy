import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late CallRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = CallRepo(db);
  });

  tearDown(() => db.close());

  List<CallTurn> sample() => [
    const CallTurn(
      id: 'u1',
      role: Role.user,
      text: 'I want to order coffee',
      reviewed: true,
      correction: 'I want to order a coffee',
      explanation: 'add "a"',
      grammarScore: 72,
      audioPath: '/tmp/u1.wav',
    ),
    const CallTurn(
      id: 'a1',
      role: Role.assistant,
      text: 'Great! What kind do you like?',
    ),
  ];

  test('save then load round-trips turns + fields', () async {
    await repo.saveSession(sessionId: 's1', language: 'en', turns: sample());

    final turns = await repo.loadTurns('s1');
    expect(turns.length, 2);
    final u = turns.first;
    expect(u.role, Role.user);
    expect(u.text, 'I want to order coffee');
    expect(u.correction, 'I want to order a coffee');
    expect(u.explanation, 'add "a"');
    expect(u.grammarScore, 72);
    expect(u.audioPath, '/tmp/u1.wav');
    expect(turns[1].role, Role.assistant);
  });

  test('listSessions returns the saved session, named by its topic', () async {
    // Only a CHOSEN topic titles a call at save time. Everything else waits
    // for the background titler, which is the only thing able to judge whether
    // a conversation is about anything yet — see call_session_title_test.dart.
    await repo.saveSession(
      sessionId: 's1',
      language: 'zh',
      turns: sample(),
      topic: 'Ordering coffee',
    );
    final sessions = await repo.listSessions();
    expect(sessions.length, 1);
    expect(sessions.first.id, 's1');
    expect(sessions.first.language, 'zh');
    expect(sessions.first.title, 'Ordering coffee');
  });

  test('re-saving replaces turns (snapshot semantics)', () async {
    await repo.saveSession(sessionId: 's1', language: 'en', turns: sample());
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [const CallTurn(id: 'u2', role: Role.user, text: 'only one now')],
    );
    final turns = await repo.loadTurns('s1');
    expect(turns.length, 1);
    expect(turns.first.text, 'only one now');
    // Still a single session (upsert, not duplicate).
    expect((await repo.listSessions()).length, 1);
  });

  test('streaming / empty turns are not persisted', () async {
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [
        const CallTurn(id: 'u1', role: Role.user, text: 'kept'),
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: '',
          streaming: true,
        ),
        const CallTurn(id: 'u2', role: Role.user, text: '   '),
      ],
    );
    final turns = await repo.loadTurns('s1');
    expect(turns.length, 1);
    expect(turns.first.text, 'kept');
  });

  test('cancelled flag survives the round-trip', () async {
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [
        const CallTurn(
          id: 'u1',
          role: Role.user,
          text: 'oops',
          cancelled: true,
        ),
        const CallTurn(id: 'u2', role: Role.user, text: 'redo'),
      ],
    );
    final turns = await repo.loadTurns('s1');
    expect(turns.firstWhere((t) => t.id == 'u1').cancelled, isTrue);
    expect(turns.firstWhere((t) => t.id == 'u2').cancelled, isFalse);
  });

  test('empty (all-uncommitted) session is a no-op', () async {
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: '',
          streaming: true,
        ),
      ],
    );
    expect((await repo.listSessions()), isEmpty);
  });

  test('deleteSession removes session + its turns', () async {
    await repo.saveSession(sessionId: 's1', language: 'en', turns: sample());
    await repo.deleteSession('s1');
    expect(await repo.listSessions(), isEmpty);
    expect(await repo.loadTurns('s1'), isEmpty);
  });

  test(
    're-saving without a new user turn keeps updatedAt (no reorder)',
    () async {
      await repo.saveSession(sessionId: 's1', language: 'en', turns: sample());
      final first = (await repo.listSessions()).single.updatedAt;

      // Simulate a browse / grammar-review re-save: same user turns, an assistant
      // turn edited in place. updatedAt must NOT move.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [
          sample().first,
          const CallTurn(
            id: 'a1',
            role: Role.assistant,
            text: 'Great! Reviewed text.',
          ),
        ],
      );
      expect((await repo.listSessions()).single.updatedAt, first);
    },
  );

  test('re-saving WITH a new user turn bumps updatedAt (reorder)', () async {
    await repo.saveSession(sessionId: 's1', language: 'en', turns: sample());
    final first = (await repo.listSessions()).single.updatedAt;

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [
        ...sample(),
        const CallTurn(id: 'u2', role: Role.user, text: 'and a croissant'),
      ],
    );
    expect((await repo.listSessions()).single.updatedAt, greaterThan(first));
  });

  group('review feedback survives a reload', () {
    // Reopening a session used to bring back the SCORES and nothing else: the
    // learner saw "Pronunciation 62" without the word that caused it, and a
    // turn that scored 100 opened to nothing at all. The feedback is the part
    // worth reviewing later.
    test('the pronunciation critique comes back whole', () async {
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [
          const CallTurn(
            id: 'u1',
            role: Role.user,
            text: 'I visit the museum',
            pronCritique: PronCritique(
              score: 82,
              level: CallLevel.beginner,
              words: [
                PronWordNote(
                  word: 'visit',
                  issue: PronIssue.unclear,
                  detail: 'The vowel was swallowed.',
                  how: '',
                  ipa: '/ˈvɪz.ɪt/',
                  soundHint: "IH as in 'sit'",
                  repeat: 'Visit the museum.',
                ),
              ],
              overall: 'Clear overall.',
            ),
          ),
        ],
      );

      final critique = (await repo.loadTurns('s1')).single.pronCritique!;
      final note = critique.words.single;
      expect(critique.score, 82);
      expect(critique.level, CallLevel.beginner);
      expect(note.repeat, 'Visit the museum.');

      expect(note.word, 'visit');
      expect(note.issue, PronIssue.unclear);
      expect(note.ipa, '/ˈvɪz.ɪt/');
      expect(note.soundHint, "IH as in 'sit'");
      expect(note.detail, 'The vowel was swallowed.');
    });

    test('a perfect turn keeps its alternatives, and stays reviewed', () async {
      // The case with no correction to fall back on: without the alternatives
      // this turn reloads as an empty, untappable chip.
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [
          const CallTurn(
            id: 'u1',
            role: Role.user,
            text: 'I want a coffee',
            reviewed: true,
            grammarScore: 100,
            grammarAlternatives: [
              GrammarAlternative(
                text: "I'd love a coffee.",
                note: 'Warmer, among friends.',
              ),
              GrammarAlternative(
                text: 'Could I get a coffee?',
                note: 'Ordering.',
              ),
            ],
          ),
        ],
      );

      final turn = (await repo.loadTurns('s1')).single;

      expect(
        turn.reviewed,
        isTrue,
        reason: 'a correct turn was still reviewed — its chip must survive',
      );
      expect(turn.grammarAlternatives.map((a) => a.text), [
        "I'd love a coffee.",
        'Could I get a coffee?',
      ]);
      expect(turn.grammarAlternatives.first.note, 'Warmer, among friends.');
    });

    test(
      'a bare OK review stays reviewed without fabricated feedback',
      () async {
        await repo.saveSession(
          sessionId: 's1',
          language: 'en',
          turns: [
            const CallTurn(
              id: 'u1',
              role: Role.user,
              text: 'Hello there',
              reviewed: true,
            ),
          ],
        );

        final turn = (await repo.loadTurns('s1')).single;

        expect(turn.reviewed, isTrue);
        expect(turn.grammarScore, isNull);
        expect(turn.correction, isNull);
        expect(turn.grammarAlternatives, isEmpty);
      },
    );

    test(
      'a turn with no feedback reloads cleanly, not as empty objects',
      () async {
        await repo.saveSession(
          sessionId: 's1',
          language: 'en',
          turns: [const CallTurn(id: 'u1', role: Role.user, text: 'hello')],
        );

        final turn = (await repo.loadTurns('s1')).single;

        expect(turn.pronCritique, isNull);
        expect(turn.grammarAlternatives, isEmpty);
      },
    );
  });
}
