import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Retrying the Forms & Synonyms block must show the page-flip animation even
/// when content is already on screen, and a FAILED retry must offer the previous
/// block back rather than leaving the card empty.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  const enrichment = WordEnrichment(
    forms: [
      EnrichmentRow(
        word: 'rigorously',
        labelEn: 'adverb',
        labelZh: '副词',
        noteEn: 'in a strict way',
        noteZh: '严格地',
      ),
    ],
  );

  const entry = YoudaoEntry(
    word: 'rigorous',
    direction: DictDirection.en2zh,
    definitions: ['adj. 严格的'],
    enrichment: enrichment,
  );

  Future<void> pump(
    WidgetTester tester, {
    required bool pending,
    VoidCallback? onRestore,
    YoudaoEntry e = entry,
  }) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        // Hosted localized: the card's copy is queued for AppLocalizations,
        // which would otherwise break this test.
        child: l10nHost(
          SingleChildScrollView(
            child: YoudaoResultCard(
              entry: e,
              onPlayUrl: (_) async => true,
              onPhrase: (_) {},
              enrichPending: pending,
              onEnrichRefresh: () {},
              onRestorePreviousEnrichment: onRestore,
            ),
          ),
          scaffold: true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pump(const Duration(milliseconds: 250));
  }

  testWidgets('a retry shows the loader even with content already shown', (
    tester,
  ) async {
    await pump(tester, pending: true);

    expect(
      find.text('Looking it up…'),
      findsOneWidget,
      reason: 'pending must win over existing content',
    );
    // The stale rows are not left on screen underneath.
    expect(find.text('rigorously'), findsNothing);
  });

  testWidgets('without a retry in flight the content shows', (tester) async {
    await pump(tester, pending: false);

    expect(find.text('Looking it up…'), findsNothing);
    expect(find.text('rigorously'), findsOneWidget);
  });

  testWidgets('a failed retry offers the previous block back', (tester) async {
    var restored = false;
    await pump(tester, pending: false, onRestore: () => restored = true);

    expect(find.textContaining('Couldn’t refresh'), findsOneWidget);
    expect(find.text('Show previous'), findsOneWidget);
    // Short and friendly — not a stack trace or an error code.
    expect(find.textContaining('Exception'), findsNothing);

    await tester.tap(find.text('Show previous'));
    await tester.pumpAndSettle();
    expect(restored, isTrue);
  });

  testWidgets('the failure notice takes priority over stale content', (
    tester,
  ) async {
    await pump(tester, pending: false, onRestore: () {});
    // The old rows must not sit under the notice, or the retry looks successful.
    expect(find.text('rigorously'), findsNothing);
  });
}
