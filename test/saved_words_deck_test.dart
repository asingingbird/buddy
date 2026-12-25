import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_word_removals.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A dictionary cache that answers every word and counts its reads, so a card
/// that loads its entry again shows up as a second read.
class _CountingCache extends DictionaryCache {
  _CountingCache(super.ref);
  final reads = <String, int>{};

  @override
  Future<void> pruneExpired() async {}

  @override
  Future<YoudaoEntry?> get(String word, DictDirection dir) async {
    reads.update(word, (n) => n + 1, ifAbsent: () => 1);
    return YoudaoEntry(
      word: word,
      direction: dir,
      definitions: ['meaning of $word'],
    );
  }
}

Future<void> _waitFor(WidgetTester tester, bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(outcome(), isTrue);
}

/// Saved words in card view, newest first in [words]' order, in [locale].
Future<ProviderContainer> _deck(
  WidgetTester tester,
  List<SavedWord Function(DateTime savedAt)> words, {
  DictionaryCache Function(Ref ref)? cache,
  Locale locale = const Locale('en'),
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      appLocalizationsProvider.overrideWithValue(
        lookupAppLocalizations(locale),
      ),
      if (cache != null) dictionaryCacheProvider.overrideWith(cache),
    ],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  await tester.runAsync(() async {
    await c
        .read(settingsRepoProvider)
        .setBool('dictionary.savedWords.cardView', true);
    for (var i = 0; i < words.length; i++) {
      await c
          .read(savedWordsRepoProvider)
          .upsert(
            words[i](DateTime.fromMillisecondsSinceEpoch(words.length - i)),
          );
    }
    c.read(notificationServiceProvider);
    await pumpEventQueue();
  });
  await tester.pumpWidget(
    l10nProviderHost(c, const SavedWordsScreen(), locale: locale),
  );
  await _waitFor(tester, () => find.byType(PageView).evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  return c;
}

/// Text in a card's AI answer containing [text].
Finder _inAnswer(String text) => find.descendant(
  of: find.byType(AppMarkdown),
  matching: find.textContaining(text),
);

void main() {
  testWidgets('REG177 a saved AI answer names its word and can be unstarred', (
    tester,
  ) async {
    // Given an AI answer saved from Lookup, whose Markdown has no headword.
    final c = await _deck(tester, [
      (at) => SavedWord(
        'glimmerish',
        'en2zh',
        at,
        enrichment: jsonEncode({'aiMarkdown': '**Meaning:** faintly shining.'}),
      ),
    ]);
    await _waitFor(tester, () => findTooltip('Remove').evaluate().isNotEmpty);
    // Then its card is titled with the word and carries a filled star.
    expect(find.text('glimmerish'), findsOneWidget);
    expect(find.textContaining('faintly shining'), findsOneWidget);
    // When the star is tapped.
    await tester.tap(findTooltip('Remove'));
    await tester.pump();
    // Then the word is being removed, so its card leaves the deck.
    expect(c.read(savedWordRemovalsProvider), {('glimmerish', 'en2zh')});
    await tester.pumpAndSettle();
    expect(find.text('glimmerish'), findsNothing);
  });

  testWidgets('TOOLS32 Undo keeps the loaded cards after the restored word', (
    tester,
  ) async {
    // Given dictionary words in card view, with the third one showing.
    late _CountingCache cache;
    final c = await _deck(tester, [
      for (final word in ['lantern', 'harbour', 'meadow', 'orchard'])
        (at) => SavedWord(word, 'en2zh', at),
    ], cache: (ref) => cache = _CountingCache(ref));
    final page = tester.widget<PageView>(find.byType(PageView));
    page.controller!.jumpToPage(2);
    await _waitFor(
      tester,
      () => find.text('meaning of meadow').evaluate().isNotEmpty,
    );
    expect(find.text('3 / 4'), findsOneWidget);
    expect(cache.reads['meadow'], 1);
    // When a word before it is removed and the removal is undone.
    c.read(savedWordRemovalsProvider.notifier).remove('harbour', 'en2zh');
    final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    toast.action!.onPressed();
    toast.complete(ToastDismissReason.action);
    await _waitFor(tester, () => c.read(savedWordRemovalsProvider).isEmpty);
    await tester.runAsync(() => pumpEventQueue());
    await tester.pumpAndSettle();
    // Then the same card is showing with the content it had loaded.
    expect(find.text('3 / 4'), findsOneWidget);
    expect(find.text('meaning of meadow'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(cache.reads['meadow'], 1);
  });

  testWidgets('XC-41.15 an answer saved with ASCII colons shows Chinese labels '
      'with the full-width colon, and its suggestions', (tester) async {
    // Given an answer saved before the change, labelled with ASCII colons.
    await _deck(tester, [
      (at) => SavedWord(
        'skiped',
        'en2zh',
        at,
        enrichment: const SavedAiAnswer(
          markdown:
              '**你是不是想查:**\n[[skipped]] · [[skimmed]]\n\n'
              '**释义:**\n轻快地跳过。',
        ).encode(),
      ),
    ], locale: const Locale('zh'));
    await _waitFor(
      tester,
      () => find.byType(LookupAnswerActions).evaluate().isNotEmpty,
    );
    // Then its suggestions show as words, and its labels end in ：.
    expect(_inAnswer('skipped · skimmed'), findsOneWidget);
    expect(_inAnswer('你是不是想查：'), findsOneWidget);
    expect(_inAnswer('释义：'), findsOneWidget);
    expect(_inAnswer(':'), findsNothing);
  });

  testWidgets('XC-41.16 a saved AI answer is shown without its citation '
      'numbers, as Copy and Read take it', (tester) async {
    // Given an answer saved from Lookup holding a citation number; its sources
    // were not saved.
    await _deck(tester, [
      (at) => SavedWord(
        'skiped',
        'en2zh',
        at,
        enrichment: const SavedAiAnswer(
          markdown: '**Meaning:**\nTo jump over lightly [1].',
        ).encode(),
      ),
    ]);
    await _waitFor(
      tester,
      () => find.byType(LookupAnswerActions).evaluate().isNotEmpty,
    );
    // Then its card shows the sentence without the number.
    expect(_inAnswer('To jump over lightly'), findsOneWidget);
    expect(_inAnswer('[1]'), findsNothing);
    expect(_inAnswer('To jump over lightly.'), findsOneWidget);
  });
}
