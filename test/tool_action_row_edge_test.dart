import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _NoDictionaryResult extends YoudaoDictionaryService {
  _NoDictionaryResult() : super(Dio());

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

/// Lookup showing an AI answer.
class _Lookup extends DictionaryController {
  @override
  DictState build() {
    super.build();
    return const DictState(
      phase: DictPhase.done,
      word: 'frobnicate',
      direction: DictDirection.en2zh,
      source: DictSource.ai,
      markdown: 'Meaning: to fiddle with something.',
      modelRef: 'p1/m1',
    );
  }
}

/// The leftmost action highlight box (a rounded square) in [action], the
/// row's first button.
Rect _firstBox(WidgetTester tester, Finder action) {
  final boxes =
      find
          .descendant(of: action, matching: find.byType(Material))
          .evaluate()
          .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)))
          .where(
            (r) =>
                (r.width - kMessageActionSize).abs() < 0.01 &&
                (r.height - kMessageActionSize).abs() < 0.01,
          )
          .toList()
        ..sort((a, b) => a.left.compareTo(b.left));
  expect(boxes, isNotEmpty, reason: 'no action box in $action');
  return boxes.first;
}

/// The first button of a row, named [tooltip].
Finder _rowOf(String tooltip) => findTooltip(tooltip).first;

void _expectOnEdge(WidgetTester tester, Finder action, Finder text) {
  expect(
    _firstBox(tester, action).left,
    moreOrLessEquals(tester.getRect(text).left, epsilon: 0.5),
    reason: 'the first action\'s box starts at the text\'s edge',
  );
}

/// TOOLS-38.6 + REG-247.4 (owner, 2026-11-11, B): the action rows under
/// Lookup's answers, Scribe's result, Sentence of the day and Forms &
/// synonyms, and Call's Report flag where it stands alone, started their
/// first box 8.5 px inside the text above them. They now line it up with the
/// text, as Chat, Draw and the Workshop do (DESIGN.md "Message
/// action rows").
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> seedProvider() async {
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
      ),
    );
  }

  ProviderContainer open([List<Override> extra = const []]) {
    final c = ProviderContainer(
      overrides: [
        ...extra,
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
        youdaoDictionaryServiceProvider.overrideWithValue(
          _NoDictionaryResult(),
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  testWidgets('TOOLS-38.6: Lookup\'s AI answer starts its Copy box at the '
      'answer\'s edge', (tester) async {
    await tester.runAsync(seedProvider);
    final c = open([dictionaryControllerProvider.overrideWith(_Lookup.new)]);
    await tester.runAsync(() => c.read(providersControllerProvider.future));
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await tester.pumpAndSettle();
    _expectOnEdge(
      tester,
      find.descendant(
        of: find.byType(LookupAnswerActions),
        matching: findTooltip('Copy'),
      ),
      find.textContaining('to fiddle', findRichText: true),
    );
  });

  testWidgets('TOOLS-38.6: Scribe\'s result starts its Copy box at the '
      'result\'s edge', (tester) async {
    await tester.runAsync(() async {
      await seedProvider();
      await SettingsRepo(db).setString(
        'scribe.history',
        jsonEncode([
          {
            'id': 'n1',
            'input': 'meeting notes',
            'output': 'We ship on Friday.',
            'modelRef': 'p1/m1',
          },
        ]),
      );
    });
    final c = open();
    await tester.runAsync(() => c.read(providersControllerProvider.future));
    await tester.pumpWidget(l10nProviderHost(c, const ScribeScreen()));
    await tester.pumpAndSettle();
    _expectOnEdge(
      tester,
      _rowOf('Copy'),
      find.textContaining('We ship on Friday.', findRichText: true).last,
    );
  });

  // Copy heads the row since XC-70.9 A (owner, 2026-11-25).
  testWidgets('TOOLS-38.6: Sentence of the day starts its Copy box at the '
      'sentence\'s edge', (tester) async {
    final d = DateTime.now();
    final today =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final settings = SettingsRepo(db);
    await tester.runAsync(() async {
      await settings.setString('dictionary.model', 'p/m');
      await settings.setString(
        'dictionary.dailySentence',
        jsonEncode({
          'day': today,
          'sentence': {'en': 'A sentence worth reading.', 'zh': '值得一读的句子。'},
        }),
      );
    });
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(settings),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(c, ExplorePanel(onPick: (_) {}), scaffold: true),
    );
    await tester.pumpAndSettle();
    _expectOnEdge(
      tester,
      _rowOf('Copy'),
      find
          .textContaining('A sentence worth reading.', findRichText: true)
          .first,
    );
  });

  testWidgets('TOOLS-38.6: Forms & synonyms starts its Report box at the '
      'block\'s edge', (tester) async {
    final c = open();
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        SingleChildScrollView(
          child: YoudaoResultCard(
            entry: const YoudaoEntry(
              word: 'assumption',
              direction: DictDirection.en2zh,
              definitions: ['n. 假设'],
              enrichment: WordEnrichment(
                synonyms: [
                  EnrichmentRow(
                    word: 'premise',
                    labelEn: 'noun',
                    labelZh: '名词',
                    noteEn: 'supports an argument',
                    noteZh: '论证的基础',
                  ),
                ],
              ),
            ),
            onPlayUrl: (_) async => true,
            onPhrase: (_) {},
            onEnrichReport: () {},
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forms & synonyms'));
    await tester.pumpAndSettle();
    _expectOnEdge(tester, _rowOf('Report'), find.text('Synonyms'));
  });

  group('Call', () {
    Future<void> pumpBubble(WidgetTester tester, CallTurn turn) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: l10nHost(
            SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: CallBubble(turn: turn),
              ),
            ),
            scaffold: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('REG-247.4: the lone Report under a line Redo struck through '
        'starts its box at the line\'s edge', (tester) async {
      await pumpBubble(
        tester,
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: 'A useful reply.',
          cancelled: true,
          modelRef: 'p1/m1',
        ),
      );
      expect(find.text('Hear again'), findsNothing);
      _expectOnEdge(
        tester,
        _rowOf('Report'),
        find.textContaining('A useful reply.', findRichText: true).first,
      );
    });

    testWidgets('REG-247.4: Report at the foot of the Pronunciation panel '
        'starts its box at the panel text\'s edge', (tester) async {
      await pumpBubble(
        tester,
        const CallTurn(
          id: 'u1',
          role: Role.user,
          text: 'Hello',
          pronCritique: PronCritique(words: [], overall: 'Clear overall.'),
        ),
      );
      await tester.tap(find.text('Pronunciation'));
      await tester.pumpAndSettle();
      _expectOnEdge(tester, _rowOf('Report'), find.text('Clear overall.'));
    });

    testWidgets('REG-247.4: Report at the foot of the Grammar panel starts '
        'its box at the panel text\'s edge', (tester) async {
      await pumpBubble(
        tester,
        const CallTurn(
          id: 'u1',
          role: Role.user,
          text: 'I want a coffee',
          reviewed: true,
          grammarScore: 100,
          grammarAlternatives: [
            GrammarAlternative(
              text: "I'd love a coffee.",
              note: 'Warmer, among friends.',
            ),
          ],
        ),
      );
      await tester.tap(find.text('Grammar'));
      await tester.pumpAndSettle();
      _expectOnEdge(
        tester,
        _rowOf('Report'),
        find.text('Other ways to say it'),
      );
    });
  });
}
