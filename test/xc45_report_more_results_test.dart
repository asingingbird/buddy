import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Report and Hide on more of what a model writes (XC-45.14, owner,
/// 2026-11-10, B): Lookup's Sentence of the day and Forms & synonyms, and
/// Call's pronunciation and grammar feedback, each with the result dialog
/// Scribe and Lookup use, the model that wrote it and a Hide of its own,
/// saved. Topic pills, tips and Saved words' Forms & synonyms have no flag.
///
/// Seeded through what is stored (JSON), so the file runs on the code before
/// the change and fails there on what is shown.

const reportBody =
    "Buddy's developer, asingingbird, neither creates nor receives what models "
    'return, so reports go to the provider.';

/// The result dialog's first paragraph for a result [model] on OpenAI wrote.
String resultBody(String model) =>
    'This result was written by $model on OpenAI, a provider you added. '
    '$reportBody Hiding removes the result from view on this device.';

const hiddenLine = 'You hid this result on this device.';

/// A real, attributed line, long enough for the sentence card to take it.
const quote =
    'It is not the critic who counts, not the man who points out how the '
    'strong man stumbles.';

const sentenceReply =
    '{"en":"$quote","zh":"荣誉不属于批评者。","author":"Theodore Roosevelt",'
    '"source":"Citizenship in a Republic"}';

const enrichmentReply =
    '{"forms":[{"word":"assume","labelEn":"verb","labelZh":"动词",'
    '"noteEn":"the verb behind it","noteZh":"对应的动词"}],'
    '"synonyms":[{"word":"premise","labelEn":"noun","labelZh":"名词",'
    '"noteEn":"what an argument rests on","noteZh":"论证的基础"}]}';

String promptOf(ChatTurnRequest request) => request.messages
    .expand((message) => message.parts)
    .whereType<TextPart>()
    .map((part) => part.text)
    .join('\n');

/// Waits in real time for [outcome] while pumping [tester]'s frames.
Future<void> waitFor(WidgetTester tester, bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(outcome(), isTrue);
}

/// Lets database work started in the test's fake zone, on a database opened
/// in the real one, finish: the two zones take turns.
Future<void> settleWrites(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
}

/// Answers Lookup's sentence of the day and its Forms & synonyms.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(request);
    yield TextDelta(
      promptOf(request).contains('"forms"') ? enrichmentReply : sentenceReply,
    );
    yield const StreamDone(FinishReason.stop);
  }
}

/// Finds every word, with one meaning and no Forms & synonyms.
class _Dictionary extends YoudaoDictionaryService {
  _Dictionary() : super(Dio());
  int lookups = 0;

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async {
    lookups++;
    return YoudaoEntry(
      word: word,
      direction: DictDirection.en2zh,
      definitions: const ['n. 假设'],
    );
  }
}

/// Forms & synonyms of "assumption" as stored, GPT-4.1's, hidden.
Map<String, dynamic> hiddenBlock() => {
  ...jsonDecode(enrichmentReply) as Map<String, dynamic>,
  'modelRef': 'p1/m1',
  'hidden': true,
};

void main() {
  group('Lookup', () {
    late AppDatabase db;
    late _Llm llm;
    late _Dictionary dictionary;
    ProviderContainer open() {
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
          youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm();
      dictionary = _Dictionary();
    });
    tearDown(() => db.close());

    /// OpenAI's GPT-4.1 as Lookup's model.
    Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'OpenAI',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com',
          keyRef: 'k1',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-4.1',
          displayName: 'GPT-4.1',
        ),
      );
      await SettingsRepo(db).setString('dictionary.model', 'p1/m1');
    });

    /// [home] under a fresh container on the same database (a restart), once
    /// Lookup's model has been read back.
    Future<ProviderContainer> show(WidgetTester tester, Widget home) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const SizedBox.shrink());
      final c = open();
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        for (
          var i = 0;
          i < 100 && c.read(dictionaryModelProvider) == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpWidget(l10nProviderHost(c, home));
      return c;
    }

    Future<void> reportAndHide(WidgetTester tester, String model) async {
      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();
      expect(find.text('Report this result'), findsOneWidget);
      expect(find.text(resultBody(model)), findsOneWidget);
      await tester.tap(find.text('Hide result'));
      await settleWrites(tester);
      await tester.pumpAndSettle();
    }

    Future<Map<String, dynamic>> storedSentence(WidgetTester tester) async {
      final raw = await tester.runAsync(
        () => SettingsRepo(db).getString('dictionary.dailySentence'),
      );
      return (jsonDecode(raw!) as Map<String, dynamic>)['sentence']
          as Map<String, dynamic>;
    }

    testWidgets('XC-45.14 Sentence of the day has Report naming the model '
        'that wrote it; Hide hides it, also after a restart, and Show '
        'brings it back', (tester) async {
      await seed(tester);
      await show(tester, const DictionaryScreen());
      final line = find.text(quote);
      await waitFor(tester, () => line.evaluate().isNotEmpty);
      await tester.pumpAndSettle();

      await reportAndHide(tester, 'GPT-4.1');
      expect(line, findsNothing);
      expect(find.text(hiddenLine), findsOneWidget);
      var stored = await storedSentence(tester);
      expect(stored['modelRef'], 'p1/m1');
      expect(stored['hidden'], isTrue);

      final asked = llm.requests.length;
      await show(tester, const DictionaryScreen());
      await waitFor(tester, () => find.text(hiddenLine).evaluate().isNotEmpty);
      expect(line, findsNothing);
      expect(llm.requests, hasLength(asked), reason: "today's line is kept");

      await tester.tap(find.text('Show'));
      await settleWrites(tester);
      await tester.pumpAndSettle();
      expect(line, findsOneWidget);
      expect(findTooltip('Report'), findsOneWidget);
      stored = await storedSentence(tester);
      expect(stored['hidden'], isNull);
    });

    testWidgets('XC-45.14 Forms & synonyms has Report naming the model that '
        'wrote it; Hide hides the block in Lookup, in the cache and on the '
        'starred word, also after a restart', (tester) async {
      await seed(tester);
      await tester.runAsync(
        () => SavedWordsRepo(db).add('assumption', 'en2zh'),
      );

      /// Lookup, a restart each time, once it shows "assumption" with its
      /// Forms & synonyms, unfolded.
      Future<void> lookUp() async {
        final c = await show(tester, const DictionaryScreen());
        await tester.runAsync(
          () => c
              .read(dictionaryControllerProvider.notifier)
              .lookup('assumption'),
        );
        await waitFor(
          tester,
          () => c.read(dictionaryControllerProvider).entry?.enrichment != null,
        );
        await settleWrites(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Forms & synonyms'));
        await tester.pumpAndSettle();
      }

      await lookUp();
      final synonym = find.text('premise');
      expect(synonym, findsOneWidget);

      await reportAndHide(tester, 'GPT-4.1');
      expect(synonym, findsNothing);
      expect(find.text(hiddenLine), findsOneWidget);
      final saved = await tester.runAsync(() => SavedWordsRepo(db).all());
      final block = jsonDecode(saved!.single.enrichment!) as Map;
      expect([block['modelRef'], block['hidden']], ['p1/m1', true]);
      final cached = await tester.runAsync(
        () => SettingsRepo(db).getString('dict.cache.v1.en2zh:assumption'),
      );
      expect(
        ((jsonDecode(cached!) as Map)['entry'] as Map)['enrichment']['hidden'],
        isTrue,
      );

      final asked = llm.requests.length;
      await lookUp();
      expect(find.text(hiddenLine), findsOneWidget);
      expect(synonym, findsNothing);
      expect(llm.requests, hasLength(asked), reason: 'the cached block');

      await tester.tap(find.text('Show'));
      await settleWrites(tester);
      await tester.pumpAndSettle();
      expect(synonym, findsOneWidget);
      expect(findTooltip('Report'), findsOneWidget);
    });

    testWidgets('XC-45.14 Saved words shows Forms & synonyms without Report; '
        'a block hidden in Lookup is hidden there, and Show there shows it '
        'in Lookup too', (tester) async {
      await seed(tester);
      const entry = YoudaoEntry(
        word: 'assumption',
        direction: DictDirection.en2zh,
        definitions: ['n. 假设'],
      );
      await tester.runAsync(() async {
        await SettingsRepo(db).setBool('dictionary.savedWords.cardView', true);
        await SavedWordsRepo(db).upsert(
          SavedWord(
            'assumption',
            'en2zh',
            DateTime(2026, 11, 10),
            enrichment: jsonEncode(hiddenBlock()),
          ),
        );
        await SettingsRepo(db).setString(
          'dict.cache.v1.en2zh:assumption',
          jsonEncode({
            '_at': DateTime.now().millisecondsSinceEpoch,
            'entry': {...entry.toJson(), 'enrichment': hiddenBlock()},
          }),
        );
      });
      final c = await show(tester, const SavedWordsScreen());
      await tester.runAsync(
        () =>
            c.read(dictionaryControllerProvider.notifier).lookup('assumption'),
      );
      Object? lookupHidden() => c
          .read(dictionaryControllerProvider)
          .entry
          ?.enrichment
          ?.toJson()['hidden'];
      expect(lookupHidden(), isTrue);

      await waitFor(
        tester,
        () => find.text('Forms & synonyms').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pumpAndSettle();
      expect(find.text(hiddenLine), findsOneWidget);
      expect(find.text('premise'), findsNothing);
      expect(findTooltip('Report'), findsNothing);

      await tester.tap(find.text('Show'));
      await settleWrites(tester);
      await tester.pumpAndSettle();
      expect(find.text('premise'), findsOneWidget);
      expect(findTooltip('Report'), findsNothing);
      expect(lookupHidden(), isNull);
      final saved = await tester.runAsync(() => SavedWordsRepo(db).all());
      expect((jsonDecode(saved!.single.enrichment!) as Map)['hidden'], isNull);
    });
  });

  group('Call', () {
    late CallHarness h;
    setUp(() => h = CallHarness());

    test('XC-45.14 grammar feedback records the grammar model that wrote it, '
        "not the tutor's", () async {
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(SttFinal('My first question'));
      final repo = h.container.read(callRepoProvider);
      List<CallTurnRow> rows = const [];
      bool checked(CallTurnRow r) =>
          r.role == 'user' &&
          (jsonDecode(r.grammarAlternatives ?? '{}') as Map)['reviewed'] ==
              true;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!rows.any(checked) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final id = h.ctl.currentSessionId;
        if (id != null) rows = await repo.turnRowsFor(id);
      }
      final grammar =
          jsonDecode(rows.singleWhere(checked).grammarAlternatives!) as Map;
      expect(grammar['modelRef'], 'test/grammar');
      expect(
        rows.singleWhere((r) => r.content == 'A useful reply.').modelRef,
        'test/reply',
      );
    });

    const said = 'Yesterday I go to the museum with my friend';
    const fix = 'Yesterday I went to the museum with my friend.';
    const verdict = 'Clear overall, with a steady rhythm.';

    /// Call c1, saved: the learner's turn u1 with grammar feedback GPT-4.1
    /// mini wrote and a pronunciation critique GPT-4o Audio wrote (their
    /// JSON as stored), then the tutor's line a1. Opened on the Call screen.
    Future<void> showSavedCall(WidgetTester tester) async {
      addTearDown(
        () => tester.runAsync(() async {
          h.container.dispose();
          await h.speech.events.close();
          await h.db.close();
        }),
      );
      await tester.runAsync(() async {
        final providers = ProviderRepo(h.db);
        await providers.upsertProvider(
          const ent.Provider(
            id: 'test',
            name: 'OpenAI',
            kind: ProviderKind.openai,
            baseUrl: 'https://api.openai.com',
            keyRef: 'k1',
          ),
        );
        for (final (id, name) in [
          ('reply', 'GPT-4.1'),
          ('grammar', 'GPT-4.1 mini'),
          ('pron', 'GPT-4o Audio'),
        ]) {
          await providers.upsertModel(
            ent.Model(
              id: id,
              providerId: 'test',
              apiName: id,
              displayName: name,
            ),
          );
        }
        final repo = CallRepo(h.db);
        await repo.saveSession(
          sessionId: 'c1',
          language: 'en',
          turns: const [
            CallTurn(id: 'u1', role: Role.user, text: said),
            CallTurn(
              id: 'a1',
              role: Role.assistant,
              text: 'Which museum was it?',
              modelRef: 'test/reply',
            ),
          ],
        );
        final row = (await repo.turnRowsFor(
          'c1',
        )).singleWhere((r) => r.id == 'u1');
        await repo.upsertTurnRow(
          CallTurnRow(
            id: row.id,
            sessionId: row.sessionId,
            role: row.role,
            content: row.content,
            cancelled: false,
            seq: row.seq,
            createdAt: row.createdAt,
            grammarScore: 72,
            correction: fix,
            explanation: 'Use the past tense for yesterday.',
            grammarAlternatives: jsonEncode({
              'attempts': 1,
              'failed': false,
              'reviewed': true,
              'error': null,
              'alternatives': const <Object>[],
              'modelRef': 'test/grammar',
            }),
            pronCritique: jsonEncode({
              'words': const <Object>[],
              'overall': verdict,
              'score': 80,
              'level': 'beginner',
              'modelRef': 'test/pron',
            }),
          ),
        );
        await h.container.read(providersControllerProvider.future);
        await h.ctl.loadSession('c1');
      });
      await tester.binding.setSurfaceSize(const Size(600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(h.container, const CallScreen()),
      );
      await tester.pump();
    }

    /// Leaving saves the call; that save lands here, pass or fail.
    Future<void> leaveCallScreen(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      bool saving() =>
          ActivityRegistry.instance.running.contains(Activity.call);
      for (var i = 0; i < 20 && saving(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Finder learner(Finder f) => find.descendant(
      of: find.byWidgetPredicate((w) => w is CallBubble && w.turn.id == 'u1'),
      matching: f,
    );

    /// Report in the learner's open panel: the result dialog names [model];
    /// Hide result.
    Future<void> reportAndHide(WidgetTester tester, String model) async {
      await tester.tap(learner(findTooltip('Report')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Report this result'), findsOneWidget);
      expect(find.text(resultBody(model)), findsOneWidget);
      await tester.tap(find.text('Hide result'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    /// u1's stored feedback: its pronunciation critique and grammar state.
    Future<(Map<String, dynamic>, Map<String, dynamic>)> stored(
      WidgetTester tester,
    ) async {
      final rows = await tester.runAsync(
        () => CallRepo(h.db).turnRowsFor('c1'),
      );
      final row = rows!.singleWhere((r) => r.id == 'u1');
      return (
        jsonDecode(row.pronCritique!) as Map<String, dynamic>,
        jsonDecode(row.grammarAlternatives!) as Map<String, dynamic>,
      );
    }

    testWidgets("XC-45.14 Call's grammar and pronunciation feedback each have "
        'Report naming the model that wrote it, and a Hide of its own, saved; '
        'Show brings each back', (tester) async {
      await showSavedCall(tester);
      try {
        final hidden = learner(find.text(hiddenLine));
        await tester.tap(learner(find.text('Grammar')));
        await tester.pump();
        expect(learner(find.text(fix)), findsOneWidget);
        await reportAndHide(tester, 'GPT-4.1 mini');
        expect(learner(find.text(fix)), findsNothing);
        expect(hidden, findsOneWidget);
        expect(learner(find.text('72')), findsOneWidget, reason: 'the chip');

        await tester.tap(learner(find.text('Pronunciation')));
        await tester.pump();
        expect(learner(find.text(verdict)), findsOneWidget);
        await reportAndHide(tester, 'GPT-4o Audio');
        expect(learner(find.text(verdict)), findsNothing);
        expect(hidden, findsNWidgets(2));
        await settleWrites(tester);
        var (pron, grammar) = await stored(tester);
        expect([pron['hidden'], pron['modelRef']], [true, 'test/pron']);
        expect(
          [grammar['hidden'], grammar['modelRef']],
          [true, 'test/grammar'],
        );

        // As a call reopened from History shows it.
        final reopened = await tester.runAsync(
          () => CallRepo(h.db).loadTurns('c1'),
        );
        await tester.pumpWidget(
          l10nProviderHost(
            h.container,
            SingleChildScrollView(
              child: CallBubble(
                turn: reopened!.singleWhere((t) => t.id == 'u1'),
              ),
            ),
            scaffold: true,
          ),
        );
        await tester.tap(learner(find.text('Grammar')));
        await tester.tap(learner(find.text('Pronunciation')));
        await tester.pump();
        expect(hidden, findsNWidgets(2));
        expect(learner(find.text(fix)), findsNothing);
        expect(learner(find.text(verdict)), findsNothing);

        await tester.pumpWidget(
          l10nProviderHost(h.container, const CallScreen()),
        );
        await tester.pump();
        await tester.tap(learner(find.text('Grammar')));
        await tester.pump();
        await tester.tap(learner(find.text('Show')));
        await tester.pump();
        expect(learner(find.text(fix)), findsOneWidget);
        await settleWrites(tester);
        (pron, grammar) = await stored(tester);
        expect([pron['hidden'], grammar['hidden']], [true, isNull]);
      } finally {
        await leaveCallScreen(tester);
      }
    });

    // Topic pills and tips stay without a flag (the owner's B); the tutor
    // line beside them keeps its own. Shown from a fixed call state, since a
    // call never shows the pills and the tips at once.
    for (final (shown, state) in [
      (
        'the topic pills',
        const CallState(
          phase: CallPhase.listening,
          topics: [
            CallTopic(label: 'Cooking', opener: 'Do you cook on weeknights?'),
          ],
          turns: [tutorLine],
        ),
      ),
      (
        'the tips',
        const CallState(
          phase: CallPhase.listening,
          turns: [tutorLine],
          hints: ['Say what you cooked', 'Ask about a recipe'],
        ),
      ),
    ]) {
      testWidgets('XC-45.14 $shown have no Report; only the tutor line does', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final speech = TestSpeech(db);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechServiceProvider.overrideWithValue(speech),
            callProvider.overrideWith(() => _FixedCall(state)),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await speech.events.close();
          await db.close();
        });
        await tester.binding.setSurfaceSize(const Size(600, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, const CallScreen()),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pump();

        expect(
          find.textContaining(
            state.topics.isEmpty ? 'Say what you cooked' : 'Cooking',
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is CallBubble && w.turn.id == tutorLine.id,
            ),
            matching: findTooltip('Report'),
          ),
          findsOneWidget,
        );
        expect(findTooltip('Report'), findsOneWidget);
      });
    }
  });
}

const tutorLine = CallTurn(
  id: 'a1',
  role: Role.assistant,
  text: 'What did you cook last night?',
  modelRef: 'test/reply',
);

/// A call that shows [initial] and stays there: the screen starts, resumes
/// and pauses nothing.
class _FixedCall extends CallController {
  _FixedCall(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;
  @override
  void pause({bool hidden = false}) {}
  @override
  void mute() {}
  @override
  void unmute() {}
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  void resume() {}
}
