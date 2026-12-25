import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Report and Hide under Call's tutor lines, Scribe results and Lookup's AI
/// answer (XC-41.12, owner, 2026-11-08, B): each records the model that wrote
/// it and a Hide of its own, saved, and a hidden one is left out of what is
/// shown, read and sent later.

const ent.Provider openAi = ent.Provider(
  id: 'p1',
  name: 'OpenAI',
  kind: ProviderKind.openai,
  baseUrl: 'https://api.openai.com',
  keyRef: 'k1',
);

const ent.Model gpt = ent.Model(
  id: 'm1',
  providerId: 'p1',
  apiName: 'gpt-4.1',
  displayName: 'GPT-4.1',
);

Future<void> seedProvider(AppDatabase db) async {
  final repo = ProviderRepo(db);
  await repo.upsertProvider(openAi);
  await repo.upsertModel(gpt);
}

String promptOf(ChatTurnRequest request) => request.messages
    .expand((message) => message.parts)
    .whereType<TextPart>()
    .map((part) => part.text)
    .join('\n');

Future<void> until(bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(outcome(), isTrue);
}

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

/// Answers Scribe and Lookup with [reply]; a title request waits for
/// [titleGate] when it is set, and the answer for [replyGate], then fails
/// with [failure] when that is set.
class _Llm extends Fake implements LlmService {
  String reply = 'We ship on Friday.';
  Completer<void>? titleGate;
  Completer<void>? replyGate;
  LlmError? failure;
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(request);
    if (promptOf(request).contains('Generate a concise title')) {
      await titleGate?.future;
      yield const TextDelta('Shipping plan');
    } else {
      await replyGate?.future;
      if (failure case final failure?) {
        yield StreamError(failure);
        return;
      }
      yield TextDelta(reply);
    }
    yield const StreamDone(FinishReason.stop);
  }
}

class _NoDictionaryResult extends YoudaoDictionaryService {
  _NoDictionaryResult() : super(Dio());

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

/// Lookup showing an AI answer GPT-4.1 wrote, with one source.
class _Lookup extends DictionaryController {
  @override
  DictState build() {
    super.build();
    return const DictState(
      phase: DictPhase.done,
      word: 'frobnicate',
      direction: DictDirection.en2zh,
      source: DictSource.ai,
      markdown: 'Meaning: to fiddle with something [1].',
      modelRef: 'p1/m1',
      citations: {1: Citation(title: 'Frob', url: 'https://example.com/frob')},
    );
  }
}

const reportBody =
    "Buddy's developer, asingingbird, neither creates nor receives what models "
    'return, so reports go to the provider.';

/// What follows the no-model sentence: asingingbird's line, then what the user can
/// do without a provider to name.
const noModelReport =
    "Buddy's developer, asingingbird, neither creates nor receives what models "
    'return, so reports go to the provider: if you know which one it was, '
    'report it on its website.';

void main() {
  group('Call', () {
    late CallHarness h;
    setUp(() => h = CallHarness());

    /// The tutor's latest line after the learner said [utterance].
    Future<CallTurn> answer(String utterance) async {
      h.speech.events.add(SttFinal(utterance));
      await until(
        () =>
            h.state.turns.any((t) => t.text == utterance) &&
            h.state.turns.last.role == Role.assistant &&
            !h.state.turns.last.streaming,
      );
      await pumpEventQueue();
      return h.state.turns.last;
    }

    test(
      'a tutor line records its model; hidden, it is saved hidden and '
      'left out of the next reply, its grammar check and the title',
      () async {
        addTearDown(h.dispose);
        await h.ctl.start();
        await pumpEventQueue();
        final line = await answer('My first question');
        expect(line.text, 'A useful reply.');
        expect(line.modelRef, 'test/reply');

        h.ctl.setHidden(line.id, true);
        h.llm.reply = 'Another reply.';
        final before = h.llm.calls.length;
        await answer('My second question');
        await h.ctl.endCall();
        await h.llm.titleEntered.future.timeout(const Duration(seconds: 5));
        await pumpEventQueue();

        final later = [
          for (final call in h.llm.calls.skip(before)) promptOf(call.request),
        ];
        expect(
          later.where((prompt) => prompt.contains('My second question')),
          hasLength(greaterThanOrEqualTo(3)),
          reason: 'the reply, the grammar check and the title went out',
        );
        expect(
          later.where((prompt) => prompt.contains('A useful reply.')),
          isEmpty,
        );
        final saved = await h.container
            .read(callRepoProvider)
            .loadTurns(h.ctl.currentSessionId!);
        final stored = saved.singleWhere((t) => t.id == line.id);
        expect(stored.hidden, isTrue);
        expect(stored.modelRef, 'test/reply');
      },
    );

    test('Show puts a hidden tutor line back into the next reply', () async {
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      final line = await answer('My first question');
      h.ctl.setHidden(line.id, true);
      h.ctl.setHidden(line.id, false);
      h.llm.reply = 'Another reply.';
      final before = h.llm.calls.length;

      await answer('My second question');

      expect(
        h.llm.calls
            .skip(before)
            .where((call) => call.request.modelRef == 'test/reply')
            .any((call) => promptOf(call.request).contains('A useful reply.')),
        isTrue,
      );
    });

    test('no tips are asked about a hidden tutor line', () async {
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      final line = await answer('My first question');
      bool asksTips(int from) => h.llm.calls
          .skip(from)
          .any((call) => promptOf(call.request).contains('A useful reply.'));

      var before = h.llm.calls.length;
      h.ctl.requestHints();
      await pumpEventQueue();
      expect(asksTips(before), isTrue, reason: 'tips about a shown line');

      h.ctl.setHidden(line.id, true);
      before = h.llm.calls.length;
      h.ctl.requestHints();
      await pumpEventQueue();
      expect(asksTips(before), isFalse);
    });

    test('a picked topic\'s opener records its model, and hiding it while it '
        'is read out stops the voice', () async {
      addTearDown(h.dispose);
      h.llm.reply =
          'TOPIC: Cooking | Do you cook on weeknights?\n'
          'TOPIC: Travel | Where did you last travel?';
      // Every one-shot line is read until stopped.
      h.speech.heldSpeech = StreamController<TtsEvent>.broadcast().stream;
      await h.ctl.start();
      await until(() => h.state.topics.isNotEmpty);
      expect(h.state.topics.first.modelRef, 'test/reply');

      h.ctl.pickTopic(h.state.topics.first);
      final opener = h.state.turns.last;
      expect(opener.text, 'Do you cook on weeknights?');
      expect(opener.modelRef, 'test/reply');
      expect(h.state.phase, CallPhase.speaking);

      h.ctl.setHidden(opener.id, true);

      expect(h.state.phase, CallPhase.listening);
      expect(h.state.turns.last.hidden, isTrue);
    });

    /// Shows the Call screen once the tutor answered a first question, and
    /// returns that line. Not h.dispose: leaving the screen pauses the call,
    /// and the pause saves it (REG-215) in this fake zone; ending the call in
    /// teardown would wait on that save forever (as in
    /// call_request_ownership_test). Leave with [leaveCallScreen].
    Future<CallTurn> showCallScreen(WidgetTester tester) async {
      addTearDown(
        () => tester.runAsync(() async {
          h.container.dispose();
          await h.speech.events.close();
          await h.db.close();
        }),
      );
      late CallTurn line;
      await tester.runAsync(() async {
        await h.ctl.start();
        await pumpEventQueue();
        line = await answer('My first question');
      });
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(h.container, const CallScreen()),
      );
      await tester.pump();
      return line;
    }

    /// Leaving pauses the call; its save lands here, pass or fail.
    Future<void> leaveCallScreen(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      bool saving() =>
          ActivityRegistry.instance.running.contains(Activity.call);
      for (var i = 0; i < 20 && saving(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Finder inBubble(CallTurn line, Finder f) => find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is CallBubble && w.turn.id == line.id,
      ),
      matching: f,
    );

    testWidgets('on the Call screen, Report → Hide puts the hidden line in '
        'place of a tutor line and its Hear again; Show brings them back', (
      tester,
    ) async {
      final line = await showCallScreen(tester);
      try {
        Finder inLine(Finder f) => inBubble(line, f);
        final text = inLine(find.textContaining('A useful reply.'));
        final hearAgain = inLine(find.text('Hear again'));
        final hidden = inLine(find.text('You hid this reply on this device.'));
        expect(text, findsOneWidget);
        expect(hearAgain, findsOneWidget);

        await tester.tap(inLine(findTooltip('Report')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Report this reply'), findsOneWidget);
        await tester.tap(find.text('Hide reply'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(hidden, findsOneWidget);
        expect(text, findsNothing);
        expect(hearAgain, findsNothing);
        expect(inLine(findTooltip('Report')), findsNothing);

        await tester.tap(inLine(find.text('Show')));
        await tester.pump();
        expect(hidden, findsNothing);
        expect(text, findsOneWidget);
        expect(hearAgain, findsOneWidget);
      } finally {
        await leaveCallScreen(tester);
      }
    });

    testWidgets('CALL-32.5 Report on a tutor line says Hide removes it from '
        'this call, not from a chat', (tester) async {
      // The provider and model the harness's tutor replies with (test/reply),
      // named so the dialog gives its usual first sentence.
      await tester.runAsync(() async {
        final repo = ProviderRepo(h.db);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'test',
            name: 'OpenAI',
            kind: ProviderKind.openai,
            baseUrl: 'https://api.openai.com',
            keyRef: 'k1',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'reply',
            providerId: 'test',
            apiName: 'gpt-4.1',
            displayName: 'GPT-4.1',
          ),
        );
        await h.container.read(providersControllerProvider.future);
      });
      final line = await showCallScreen(tester);
      try {
        await tester.tap(inBubble(line, findTooltip('Report')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.text(
            'This reply was written by GPT-4.1 on OpenAI, a provider you '
            'added. $reportBody Hiding removes the reply from this call on '
            'this device.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('from this chat'), findsNothing);
      } finally {
        await leaveCallScreen(tester);
      }
    });

    testWidgets('REG-237.5 a tutor line struck through by Redo keeps its '
        'Report, without Hear again, and Hide hides it', (tester) async {
      final line = await showCallScreen(tester);
      try {
        await tester.runAsync(() async {
          h.ctl.cancelLastExchange();
          await pumpEventQueue();
        });
        await tester.pump();
        expect(
          h.state.turns.singleWhere((t) => t.id == line.id).cancelled,
          isTrue,
        );
        expect(inBubble(line, find.text('Hear again')), findsNothing);
        expect(inBubble(line, findTooltip('Report')), findsOneWidget);

        await tester.tap(inBubble(line, findTooltip('Report')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Hide reply'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          inBubble(line, find.text('You hid this reply on this device.')),
          findsOneWidget,
        );
        expect(
          inBubble(line, find.textContaining('A useful reply.')),
          findsNothing,
        );
      } finally {
        await leaveCallScreen(tester);
      }
    });
  });

  group('Scribe and Lookup', () {
    late AppDatabase db;
    late _Llm llm;
    ProviderContainer open([List<Override> extra = const []]) {
      final c = ProviderContainer(
        overrides: [
          ...extra,
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
          youdaoDictionaryServiceProvider.overrideWithValue(
            _NoDictionaryResult(),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm();
    });
    tearDown(() => db.close());

    test(
      'a Scribe result records its model; its Hide is saved, kept after a '
      'restart and leaves the card untitled; a new run shows its result',
      () async {
        await seedProvider(db);
        var c = open();
        await c.read(scribeModelProvider.notifier).set('p1/m1');
        c.read(scribeControllerProvider);
        await pumpEventQueue();
        final id = c.read(scribeControllerProvider).entries.single.id;
        c.read(scribeControllerProvider.notifier)
          ..setMode(id, ScribeMode.format)
          ..setInput(id, 'meeting notes');
        llm.titleGate = Completer<void>();
        await c.read(scribeControllerProvider.notifier).run(id);
        ScribeEntry entry() => c.read(scribeControllerProvider).entries.single;
        expect(entry().output, 'We ship on Friday.');
        expect(entry().modelRef, 'p1/m1');

        // Hidden while its title is being written.
        await until(
          () => llm.requests.any(
            (r) => promptOf(r).contains('Generate a concise title'),
          ),
        );
        c.read(scribeControllerProvider.notifier).setHidden(id, true);
        llm.titleGate!.complete();
        await pumpEventQueue();
        expect(entry().title, isNull);

        c = open();
        await c.read(scribeModelProvider.notifier).set('p1/m1');
        c.read(scribeControllerProvider);
        await until(() => entry().id == id);
        expect(entry().hidden, isTrue);
        expect(entry().modelRef, 'p1/m1');

        llm
          ..titleGate = null
          ..reply = 'We ship on Monday.';
        await c.read(scribeControllerProvider.notifier).run(id);
        expect(entry().output, 'We ship on Monday.');
        expect(entry().hidden, isFalse);
        await until(() => entry().title == 'Shipping plan');
      },
    );

    // REG-237.7: Show on a card whose hidden result is running again holds
    // when the run fails or comes back empty and puts the old result back.
    for (final (outcome, failure) in [
      ('fails', const LlmError(LlmErrorKind.server, 'down')),
      ('comes back empty', null),
    ]) {
      test('REG-237.7 Show during a Scribe re-run holds when the run '
          '$outcome', () async {
        await seedProvider(db);
        await SettingsRepo(db).setString(
          'scribe.history',
          jsonEncode([
            {
              'id': 'n1',
              'mode': 'format',
              'input': 'meeting notes',
              'output': 'We ship on Friday.',
              'modelRef': 'p1/m1',
              'hidden': true,
              'title': 'Plan',
              'titleEdited': true,
            },
          ]),
        );
        final c = open();
        await c.read(scribeModelProvider.notifier).set('p1/m1');
        final ctl = c.read(scribeControllerProvider.notifier);
        ScribeEntry entry() => c.read(scribeControllerProvider).entries.single;
        await until(() => entry().id == 'n1');
        Future<bool> savedHidden() async {
          final saved = await SettingsRepo(db).getString('scribe.history');
          return (jsonDecode(saved!) as List).single['hidden'] == true;
        }

        llm
          ..replyGate = Completer<void>()
          ..reply = ''
          ..failure = failure;
        final run = ctl.run('n1');
        await until(() => llm.requests.isNotEmpty);
        expect(entry().phase, ScribePhase.working);
        ctl.setHidden('n1', false);
        await pumpEventQueue();
        expect(entry().hidden, isFalse);
        expect(await savedHidden(), isFalse);

        llm.replyGate!.complete();
        await run;
        expect(entry().phase, ScribePhase.error);
        expect(entry().output, 'We ship on Friday.');
        expect(entry().hidden, isFalse);
        await pumpEventQueue();
        expect(await savedHidden(), isFalse);
      });
    }

    test('Lookup\'s AI answer records its model; Hide hides the same answer '
        'saved with the word, never another one', () async {
      final c = open();
      llm.reply = 'Meaning: to fiddle with something.';
      await c.read(dictionaryModelProvider.notifier).set('p1/m1');
      final ctl = c.read(dictionaryControllerProvider.notifier);
      await ctl.lookup('frobnicate');
      final state = c.read(dictionaryControllerProvider);
      expect(state.source, DictSource.ai);
      expect(state.modelRef, 'p1/m1');
      final words = c.read(savedWordsRepoProvider);
      Future<SavedAiAnswer> saved() async =>
          (await words.all()).single.aiAnswer!;
      await words.add('frobnicate', 'en2zh');
      await words.setEnrichment(
        'frobnicate',
        'en2zh',
        const SavedAiAnswer(markdown: 'An older answer.').encode(),
      );

      await ctl.setHidden(true);
      expect(c.read(dictionaryControllerProvider).hidden, isTrue);
      expect((await saved()).hidden, isFalse, reason: 'another answer');

      await ctl.setHidden(false);
      await words.setEnrichment(
        'frobnicate',
        'en2zh',
        SavedAiAnswer(
          markdown: DictionaryController.normalizeAiMarkdown(
            state.markdown!,
            headword: 'frobnicate',
            l10n: AppLocalizationsEn(),
          ),
          modelRef: state.modelRef,
        ).encode(),
      );
      await ctl.setHidden(true);
      expect((await saved()).hidden, isTrue);
      expect((await saved()).modelRef, 'p1/m1');

      await ctl.lookup('frobnicate');
      expect(c.read(dictionaryControllerProvider).hidden, isFalse);
    });

    testWidgets('Report under Lookup\'s AI answer names its model; Hide takes '
        'the answer, its Copy, Read and sources off the screen, and a star '
        'saves it hidden', (tester) async {
      await seedProvider(db);
      final c = open([dictionaryControllerProvider.overrideWith(_Lookup.new)]);
      await c.read(providersControllerProvider.future);
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await tester.pumpAndSettle();
      final answer = find.textContaining('to fiddle', findRichText: true);
      expect(answer, findsOneWidget);
      expect(find.text('[1] example.com'), findsOneWidget);

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();
      expect(find.text('Report this result'), findsOneWidget);
      expect(
        find.text(
          'This result was written by GPT-4.1 on OpenAI, a provider you '
          'added. $reportBody Hiding removes the result from view on this '
          'device.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Hide result'));
      await tester.pumpAndSettle();

      expect(answer, findsNothing);
      expect(find.text('You hid this result on this device.'), findsOneWidget);
      expect(find.byType(CopyButton), findsNothing);
      expect(findTooltip('Read'), findsNothing);
      expect(find.text('[1] example.com'), findsNothing);

      await tester.tap(findTooltip('Save'));
      await tester.pumpAndSettle();
      final saved = (await c.read(savedWordsRepoProvider).all()).single;
      expect(saved.aiAnswer!.hidden, isTrue);
      expect(saved.aiAnswer!.modelRef, 'p1/m1');

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(answer, findsOneWidget);
      expect(
        (await c.read(savedWordsRepoProvider).all()).single.aiAnswer!.hidden,
        isFalse,
      );
    });

    // REG-237.8: Hide or Show on a saved answer in Saved words, opened over
    // Lookup, reaches Lookup's page when it shows that same answer, as
    // Lookup's Hide reaches the saved one.
    for (final same in [true, false]) {
      testWidgets(
        'REG-237.8 Hide and Show in Saved words '
        '${same ? 'reach Lookup\'s page showing the same answer' : 'leave Lookup\'s other answer alone'}',
        (tester) async {
          final shownMarkdown = DictionaryController.normalizeAiMarkdown(
            'Meaning: to fiddle with something [1].',
            headword: 'frobnicate',
            l10n: AppLocalizationsEn(),
          );
          await tester.runAsync(() async {
            await seedProvider(db);
            await SettingsRepo(
              db,
            ).setBool('dictionary.savedWords.cardView', true);
            await SavedWordsRepo(db).upsert(
              SavedWord(
                'frobnicate',
                'en2zh',
                DateTime(2026, 11, 10),
                enrichment: SavedAiAnswer(
                  markdown: same ? shownMarkdown : 'An older answer.',
                  modelRef: 'p1/m1',
                ).encode(),
              ),
            );
          });
          final c = open([
            dictionaryControllerProvider.overrideWith(_Lookup.new),
          ]);
          await tester.runAsync(
            () => c.read(providersControllerProvider.future),
          );
          await tester.pumpWidget(
            l10nProviderHost(c, const DictionaryScreen()),
          );
          await tester.pumpAndSettle();
          final answer = find.textContaining('to fiddle', findRichText: true);
          const hiddenLine = 'You hid this result on this device.';
          expect(answer, findsOneWidget);

          /// [finder] on the Saved words page.
          Finder saved(Finder finder) => find.descendant(
            of: find.byType(SavedWordsScreen),
            matching: finder,
          );

          /// Opens Saved words over Lookup, taps [first] there, then [then]
          /// if given, and goes back.
          Future<void> inSavedWords(Finder first, [Finder? then]) async {
            unawaited(
              Navigator.of(tester.element(find.byType(DictionaryScreen))).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SavedWordsScreen(),
                ),
              ),
            );
            await waitFor(tester, () => saved(first).evaluate().isNotEmpty);
            await tester.pumpAndSettle();
            await tester.tap(saved(first));
            await tester.pumpAndSettle();
            if (then != null) await tester.tap(then);
            await settleWrites(tester);
            await tester.pumpAndSettle();
            tester.state<NavigatorState>(find.byType(Navigator).first).pop();
            await tester.pumpAndSettle();
          }

          await inSavedWords(findTooltip('Report'), find.text('Hide result'));
          final words = await tester.runAsync(() => SavedWordsRepo(db).all());
          expect(words!.single.aiAnswer!.hidden, isTrue);
          expect(c.read(dictionaryControllerProvider).hidden, same);
          expect(answer, same ? findsNothing : findsOneWidget);
          expect(find.text(hiddenLine), same ? findsOneWidget : findsNothing);

          await inSavedWords(find.text('Show'));
          expect(c.read(dictionaryControllerProvider).hidden, isFalse);
          expect(answer, findsOneWidget);
          expect(find.text(hiddenLine), findsNothing);
        },
      );
    }

    // REG-234.5: a Scribe result or a Lookup answer saved before it recorded
    // its model (before 7a001c50) names no provider and says why; a removed
    // provider keeps its own sentence. Both can still be hidden.
    for (final (saved, modelRef, body) in [
      (
        'with no model',
        null,
        "Buddy didn't record which model wrote this result. $noModelReport "
            'Hiding removes the result from view on this device.',
      ),
      (
        'from a removed provider',
        'gone/m1',
        'This result was written by a model on a provider you have since '
            'removed. $reportBody Hiding removes the result from view on this '
            'device.',
      ),
    ]) {
      /// Opens Report from the shown result, checks [body] with no provider
      /// line under it, and hides the result.
      Future<void> reportAndHide(WidgetTester tester) async {
        await waitFor(
          tester,
          () => findTooltip('Report').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        await tester.tap(findTooltip('Report'));
        await tester.pumpAndSettle();
        expect(find.text(body), findsOneWidget);
        expect(find.textContaining('Report to'), findsNothing);
        expect(find.textContaining("doesn't know"), findsNothing);
        await tester.tap(find.text('Hide result'));
        await settleWrites(tester);
        await tester.pumpAndSettle();
        expect(
          find.text('You hid this result on this device.'),
          findsOneWidget,
        );
      }

      testWidgets('REG-234.5 Report on a Scribe result saved $saved says '
          'so, and Hide hides it', (tester) async {
        await tester.runAsync(() async {
          await seedProvider(db);
          await SettingsRepo(db).setString(
            'scribe.history',
            jsonEncode([
              {
                'id': 'n1',
                'input': 'meeting notes',
                'output': 'We ship on Friday.',
                'modelRef': ?modelRef,
              },
            ]),
          );
        });
        final c = open();
        await tester.runAsync(() => c.read(providersControllerProvider.future));
        await tester.pumpWidget(l10nProviderHost(c, const ScribeScreen()));

        await reportAndHide(tester);
        expect(c.read(scribeControllerProvider).entries.single.hidden, isTrue);
      });

      testWidgets('REG-234.5 Report on a Lookup answer saved with its word '
          '$saved says so, and Hide hides it', (tester) async {
        await tester.runAsync(() async {
          await seedProvider(db);
          await SettingsRepo(
            db,
          ).setBool('dictionary.savedWords.cardView', true);
          await SavedWordsRepo(db).upsert(
            SavedWord(
              'frobnicate',
              'en2zh',
              DateTime(2026, 11, 8),
              enrichment: SavedAiAnswer(
                markdown: 'Meaning: to fiddle with something.',
                modelRef: modelRef,
              ).encode(),
            ),
          );
        });
        final c = open();
        await tester.runAsync(() => c.read(providersControllerProvider.future));
        await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));

        await reportAndHide(tester);
        final words = await tester.runAsync(() => SavedWordsRepo(db).all());
        expect(words!.single.aiAnswer!.hidden, isTrue);
      });
    }
  });
}
