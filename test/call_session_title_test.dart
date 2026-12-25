import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// A call has no prompt to take a title from.
///
/// Chat titles itself from the first thing the user typed, which is the reason
/// they opened it. A call opens with the OTHER side talking, and the first
/// thing a learner says back is "hi" — so titling from it filled History with
/// rows called "Hi" and "Hello, how are you", which distinguish nothing in the
/// one place a title has to.
void main() {
  late AppDatabase db;
  late CallRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = CallRepo(db);
  });
  tearDown(() => db.close());

  test(
    'History search folds non-ASCII titles and transcript identically',
    () async {
      await repo.saveSession(
        sessionId: 'unicode',
        language: 'fr',
        turns: [
          const CallTurn(id: 'u', role: Role.user, text: 'École à Paris'),
        ],
      );
      await repo.setTitle('unicode', 'Über Paris');
      for (final query in ['über', 'Über', 'école', 'École']) {
        expect((await repo.searchSessions(query)).single.id, 'unicode');
      }
      expect(await repo.searchSessions('%'), isEmpty);
    },
  );

  CallTurn user(String text, {String id = 'u1'}) =>
      CallTurn(id: id, role: Role.user, text: text);
  CallTurn assistant(String text, {String id = 'a1'}) =>
      CallTurn(id: id, role: Role.assistant, text: text);

  Future<String?> titleAfter(List<CallTurn> turns, {String? topic}) async {
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: turns,
      topic: topic,
    );
    final sessions = await repo.listSessions();
    return sessions.isEmpty ? null : sessions.single.title;
  }

  group('a chosen topic wins', () {
    test('the pill the learner tapped becomes the title', () async {
      // A tapped pill is the subject the learner DECLARED. Nothing inferred
      // from the transcript beats being told.
      expect(
        await titleAfter([
          assistant('Do you cook on a weeknight?'),
          user('hi'),
        ], topic: 'Cooking at home'),
        'Cooking at home',
      );
    });

    test('it holds even when the talk wanders off it', () async {
      // Deliberate: a title that moves under someone is worse than one that is
      // merely where they started. Chat does not retitle either.
      expect(
        await titleAfter([
          assistant('Do you cook on a weeknight?'),
          user('Actually I want to talk about my job interview tomorrow'),
        ], topic: 'Cooking at home'),
        'Cooking at home',
      );
    });
  });

  group('without a topic, nothing is written here', () {
    test('a greeting leaves the session untitled', () async {
      expect(await titleAfter([assistant('Hey there!'), user('hi')]), '');
    });

    test('even a turn full of substance waits for the model', () async {
      // Deliberate. Deciding here would mean recognising a greeting with a
      // pattern, and greetings are unbounded across languages and registers —
      // every one the pattern missed became a history row named after a hello.
      // The model runs moments later and is the only thing able to judge it.
      expect(
        await titleAfter([
          assistant('Hey there!'),
          user('I have been reading about the Roman aqueducts'),
        ]),
        '',
      );
    });
  });

  test('a long chosen topic is truncated', () async {
    const long =
        'How cities decide where to put their public transport lines '
        'and who ends up living near them';
    final title = await titleAfter([
      assistant('Hi!'),
      user('yes'),
    ], topic: long);
    expect(title!.length, lessThanOrEqualTo(62));
    // The cut lands after "lines ", and the ellipsis follows the last word
    // without a space.
    expect(title, endsWith('lines…'));
  });

  test('an existing title is never overwritten by a later save', () async {
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [assistant('Hi!'), user('yes')],
      topic: 'Vintage synthesisers',
    );
    // A later save with NO topic must not blank the name it already has.
    await repo.saveSession(
      sessionId: 's1',
      language: 'en',
      turns: [
        assistant('Hi!'),
        user('yes', id: 'u1'),
        assistant('Which one first?', id: 'a2'),
        user('Actually, let us talk about the weather instead', id: 'u2'),
      ],
    );

    final sessions = await repo.listSessions();
    expect(sessions.single.title, 'Vintage synthesisers');
  });

  group('the written title from the utility model', () {
    test('names a session that had nothing', () async {
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [
          assistant('Hi!'),
          user('I have been reading about the Roman aqueducts'),
        ],
      );
      expect((await repo.listSessions()).single.title, '');

      expect(await repo.setTitleIfUntitled('s1', 'Roman aqueducts'), isTrue);

      expect((await repo.listSessions()).single.title, 'Roman aqueducts');
    });

    test('never writes over a title the user typed meanwhile', () async {
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [assistant('Hi!'), user('Tell me about aqueducts')],
      );
      await repo.setTitle('s1', 'My Rome call');

      expect(await repo.setTitleIfUntitled('s1', 'Roman aqueducts'), isFalse);

      expect((await repo.listSessions()).single.title, 'My Rome call');
    });

    test('an empty or blank title is ignored', () async {
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [assistant('Hi!'), user('yes')],
        topic: 'Garden fences',
      );

      await repo.setTitle('s1', '   ');

      expect(
        (await repo.listSessions()).single.title,
        'Garden fences',
        reason: 'a blank rename must not blank the name',
      );
    });

    test('a pathologically long title is capped', () async {
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [assistant('Hi!'), user('yes')],
      );

      await repo.setTitle('s1', 'A ludicrously long headline ' * 10);

      final title = (await repo.listSessions()).single.title;
      expect(title.length, lessThanOrEqualTo(62));
      expect(title, endsWith('A lu…'));
    });
  });
}
