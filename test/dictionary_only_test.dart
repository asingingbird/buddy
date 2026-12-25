import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.invalid',
        keyRef: 'p.key',
      ),
    ],
    models: [
      ent.Model(
        id: 'model',
        providerId: 'p',
        apiName: 'model',
        displayName: 'Word model',
        kind: ModelKind.chat,
      ),
    ],
  );
}

class _Llm implements LlmService {
  int calls = 0;
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    calls++;
    return Stream.value(const TextDelta('{}'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(_Providers.new),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  testWidgets(
    'Dictionary only defaults to first, is absent in groups, and clears the model',
    (tester) async {
      await tester.runAsync(() async {
        await c
            .read(settingsRepoProvider)
            .setBool('dictionary.dailySentence.enabled', false);
      });
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.text('Dictionary only'), findsOneWidget);
      expect(find.text('Sentence of the day'), findsNothing);
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      final sheet = find.byType(ModelPickerSheet);
      final rows = find.descendant(of: sheet, matching: find.byType(ListTile));
      expect(
        find.descendant(of: rows.first, matching: find.text('Dictionary only')),
        findsOneWidget,
      );
      expect(tester.widget<ListTile>(rows.first).selected, isTrue);
      await tester.tap(find.text('By provider'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: sheet, matching: find.text('Dictionary only')),
        findsNothing,
      );
      await tester.tap(find.text('Provider'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: sheet, matching: find.text('Dictionary only')),
        findsNothing,
      );
      await tester.tap(find.text('Word model'));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(c.read(dictionaryModelProvider), 'p/model');
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      await tester.tap(find.text('By tag'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: sheet, matching: find.text('Dictionary only')),
        findsNothing,
      );
      // Close grouped browsing and reopen at the root.
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: sheet, matching: find.text('Dictionary only')),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(c.read(dictionaryModelProvider), isNull);
      expect(
        await tester.runAsync(
          () => c.read(settingsRepoProvider).getString('dictionary.model'),
        ),
        isNull,
      );
      expect(llm.calls, 0);
    },
  );

  // The owner's XC-72.10 A (2026-11-28): the picker is titled by its tool,
  // as Translate's and Scribe's are, and the zh guides' word for the model;
  // it was "Dictionary AI fallback model" / 词典 AI 后备模型.
  for (final (language, title, old) in [
    ('en', 'Lookup model', 'fallback'),
    ('zh', '词典模型', '后备'),
  ]) {
    testWidgets('XC-72.10 A $language: the model picker is titled $title', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await c
            .read(settingsRepoProvider)
            .setBool('dictionary.dailySentence.enabled', false);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const DictionaryScreen(), locale: Locale(language)),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      final sheet = find.byType(ModelPickerSheet);
      expect(
        find.descendant(of: sheet, matching: find.text(title)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.textContaining(old)),
        findsNothing,
      );
    });
  }

  testWidgets(
    'Dictionary only hides cached enrichment and daily sentence, including Saved words',
    (tester) async {
      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
        enrichment: WordEnrichment(
          forms: [
            EnrichmentRow(
              word: 'took',
              labelEn: 'past',
              labelZh: '过去式',
              noteEn: 'past form',
              noteZh: '过去式',
            ),
          ],
        ),
      );
      await tester.runAsync(() async {
        await c.read(dictionaryCacheProvider).put(entry);
        await c.read(savedWordsRepoProvider).add('take', 'en2zh');
        await c.read(dictionaryControllerProvider.notifier).lookup('take');
        await c.read(dailySentenceProvider.future);
        await c.read(dailySentenceProvider.notifier).refresh();
      });
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.text('Forms & synonyms'), findsNothing);
      await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('take'));
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.byType(YoudaoResultCard), findsOneWidget);
      expect(find.text('Forms & synonyms'), findsNothing);
      expect(findTooltip('Ask the model again'), findsNothing);
      expect(llm.calls, 0);
    },
  );
}
