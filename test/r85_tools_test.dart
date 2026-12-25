import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

// Each request a stream the test drives. Removing a model cancels its
// running requests' tokens, as LlmService.cancelRequestsFor does, and the
// request then ends as a cancelled transport ends it.
class _Llm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken?>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    tokens.add(cancel);
    return stream.stream;
  }

  @override
  void cancelRequestsFor(String modelRef) {
    for (final (i, token) in tokens.indexed) {
      if (token == null || token.isCancelled || streams[i].isClosed) {
        continue;
      }
      token.cancel();
      streams[i]
        ..add(const StreamError(LlmError(LlmErrorKind.cancelled, 'cancelled')))
        ..close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDictionary extends YoudaoDictionaryService {
  _NoDictionary() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['USD', 'EUR', 'CNY'];
}

const _word = YoudaoEntry(
  word: 'serendipity',
  direction: DictDirection.en2zh,
  definitions: ['n. 意外发现珍奇事物的本领；机缘凑巧'],
);
const _block =
    '{"forms":[{"word":"serendipitous","labelEn":"adj.","labelZh":"形容词",'
    '"noteEn":"found by happy chance","noteZh":"偶然发现的"}],"synonyms":[]}';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('TOOLS-46 lines 1 and 2: a dropped Forms & synonyms call leaves '
      'what Stop leaves', () {
    late AppDatabase db;
    late _Llm llm;
    late ProviderContainer c;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(_NoDictionary()),
        ],
      );
    });
    tearDown(() async {
      c.dispose();
      // A failed expectation can leave a query waiting on the test's clock:
      // closing must not wait on it for the test's whole timeout.
      await db.close().timeout(const Duration(seconds: 5), onTimeout: () {});
    });

    Future<void> seed(WidgetTester tester, {bool saved = false}) =>
        tester.runAsync(() async {
          await c
              .read(settingsRepoProvider)
              .setBool('dictionary.dailySentence.enabled', false);
          await c.read(dictionaryModelProvider.notifier).set('p/m');
          await c.read(dictionaryCacheProvider).put(_word);
          if (saved) {
            await c.read(savedWordsRepoProvider).add('serendipity', 'en2zh');
          }
        });

    // Real time for the database and the model's stream, and frames for the
    // screen, until [done].
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 400 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
    }

    bool shown(Finder finder) => finder.evaluate().isNotEmpty;

    // The model's reply to the latest call, and what the screen makes of it.
    Future<void> reply(WidgetTester tester, String text) async {
      await tester.runAsync(() async {
        llm.streams.last.add(TextDelta(text));
        await llm.streams.last.close();
      });
      await frames(tester);
    }

    for (final language in ['en', 'zh']) {
      final en = language == 'en';
      final title = en ? 'Forms & synonyms' : '形态与近义词';
      final stopped = en ? 'Stopped' : '已停止';
      final none = en ? 'No forms or synonyms available.' : '没有可用的形态或近义词。';
      final askAgain = en ? 'Ask the model again' : '重新询问模型';
      final refreshFailed = en ? 'Couldn’t refresh.' : '无法刷新。';
      final showPrevious = en ? 'Show previous' : '显示之前的内容';

      // Unfolds the card while its call runs (the book shows), if folded.
      Future<void> unfold(WidgetTester tester) async {
        if (find.byType(BookFlipLoader).evaluate().isEmpty) {
          await tester.ensureVisible(find.text(title));
          await tester.tap(find.text(title));
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(BookFlipLoader), findsOneWidget);
      }

      // Unfolds the card after Back, which shows the word's page with the
      // card folded.
      Future<void> unfoldShown(WidgetTester tester) async {
        await tester.ensureVisible(find.text(title));
        await tester.pump();
        if (!shown(find.text(stopped)) &&
            !shown(find.text(none)) &&
            !shown(find.text('serendipitous'))) {
          await tester.tap(find.text(title));
          await tester.pumpAndSettle();
        }
      }

      Future<void> tapVisible(WidgetTester tester, Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
        await tester.pump();
      }

      // TOOLS-46 line 1: the back-stack's copy of the word dropped its
      // pending call without a mark, so Back said the word has none.
      testWidgets('$language Lookup: Back after a phrase lookup while Forms & '
          'synonyms loads says $stopped, and ↻ asks again', (tester) async {
        await seed(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        final controller = c.read(dictionaryControllerProvider.notifier);
        unawaited(controller.lookup('serendipity'));
        await until(tester, () => llm.streams.length == 1);
        await unfold(tester);

        unawaited(
          controller.lookup('serendipity of science', pushHistory: true),
        );
        await until(tester, () => llm.streams.length == 2);
        // The new lookup dropped the word's call.
        expect(llm.tokens.first!.isCancelled, isTrue);
        controller.back();
        await frames(tester);

        final state = c.read(dictionaryControllerProvider);
        expect(state.word, 'serendipity');
        expect(state.enrichPending, isFalse);
        expect(state.enrichStopped, isTrue);
        await unfoldShown(tester);
        expect(find.text(stopped), findsOneWidget);
        expect(find.text(none), findsNothing);
        // The dropped call's late reply changes nothing.
        await tester.runAsync(() async {
          llm.streams.first.add(const TextDelta(_block));
          await llm.streams.first.close();
        });
        await frames(tester);
        expect(find.text(stopped), findsOneWidget);
        expect(find.text('serendipitous'), findsNothing);

        // ↻ asks again, and its block replaces Stopped.
        await tapVisible(tester, findTooltip(askAgain));
        await until(tester, () => llm.streams.length == 3);
        await unfold(tester);
        await reply(tester, _block);
        await until(tester, () => shown(find.text('serendipitous')));
        expect(find.text(stopped), findsNothing);
      });

      testWidgets('$language Lookup: Back after a phrase lookup of a word '
          'whose block came keeps it', (tester) async {
        await seed(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        final controller = c.read(dictionaryControllerProvider.notifier);
        unawaited(controller.lookup('serendipity'));
        await until(tester, () => llm.streams.length == 1);
        await unfold(tester);
        await reply(tester, _block);
        await until(tester, () => shown(find.text('serendipitous')));

        unawaited(
          controller.lookup('serendipity of science', pushHistory: true),
        );
        await until(tester, () => llm.streams.length == 2);
        controller.back();
        await frames(tester);
        final state = c.read(dictionaryControllerProvider);
        expect(state.enrichStopped, isFalse);
        await unfoldShown(tester);
        expect(find.text('serendipitous'), findsOneWidget);
        expect(find.text(stopped), findsNothing);
      });

      // Saved words' card for the word, Forms & synonyms unfolded.
      Future<void> openSaved(WidgetTester tester) async {
        await seed(tester, saved: true);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const SavedWordsScreen(),
            locale: Locale(language),
          ),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.tap(find.text('serendipity'));
        await tester.pump();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(title));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      Future<void> ask(WidgetTester tester) async {
        final count = llm.streams.length;
        await tapVisible(tester, findTooltip(askAgain));
        await until(tester, () => llm.streams.length > count);
        await unfold(tester);
      }

      // TOOLS-46 line 2: XC-68 line 1's rule in Saved words, for a word
      // that has a block.
      for (final how in ['Stop', 'removing the model']) {
        testWidgets('$language Saved words: a word with a block, ↻, then '
            '$how shows the old block', (tester) async {
          await openSaved(tester);
          await ask(tester);
          await reply(tester, _block);
          await until(tester, () => shown(find.text('serendipitous')));

          await ask(tester);
          if (how == 'Stop') {
            await tapVisible(tester, find.byType(CircleStopButton));
          } else {
            await tester.runAsync(() async => llm.cancelRequestsFor('p/m'));
            await until(tester, () => !shown(find.byType(CircleStopButton)));
          }
          await frames(tester);
          expect(llm.tokens.last!.isCancelled, isTrue);
          expect(find.byType(BookFlipLoader), findsNothing);
          expect(find.text('serendipitous'), findsOneWidget);
          expect(find.text(refreshFailed), findsNothing);
          expect(find.textContaining(showPrevious), findsNothing);
          expect(find.text(none), findsNothing);
          expect(find.text(stopped), findsNothing);
        });
      }

      testWidgets('$language Saved words: a ↻ that fails still offers the '
          'old block', (tester) async {
        await openSaved(tester);
        await ask(tester);
        await reply(tester, _block);
        await until(tester, () => shown(find.text('serendipitous')));
        await ask(tester);
        await reply(tester, 'not json');
        await until(tester, () => !shown(find.byType(BookFlipLoader)));
        expect(find.text(refreshFailed), findsOneWidget);
        expect(find.textContaining(showPrevious), findsOneWidget);
        expect(find.text('serendipitous'), findsNothing);
      });
    }
  });

  // TOOLS-46 line 3: each currency row is one named button for a screen
  // reader, and it had no tap action, so activating it chose nothing.
  for (final locale in ['en', 'zh']) {
    testWidgets('TOOLS-46.3: a screen reader can choose a currency row, '
        '$locale', (tester) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      String? chosen;
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  chosen = await showModalBottomSheet<String>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => const CurrencyPicker(value: 'USD'),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
          locale: Locale(locale),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final label = locale == 'en' ? 'EUR · euro, Eurozone' : 'EUR · 欧元，欧元区';
      final row = tester
          .getSemantics(
            find
                .descendant(
                  of: find.byKey(const ValueKey('currency-row-EUR')),
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.button == true,
                  ),
                )
                .first,
          )
          .getSemanticsData();
      // Its name and role are as they were.
      expect(row.label, label);
      expect(row.flagsCollection.isButton, isTrue);
      expect(row.hasAction(SemanticsAction.tap), isTrue);

      tester.semantics.tap(find.semantics.byLabel(label));
      await tester.pumpAndSettle();
      expect(find.byType(CurrencyPicker), findsNothing);
      expect(chosen, 'EUR');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
