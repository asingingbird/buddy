import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pumpCard(
    WidgetTester tester,
    YoudaoEntry entry, {
    ValueChanged<String>? onPhrase,
    bool enrichPending = false,
    VoidCallback? onEnrichRefresh,
    VoidCallback? onEnrichStop,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        // Hosted localized: the card's section headings and Save/Remove tooltip
        // are queued for AppLocalizations, which would otherwise break this test.
        child: l10nHost(
          SingleChildScrollView(
            child: YoudaoResultCard(
              entry: entry,
              onPlayUrl: (_) async => true,
              onPhrase: onPhrase ?? (_) {},
              enrichPending: enrichPending,
              onEnrichRefresh: onEnrichRefresh,
              onEnrichStop: onEnrichStop,
            ),
          ),
          scaffold: true,
        ),
      ),
    );
    if (enrichPending) {
      await tester.pump(const Duration(milliseconds: 200));
    } else {
      await tester.pumpAndSettle();
    }
  }

  const enrichment = WordEnrichment(
    forms: [
      EnrichmentRow(
        word: 'assume',
        labelEn: 'verb',
        labelZh: '动词',
        noteEn: 'the verb meaning to suppose',
        noteZh: '对应的动词',
      ),
      EnrichmentRow(
        word: 'assumptions',
        labelEn: 'plural',
        labelZh: '复数',
        noteEn: 'plural form of the noun',
        noteZh: '复数形式',
      ),
    ],
    synonyms: [
      EnrichmentRow(
        word: 'premise',
        labelEn: 'noun',
        labelZh: '名词',
        noteEn: 'supports an argument',
        noteZh: '论证的基础',
      ),
      EnrichmentRow(
        word: 'hypothesis',
        labelEn: 'noun',
        labelZh: '假说',
        noteEn: 'needs scientific testing',
        noteZh: '需实验验证的设想',
      ),
    ],
  );

  const enriched = YoudaoEntry(
    word: 'assumption',
    direction: DictDirection.en2zh,
    definitions: ['n. 假设'],
    entries: [SenseEntry(pos: 'n.', definitionEn: 'a thing accepted as true')],
    enrichment: enrichment,
    ipaUs: '/əˈsʌmpʃən/',
  );

  testWidgets('one merged card, folded by default', (tester) async {
    await pumpCard(tester, enriched);

    // A SINGLE card header covering both sections, with no Chinese subtitle.
    expect(find.text('Forms & synonyms'), findsOneWidget);
    expect(find.text('形态 · 近义词'), findsNothing);
    // Exactly one fold, not two.
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    expect(find.byIcon(Icons.expand_less), findsNothing);
    // The body isn't built while collapsed.
    expect(find.textContaining('对应的动词'), findsNothing);
    expect(find.textContaining('论证的基础'), findsNothing);
  });

  testWidgets('expanding renders BOTH sections with bilingual notes', (
    tester,
  ) async {
    await pumpCard(tester, enriched);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.expand_less), findsOneWidget);
    // Both section headings are present in the one card. Matched exactly, so
    // they cannot be satisfied by the "Forms & Synonyms" expander title above
    // them — and so the English UI stays free of the Chinese that used to be
    // baked into these two labels.
    expect(find.text('Forms'), findsOneWidget);
    expect(find.text('Synonyms'), findsOneWidget);
    // Check that we are rendering structured UI for rows.
    expect(find.text('assume'), findsOneWidget);
    expect(find.text('premise'), findsOneWidget);

    // Independent EN + ZH notes both render.
    expect(
      find.textContaining('the verb meaning to suppose'),
      findsAtLeastNWidgets(1),
    );
    expect(find.textContaining('对应的动词'), findsAtLeastNWidgets(1));
  });

  testWidgets('a derivation and a synonym are both tappable', (tester) async {
    final tapped = <String>[];
    await pumpCard(tester, enriched, onPhrase: tapped.add);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();

    // A word-family derivation (assumption -> assume).
    await tester.tap(find.text('assume'));
    await tester.pumpAndSettle();
    // A synonym from the second section. Scroll it into view first.
    await tester.scrollUntilVisible(
      find.textContaining('需实验验证的设想'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('hypothesis'));
    await tester.pumpAndSettle();

    expect(tapped, [
      'assume',
      'hypothesis',
    ], reason: 'both sections reuse the phrase drill-down');
  });

  const bare = YoudaoEntry(
    word: 'cat',
    direction: DictDirection.en2zh,
    definitions: ['n. 猫'],
    ipaUs: '/kæt/',
  );

  group('font size', () {
    /// The rendered definition size at the app's unified text setting.
    Future<double> definitionSizeAt(WidgetTester tester, double content) async {
      await tester.pumpWidget(
        ProviderScope(
          // Keyed by the size: pumping a second widget of the same shape reuses
          // the element tree, so without this the overridden notifier is never
          // rebuilt and both measurements come back identical.
          key: ValueKey(content),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            uiTextSizeProvider.overrideWith(() => _FixedFontSize(content)),
          ],
          child: l10nHost(
            SingleChildScrollView(
              child: YoudaoResultCard(
                entry: bare,
                onPlayUrl: (_) async => true,
                onPhrase: (_) {},
              ),
            ),
            scaffold: true,
            theme: l10nTheme(themeSize: content),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The IPA line: present on the bare entry, and unambiguous.
      final text = tester.widget<Text>(find.text('/kæt/').first);
      return text.style!.fontSize!;
    }

    testWidgets('a definition follows the app text size', (tester) async {
      // The theme and content receive the same app-wide setting.
      final small = await definitionSizeAt(tester, 12.0);
      final large = await definitionSizeAt(tester, 20.0);

      expect(
        large,
        greaterThan(small),
        reason: 'the looked-up meaning follows the app text size',
      );
    });
  });

  testWidgets('the card is shown even before the model answers', (
    tester,
  ) async {
    await pumpCard(tester, bare, enrichPending: true);

    // Always present, folded, regardless of whether content has arrived.
    expect(find.text('Forms & synonyms'), findsOneWidget);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    // Folded, so the loader is not built yet.
    expect(find.text('Looking it up…'), findsNothing);
  });

  testWidgets('unfolding while pending plays the page-flip loader', (
    tester,
  ) async {
    await pumpCard(tester, bare, enrichPending: true);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pump();

    expect(find.text('Looking it up…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Looking it up…'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Never shows the "unavailable" note while still waiting.
    expect(find.textContaining('No forms or synonyms'), findsNothing);
  });

  testWidgets('the running loader disposes cleanly when the card is refolded', (
    tester,
  ) async {
    await pumpCard(tester, bare, enrichPending: true);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pump(const Duration(milliseconds: 300));
    // Refold mid-animation — the ticker must be disposed, not leaked.
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();

    expect(find.text('Looking it up…'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'when the model returned nothing, a muted note replaces the loader',
    (tester) async {
      await pumpCard(tester, bare, onEnrichRefresh: () {});
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pumpAndSettle();

      expect(find.textContaining('No forms or synonyms'), findsOneWidget);
      expect(find.text('Looking it up…'), findsNothing);
    },
  );

  testWidgets('arriving content replaces the loader', (tester) async {
    await pumpCard(tester, bare, enrichPending: true);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Looking it up…'), findsOneWidget);

    // The enrichment lands: the SAME card element rebuilds with content, so it
    // stays unfolded — the loader is swapped for the tables in place, with no
    // second tap needed.
    await pumpCard(tester, enriched);
    await tester.pumpAndSettle();

    expect(find.text('Looking it up…'), findsNothing);
    expect(find.text('assume'), findsOneWidget);
  });

  testWidgets(
    'enrichment Stop replaces refresh while the book only shows progress',
    (tester) async {
      var stopped = false;
      await pumpCard(
        tester,
        bare,
        enrichPending: true,
        onEnrichStop: () => stopped = true,
        onEnrichRefresh: () {},
      );
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pump();
      final stop = find.byType(CircleStopButton);
      expect(stop, findsOneWidget);
      expect(find.text('Looking it up…'), findsOneWidget);
      expect(find.byType(BookFlipLoader), findsOneWidget);
      expect(tester.widget<CircleStopButton>(stop).diameter, 28);
      expect(findTooltip('Ask the model again'), findsNothing);
      expect(find.text('Stop'), findsNothing);
      expect(findTooltip('Stop'), findsOneWidget);
      // The Stop's own ring is the only spinner; the book is not a button.
      expect(tester.widget<CircleStopButton>(stop).spinning, isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(stop);
      expect(stopped, isTrue);
      await pumpCard(tester, enriched, onEnrichRefresh: () {});
      expect(stop, findsNothing);
      expect(find.text('assume'), findsOneWidget);
      expect(findTooltip('Ask the model again'), findsOneWidget);
    },
  );

  testWidgets('a phrase entry gets no card at all', (tester) async {
    const phrase = YoudaoEntry(
      word: 'kick the bucket',
      direction: DictDirection.en2zh,
      isPhrase: true,
      definitions: ['翘辫子'],
    );
    await pumpCard(tester, phrase, enrichPending: true);

    expect(
      find.text('Forms & synonyms'),
      findsNothing,
      reason: 'phrases are never enriched',
    );
  });

  testWidgets('a Chinese headword renders its word family', (tester) async {
    const zh = YoudaoEntry(
      word: '假设',
      direction: DictDirection.zh2en,
      definitions: ['hypothesis'],
      enrichment: WordEnrichment(
        forms: [
          EnrichmentRow(
            word: '假定',
            labelEn: 'verb',
            labelZh: '动词',
            noteEn: 'positing a premise',
            noteZh: '暂时的认定',
          ),
        ],
      ),
      pinyin: 'jiǎ shè',
    );
    await pumpCard(tester, zh);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();

    expect(find.text('Forms'), findsOneWidget);
    expect(find.textContaining('暂时的认定'), findsAtLeastNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a wide table with long CJK notes lays out without overflow', (
    tester,
  ) async {
    final long = YoudaoEntry(
      word: 'take',
      direction: DictDirection.en2zh,
      definitions: const ['v. 拿'],
      enrichment: WordEnrichment(
        synonyms: [
          for (var i = 0; i < 6; i++)
            EnrichmentRow(
              word: 'synonym$i',
              labelEn: '义$i',
              labelZh: '义$i',
              noteEn:
                  'a deliberately long English note that must '
                  'wrap inside its column without overflowing',
              noteZh: '这是一个相当长的中文辨析说明，用来测试换行与布局是否稳定，不应该出现溢出。',
            ),
        ],
      ),
    );
    await pumpCard(tester, long);
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  group('divider between the two sections', () {
    /// Dividers inside the expanded card body, excluding the one under the
    /// header (which is always there once expanded).
    int bodyDividers(WidgetTester tester) =>
        tester.widgetList<Divider>(find.byType(Divider)).length;

    testWidgets('a divider separates Forms from Synonyms', (tester) async {
      await pumpCard(tester, enriched);
      final foldedOnly = bodyDividers(tester);
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pumpAndSettle();

      // Header divider + the one between the two sections.
      expect(bodyDividers(tester), foldedOnly + 2);
    });

    testWidgets('no section divider when only one section exists', (
      tester,
    ) async {
      const formsOnly = YoudaoEntry(
        word: 'assumption',
        direction: DictDirection.en2zh,
        definitions: ['n. 假设'],
        enrichment: WordEnrichment(
          forms: [
            EnrichmentRow(
              word: 'assume',
              labelEn: 'verb',
              labelZh: '动词',
              noteEn: 'the verb',
              noteZh: '动词',
            ),
          ],
        ),
      );
      await pumpCard(tester, formsOnly);
      final foldedOnly = bodyDividers(tester);
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pumpAndSettle();

      // Only the header divider — nothing to separate.
      expect(bodyDividers(tester), foldedOnly + 1);
    });
  });

  group('refresh button', () {
    Finder refreshBtn() => find.byIcon(Icons.refresh);

    testWidgets('shown when a refresh handler is supplied', (tester) async {
      await pumpCard(tester, enriched, onEnrichRefresh: () {});
      expect(refreshBtn(), findsOneWidget);
      // Reachable while folded — retrying shouldn't require expanding first.
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
    });

    testWidgets('absent without a handler (e.g. the saved-words viewer)', (
      tester,
    ) async {
      await pumpCard(tester, enriched);
      expect(refreshBtn(), findsNothing);
    });

    testWidgets('hidden while a call is already in flight', (tester) async {
      await pumpCard(tester, bare, enrichPending: true, onEnrichRefresh: () {});
      expect(
        refreshBtn(),
        findsNothing,
        reason: 'the loader already shows progress',
      );
    });

    testWidgets('shown after a failed attempt, so the user can retry', (
      tester,
    ) async {
      // Not pending and no content = the call failed or returned nothing.
      await pumpCard(tester, bare, onEnrichRefresh: () {});
      expect(refreshBtn(), findsOneWidget);
      await tester.tap(find.text('Forms & synonyms'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No forms or synonyms'), findsOneWidget);
    });

    testWidgets('tapping it invokes the handler', (tester) async {
      var taps = 0;
      await pumpCard(tester, enriched, onEnrichRefresh: () => taps++);
      await tester.tap(refreshBtn());
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets('tapping it does NOT toggle the fold', (tester) async {
      await pumpCard(tester, enriched, onEnrichRefresh: () {});
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      await tester.tap(refreshBtn());
      await tester.pumpAndSettle();
      expect(
        find.byIcon(Icons.expand_more),
        findsOneWidget,
        reason: 'the button must not trigger the header InkWell',
      );
    });
  });
}

/// A content font size that does not read from the settings table.
class _FixedFontSize extends UiTextSizeNotifier {
  _FixedFontSize(this.size);

  final double size;

  @override
  double build() => size;
}
