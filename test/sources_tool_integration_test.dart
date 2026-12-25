import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class SourceFixtureCurrency extends CurrencyController {
  @override
  FxState build() => const FxState(
    phase: FxPhase.done,
    result: FxResult(
      from: 'USD',
      to: 'EUR',
      amount: 100,
      converted: 92,
      rate: .92,
      asOf: '2026-10-29',
      source: FxSource.exchangeRateApi,
    ),
  );
  @override
  void recompute({
    required double amount,
    required String from,
    required String to,
  }) {}
}

class SourceFixtureCatalog extends CurrencyCatalog {
  @override
  List<String> build() => ['USD', 'EUR'];
}

class SourceFixtureHistory extends FxHistoryController {
  @override
  FxHistoryState build() => FxHistoryState(
    phase: FxHistoryPhase.done,
    from: 'USD',
    to: 'EUR',
    range: FxRange.week,
    availableRanges: const [FxRange.week],
    points: [
      (date: DateTime(2026, 10, 23), rate: .90),
      (date: DateTime(2026, 10, 29), rate: .92),
    ],
  );
  @override
  Future<void> load(String from, String to, FxRange range) async {}
}

const sourceFixtureEntry = YoudaoEntry(
  word: 'assumption',
  direction: DictDirection.en2zh,
  definitions: ['n. 假设'],
  entries: [
    SenseEntry(
      pos: 'n.',
      definitionEn: 'A thing accepted as true without proof.',
      sources: [
        SourceAttribution(
          title: 'Collins (via Youdao)',
          url: 'https://www.collinsdictionary.com',
          contribution: SourceContribution.learnerSenses,
        ),
      ],
    ),
  ],
);

class SourceFixtureDictionary extends DictionaryController {
  @override
  DictState build() => const DictState(
    phase: DictPhase.done,
    word: 'assumption',
    entry: sourceFixtureEntry,
  );
}

ProviderContainer sourceFixtureContainer(AppDatabase db) => ProviderContainer(
  overrides: [
    appDatabaseProvider.overrideWithValue(db),
    currencyControllerProvider.overrideWith(SourceFixtureCurrency.new),
    currencyCatalogProvider.overrideWith(SourceFixtureCatalog.new),
    fxHistoryControllerProvider.overrideWith(SourceFixtureHistory.new),
    dictionaryControllerProvider.overrideWith(SourceFixtureDictionary.new),
  ],
);

void main() {
  testWidgets(
    'Convert compact final Sources keeps result and chart dates and rejects stale history',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = sourceFixtureContainer(db);
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const ConvertScreen(), theme: l10nTheme()),
      );
      await tester.pumpAndSettle();
      final sections = find.byType(SourcesSection);
      expect(sections, findsOneWidget);
      final source = tester.widget<SourcesSection>(sections);
      expect(source.sources.map((s) => s.contribution), [
        SourceContribution.spotRate,
      ]);
      expect(find.text('Frankfurter'), findsNothing);
      expect(find.textContaining('open access terms'), findsNothing);
      expect(find.textContaining('Rates By Exchange Rate API'), findsOneWidget);
      expect(find.text('As of 2026-10-29'), findsOneWidget);
      expect(find.textContaining('2026-10-23'), findsNothing);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      expect(find.text('As of 2026-10-29'), findsNWidgets(2));
      final scrollable = find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(sections, 200, scrollable: scrollable);
      final expandedSources = tester.widget<SourcesSection>(sections).sources;
      expect(expandedSources.map((s) => s.contribution), [
        SourceContribution.spotRate,
        SourceContribution.rateHistory,
      ]);
      expect(expandedSources.last.date, '2026-10-23');
      expect(expandedSources.last.endDate, '2026-10-29');
      expect(expandedSources.last.dataset, 'v2');
      expect(find.text('Frankfurter'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Rate history'),
        -200,
        scrollable: scrollable,
      );
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      expect(find.text('Frankfurter'), findsNothing);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      c.read(fxHistoryControllerProvider.notifier).state = FxHistoryState(
        phase: FxHistoryPhase.done,
        from: 'GBP',
        to: 'EUR',
        range: FxRange.week,
        availableRanges: const [FxRange.week],
        points: [(date: DateTime(2026, 10, 29), rate: .9)],
      );
      await tester.pump();
      await tester.scrollUntilVisible(sections, 200, scrollable: scrollable);
      expect(
        tester
            .widget<SourcesSection>(sections)
            .sources
            .map((s) => s.contribution),
        [SourceContribution.spotRate],
      );
    },
  );

  testWidgets(
    'Lookup puts real dictionary providers and AI citation pages last',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = sourceFixtureContainer(db);
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const DictionaryScreen(), theme: l10nTheme()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SourcesSection), findsOneWidget);
      expect(
        tester
            .widget<SourcesSection>(find.byType(SourcesSection))
            .sources
            .any((s) => s.title.contains('Collins')),
        isTrue,
      );
      c.read(dictionaryControllerProvider.notifier).state = const DictState(
        phase: DictPhase.done,
        word: 'assumption',
        markdown: 'A sourced definition [1].',
        citations: {
          1: Citation(title: 'Actual entry', url: 'https://example.org/entry'),
        },
      );
      await tester.pumpAndSettle();
      final sources = tester
          .widget<SourcesSection>(find.byType(SourcesSection))
          .sources;
      expect(sources.single.url, 'https://example.org/entry');
      // Sources show short names: the citation's site, not its page title.
      expect(sources.single.title, '[1] example.org');
      expect(find.text('[1] example.org'), findsOneWidget);
      expect(sources.single.contribution, SourceContribution.citation);
      expect(sources.single.date, isNull);
      // The search field holds the kept word; the card shows it once.
      expect(find.text('assumption'), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(TextField),
          matching: find.text('assumption'),
        ),
        findsOneWidget,
      );
    },
  );

  test(
    'starred cached words retain provider licences across container recreation',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      const entry = YoudaoEntry(
        word: 'hello',
        direction: DictDirection.en2zh,
        entries: [
          SenseEntry(
            definitionEn: 'greeting',
            sources: [
              SourceAttribution(
                title: 'Free Dictionary API',
                url: 'https://dictionaryapi.dev',
                contribution: SourceContribution.learnerSenses,
                licence: 'CC BY-SA 3.0',
                licenceUrl: 'https://creativecommons.org/licenses/by-sa/3.0/',
              ),
            ],
          ),
        ],
      );
      await c.read(savedWordsRepoProvider).add('hello', 'en2zh');
      await c.read(dictionaryCacheProvider).put(entry);
      c.dispose();
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      final restored = await c
          .read(dictionaryCacheProvider)
          .get('hello', DictDirection.en2zh);
      expect(
        await c.read(savedWordsRepoProvider).isSaved('hello', 'en2zh'),
        isTrue,
      );
      expect(
        restored!.entries.single.sources.single.licenceUrl,
        'https://creativecommons.org/licenses/by-sa/3.0/',
      );
    },
  );
}
