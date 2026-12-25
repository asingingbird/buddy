import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';

/// Answers Lookup's AI fallback with [answer] and keeps what it was sent.
class _Llm extends Fake implements LlmService {
  _Llm(this.answer);
  final String answer;
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(request);
    yield TextDelta(answer);
    yield const StreamDone(FinishReason.stop);
  }
}

/// Youdao with no entry, so every lookup goes to the AI fallback.
class _NoYoudao extends Fake implements YoudaoDictionaryService {
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p/m';
}

/// The AI fallback's web searches and citations, and the shared panel that
/// renders them. The dictionary used to show a bare row of chips and drop the
/// citations entirely, so the reply's `[n]` badges were inert text.
void main() {
  group('DictState search + citation plumbing', () {
    test('searches use the same SearchEntry shape chat renders', () {
      const s = DictState(
        searches: [
          SearchEntry(query: 'empty meaning', ok: true, engine: 'brave'),
          SearchEntry(
            query: 'empty etymology',
            ok: false,
            engine: 'ddg',
            turn: 2,
          ),
        ],
      );
      expect(s.searches, hasLength(2));
      expect(s.searches.first.engine, 'brave');
      expect(s.searches.last.turn, 2, reason: 'multi-turn rounds are kept');
      expect(s.searches.last.ok, isFalse);
    });

    test('citations accumulate across turns and survive copyWith', () {
      const a = Citation(title: 'A', url: 'https://a.example');
      const b = Citation(title: 'B', url: 'https://b.example');
      const s = DictState(citations: {1: a});
      final merged = s.copyWith(citations: {...s.citations, 2: b});
      expect(merged.citations.keys, containsAll([1, 2]));
      expect(merged.citations[2]!.url, 'https://b.example');
      // Omitting the argument keeps what was already collected.
      expect(merged.copyWith().citations, hasLength(2));
    });

    test('citations and searches default to empty, not null', () {
      const s = DictState();
      expect(s.searches, isEmpty);
      expect(s.citations, isEmpty);
    });
  });

  group('AI dictionary Markdown normalization', () {
    const compactQwenReply =
        'skipedDo you mean: skipped · skipper · skippableMeaning:pos. '
        '拼写错误，正确形式应为 skipped\u200b。意为“跳过；遗漏”。'
        'Etymology:pos. 源自动词 skip 的过去式或过去分词，由古英语 '
        'scyppan 演变而来。Examples:He skipped the first few lines of the poem.\n'
        '— 他跳过了诗歌的前几行。';

    test('separates sections from a compact Qwen reply', () {
      final normalized = DictionaryController.normalizeAiMarkdown(
        compactQwenReply,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('en')),
      );

      expect(normalized, startsWith('**Do you mean:**\n'));
      expect(normalized, contains('\n\n**Meaning:**\n'));
      expect(normalized, contains('\n\n**Etymology:**\n'));
      expect(normalized, contains('\n\n**Examples:**\n'));
      expect(normalized, isNot(contains('\u200b')));
    });

    test('turns plain suggestions into tappable word markers', () {
      final normalized = DictionaryController.normalizeAiMarkdown(
        compactQwenReply,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('en')),
      );

      expect(normalized, contains('[[skipped]] · [[skipper]] · [[skippable]]'));
    });

    test('uses the app language for section headings', () {
      final normalized = DictionaryController.normalizeAiMarkdown(
        compactQwenReply,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('zh')),
      );

      expect(normalized, contains('**你是不是想查：**'));
      expect(normalized, contains('**释义：**'));
      expect(normalized, contains('**词源：**'));
      expect(normalized, contains('**例句：**'));
      expect(normalized, isNot(contains('**Meaning:**')));
    });

    test('repairs compact headings already written in the app language', () {
      const compactChinese =
          'skiped你是不是想查: skipped · skipper释义:拼写错误。'
          '词源:源自动词 skip。例句:He skipped class.';
      final normalized = DictionaryController.normalizeAiMarkdown(
        compactChinese,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('zh')),
      );

      expect(normalized, startsWith('**你是不是想查：**\n'));
      expect(normalized, contains('[[skipped]] · [[skipper]]'));
      expect(normalized, contains('\n\n**释义：**\n'));
      expect(normalized, contains('\n\n**词源：**\n'));
      expect(normalized, contains('\n\n**例句：**\n'));
    });

    test('repairs Chinese headings followed by full-width colons', () {
      const compactChinese =
          'skiped你是不是想查：skipped · skipper释义：拼写错误。'
          '词源：源自动词 skip。例句：He skipped class.';
      final normalized = DictionaryController.normalizeAiMarkdown(
        compactChinese,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('zh')),
      );

      expect(normalized, contains('[[skipped]] · [[skipper]]'));
      expect(normalized, contains('\n\n**释义：**\n'));
      expect(normalized, contains('\n\n**词源：**\n'));
      expect(normalized, contains('\n\n**例句：**\n'));
    });

    test('XC-41.15 a Chinese answer labels its sections with the full-width '
        'colon, and its suggestions still become word markers', () {
      // Given an answer in the prompt's form, with the app in Chinese.
      const reply =
          '**你是不是想查:** skipped · skimmed\n\n'
          '**释义:**\n- *v.* 轻快地跳过 [1]。\n\n'
          '**词源:** 源自古英语 [2]。\n\n'
          '**例句:**\n- He skiped the first page.';
      final normalized = DictionaryController.normalizeAiMarkdown(
        reply,
        headword: 'skiped',
        l10n: lookupAppLocalizations(const Locale('zh')),
      );

      // Then every label ends in ：, and the suggestions are word markers.
      expect(
        normalized,
        startsWith('**你是不是想查：**\n[[skipped]] · [[skimmed]]\n\n**释义：**\n'),
      );
      expect(normalized, contains('\n\n**词源：**\n'));
      expect(normalized, contains('\n\n**例句：**\n'));
      expect(normalized, isNot(contains(':**')));
    });
    for (final headword in ['take off', '你好', 'C++']) {
      for (final opening in [headword, '**$headword**', '__${headword}__']) {
        test('removes only standalone $opening opening', () {
          final l10n = lookupAppLocalizations(const Locale('en'));
          final definition =
              '$headword means something.\n\nAn ordinary $headword use.';
          expect(
            DictionaryController.normalizeAiMarkdown(
              '$opening\n\n$definition',
              headword: headword,
              l10n: l10n,
            ),
            definition,
          );
          expect(
            DictionaryController.normalizeAiMarkdown(
              definition,
              headword: headword,
              l10n: l10n,
            ),
            definition,
          );
        });
      }
    }
  });

  group('SearchesBlock (shared with chat)', () {
    // The panel's header count comes from the catalog, so it needs a host with
    // the localization delegates — a bare MaterialApp would throw.
    Future<void> pump(WidgetTester tester, List<SearchEntry> searches) =>
        tester.pumpWidget(
          l10nHost(
            SearchesBlock(searches: searches, fontSize: 13),
            scaffold: true,
          ),
        );

    testWidgets('collapsed by default, showing a count', (tester) async {
      await pump(tester, const [
        SearchEntry(query: 'empty meaning', ok: true, engine: 'brave'),
        SearchEntry(query: 'empty origin', ok: true, engine: 'brave'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Web access · 2 searches'), findsOneWidget);
      // The queries themselves are behind the fold.
      expect(find.text('empty meaning'), findsNothing);
    });

    testWidgets('singular label for one search', (tester) async {
      await pump(tester, const [
        SearchEntry(query: 'q', ok: true, engine: 'brave'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Web access · 1 search'), findsOneWidget);
    });

    testWidgets('expanding reveals each query', (tester) async {
      await pump(tester, const [
        SearchEntry(query: 'empty meaning', ok: true, engine: 'brave'),
        SearchEntry(query: 'empty origin', ok: false, engine: 'ddg'),
      ]);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Web access · 2 searches'));
      await tester.pumpAndSettle();

      expect(find.text('empty meaning'), findsOneWidget);
      expect(find.text('empty origin'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // PA-llm-5: the AI fallback's prompt names its section headings in English
  // whatever the app's language, so the provider is not told the interface
  // language (owner, 2026-11-26). The answer is still shown with the app's
  // headings, exactly as when the prompt used them.
  group('PA-llm-5 English headings in the prompt, the app\'s on screen', () {
    const englishHeadings = [
      '**Do you mean:**',
      '**Meaning:**',
      '**Etymology:**',
      '**Examples:**',
    ];

    /// Looks [word] up in an app in [locale] with no Youdao entry; returns
    /// the controller's final state and what the model was sent.
    Future<(DictState, List<ChatTurnRequest>)> lookUp(
      String locale,
      String word, {
      String answer = 'ok',
    }) async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _Llm(answer);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(locale)),
          ),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(_NoYoudao()),
          dictionaryModelProvider.overrideWith(_LookupModel.new),
        ],
      );
      await c.read(dictionaryControllerProvider.notifier).lookup(word);
      final state = c.read(dictionaryControllerProvider);
      c.dispose();
      await db.close();
      return (state, llm.requests);
    }

    for (final locale in ['en', 'zh']) {
      for (final word in ['serendipity', '机缘']) {
        test('a $locale app asks for the English headings ($word)', () async {
          final (_, requests) = await lookUp(locale, word);
          final prompt = requests.single.messages.first.text;
          for (final heading in englishHeadings) {
            expect(prompt, contains(heading));
          }
          final zh = lookupAppLocalizations(const Locale('zh'));
          for (final label in [
            zh.dictionaryDidYouMean,
            zh.dictionaryMeaning,
            zh.dictionaryEtymology,
            zh.dictionaryExamples,
          ]) {
            expect(prompt, isNot(contains(label)));
          }
        });
      }
    }

    // The answer a model writes to the English prompt, and the same answer as
    // it wrote it when a Chinese app's prompt named the Chinese headings.
    const englishAnswer =
        '**Do you mean:** [[serendipity]] · [[serenity]]\n\n'
        '**Meaning:**\n- *n.* 意外发现珍奇事物的本领 [1]。\n\n'
        '**Etymology:** 由 Horace Walpole 于 1754 年创造 [2]。\n\n'
        '**Examples:**\n- It was pure serendipty.\n  — 纯属机缘巧合。';
    const chineseAnswer =
        '**你是不是想查:** [[serendipity]] · [[serenity]]\n\n'
        '**释义:**\n- *n.* 意外发现珍奇事物的本领 [1]。\n\n'
        '**词源:** 由 Horace Walpole 于 1754 年创造 [2]。\n\n'
        '**例句:**\n- It was pure serendipty.\n  — 纯属机缘巧合。';

    test(
      'a zh app shows the answer with its own headings, as before',
      () async {
        final (state, _) = await lookUp(
          'zh',
          'serendipty',
          answer: englishAnswer,
        );
        expect(state.phase, DictPhase.done);
        final before = DictionaryController.normalizeAiMarkdown(
          chineseAnswer,
          headword: 'serendipty',
          l10n: lookupAppLocalizations(const Locale('zh')),
        );
        expect(state.markdown, before);
        expect(
          state.markdown,
          '**你是不是想查：**\n[[serendipity]] · [[serenity]]\n\n'
          '**释义：**\n- *n.* 意外发现珍奇事物的本领 [1]。\n\n'
          '**词源：**\n由 Horace Walpole 于 1754 年创造 [2]。\n\n'
          '**例句：**\n- It was pure serendipty.\n  — 纯属机缘巧合。',
        );
      },
    );

    test('an en app shows the answer as before', () async {
      final (state, _) = await lookUp(
        'en',
        'serendipty',
        answer: englishAnswer,
      );
      expect(state.phase, DictPhase.done);
      expect(
        state.markdown,
        '**Do you mean:**\n[[serendipity]] · [[serenity]]\n\n'
        '**Meaning:**\n- *n.* 意外发现珍奇事物的本领 [1]。\n\n'
        '**Etymology:**\n由 Horace Walpole 于 1754 年创造 [2]。\n\n'
        '**Examples:**\n- It was pure serendipty.\n  — 纯属机缘巧合。',
      );
    });
  });
}
