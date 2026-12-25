import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart' as buddy;
import 'package:buddy/features/dictionary/saved_words_screen.dart' as buddy;
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  testWidgets('explore panel renders Chinese strings in zh locale', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          ExplorePanel(onPick: (_) {}),
          scaffold: true,
          locale: const Locale('zh'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('每日一句'), findsNothing);
    expect(find.text('输入一个单词开始探索。'), findsOneWidget);
  });

  testWidgets('result card renders Chinese headings in zh locale', (
    tester,
  ) async {
    const entry = YoudaoEntry(
      word: 'assumption',
      direction: DictDirection.en2zh,
      definitions: ['n. 假设'],
      entries: [
        SenseEntry(pos: 'n.', definitionEn: 'a thing accepted as true'),
      ],
      enrichment: WordEnrichment(
        forms: [
          EnrichmentRow(
            word: 'assume',
            labelEn: 'v.',
            labelZh: '动词',
            noteEn: 'note',
            noteZh: 'note',
          ),
        ],
        synonyms: [
          EnrichmentRow(
            word: 'premise',
            labelEn: 'n.',
            labelZh: '名词',
            noteEn: 'note',
            noteZh: 'note',
          ),
        ],
      ),
      phrases: [PhraseRef(head: 'phrase')],
      examples: [ExamplePair(en: 'example', zh: '例句')],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          SingleChildScrollView(
            child: YoudaoResultCard(
              entry: entry,
              onPlayUrl: (_) async => true,
              onPhrase: (_) {},
            ),
          ),
          scaffold: true,
          locale: const Locale('zh'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('英文'), findsOneWidget);
    expect(find.text('中文'), findsOneWidget);
    expect(find.text('短语'), findsOneWidget);
    expect(find.text('例句'), findsAtLeastNWidgets(1));
    expect(find.text('形态与近义词'), findsOneWidget);

    await tester.dragUntilVisible(
      find.text('形态与近义词'),
      find.byType(SingleChildScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('形态与近义词'));
    await tester.pumpAndSettle();

    expect(find.text('形态'), findsOneWidget);
    expect(find.text('近义词'), findsOneWidget);
  });

  testWidgets('saved words screen renders Chinese strings in zh locale', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          const buddy.SavedWordsScreen(),
          scaffold: false,
          locale: const Locale('zh'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('收藏的单词'), findsOneWidget);
    expect(find.text('在词典中给单词标星即可保存在这里。'), findsOneWidget);
  });

  testWidgets('dictionary screen renders Chinese strings in zh locale', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          const buddy.DictionaryScreen(),
          scaffold: false,
          locale: const Locale('zh'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('单词或短语'), findsOneWidget);
    expect(find.text('仅词典'), findsOneWidget);
  });
}
