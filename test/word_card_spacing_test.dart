// The word card's one spacing rule (DESIGN.md, Lookup and Saved words; owner,
// 2026-12-01: "the padding between each section is not consistent, some too
// large some too small, we need to rearrange that", and "in lookup->saved
// words, "Forms & synonyms" should keep a proper padding with "Sources""):
// in Lookup's result, Saved words' card view and a word opened from Saved
// words' list, drawn in the whole app with real fonts, sections stand 16 px
// apart, a heading 8 px over its content and items 8 px apart, measured on
// what is drawn (a box's outline, a pill's outline, an example's rule, a
// row's highlight, a line of text), and Sources stands 16 px under Forms &
// synonyms.
import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/copy_button.dart' show MessageActions;
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/tooltip_finder.dart';

/// A word with every section: UK and US recordings, English and Chinese
/// meanings, five phrases (two rows of pills on a phone), two examples, a
/// Forms & synonyms block and two sources.
const _run = YoudaoEntry(
  word: 'run',
  direction: DictDirection.en2zh,
  ipaUk: '/rʌn/',
  ipaUs: '/rʌn/',
  audioUk: 'https://dict.youdao.com/dictvoice?audio=run&type=1',
  audioUs: 'https://dict.youdao.com/dictvoice?audio=run&type=2',
  entries: [
    SenseEntry(
      pos: 'v.',
      definitionEn: 'move at a speed faster than a walk',
      sources: [
        SourceAttribution(
          title: 'Collins (via Youdao)',
          url: 'https://www.collinsdictionary.com/dictionary/english/run',
          contribution: SourceContribution.dictionary,
        ),
      ],
    ),
    SenseEntry(pos: 'n.', definitionEn: 'an act or spell of running'),
  ],
  definitions: ['v. 跑；奔跑；经营', 'n. 跑步；一段时间'],
  phrases: [
    PhraseRef(head: 'run out of'),
    PhraseRef(head: 'in the long run'),
    PhraseRef(head: 'run into'),
    PhraseRef(head: 'run over'),
    PhraseRef(head: 'run a business'),
  ],
  examples: [
    ExamplePair(en: 'She runs every morning.', zh: '她每天早上跑步。'),
    ExamplePair(en: 'The trains run every hour.', zh: '火车每小时一班。'),
  ],
  enrichment: WordEnrichment(
    forms: [
      EnrichmentRow(
        word: 'ran',
        labelEn: 'past',
        labelZh: '过去式',
        noteEn: 'the past tense',
        noteZh: '形式一',
      ),
      EnrichmentRow(
        word: 'running',
        labelEn: 'present participle',
        labelZh: '现在分词',
        noteEn: 'the -ing form',
        noteZh: '形式二',
      ),
    ],
    synonyms: [
      EnrichmentRow(
        word: 'sprint',
        labelEn: 'verb',
        labelZh: '动词',
        noteEn: 'run fast over a short way',
        noteZh: '近义一',
      ),
    ],
    modelRef: 'p1/m1',
  ),
);

class _Youdao extends YoudaoDictionaryService {
  _Youdao() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      word == 'run' ? _run : null;
}

/// Answers nothing: the block is the entry's own.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const StreamDone(FinishReason.stop);
  }
}

/// A tall phone window, so the whole card shows, and a laptop's.
const _windows = [
  LayerWindow('390x2400', Size(390, 2400), TargetPlatform.android, 24, 16),
  LayerWindow('1280x2000', Size(1280, 2000), TargetPlatform.linux, 0, 0),
];

void main() {
  setUpAll(setUpLayerFonts);

  Future<LayerApp> open(WidgetTester tester, LayerWindow win, bool cards) =>
      pumpLayerApp(
        tester,
        win,
        overrides: [
          youdaoDictionaryServiceProvider.overrideWithValue(_Youdao()),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
        seed: (c) async {
          final settings = c.read(settingsRepoProvider);
          await settings.setString('dictionary.model', 'p1/m1');
          await settings.setBool('dictionary.savedWords.cardView', cards);
          await c
              .read(savedWordsRepoProvider)
              .upsert(
                SavedWord(
                  'run',
                  'en2zh',
                  DateTime(2026, 11, 30),
                  enrichment: jsonEncode(_run.enrichment!.toJson()),
                ),
              );
        },
      );

  AppLocalizations l10nOf(WidgetTester t) =>
      AppLocalizations.of(t.element(find.byType(Scaffold).first));

  /// The card's gaps under [scope], Forms & synonyms open, on what is drawn.
  Future<Map<String, double>> gaps(WidgetTester t, Finder scope) async {
    final l10n = l10nOf(t);
    Finder f(Finder x) => find.descendant(of: scope, matching: x);
    Rect at(Finder x, [int i = 0]) => t.getRect(x.at(i));
    await t.tap(f(find.text(l10n.dictionaryFormsSynonyms)));
    await settleLayerApp(t);
    final out = <String, double>{};
    void gap(String name, Rect above, Rect below) =>
        out[name] = below.top - above.bottom;
    final header = at(f(find.byType(HeadwordHeader)));
    final boxes = f(byTypeName('_DefSection'));
    final en = at(boxes, 0);
    final zh = at(boxes, 1);
    gap('header->English', header, en);
    gap('English->Chinese', en, zh);
    final title = at(
      find.descendant(
        of: boxes.at(0),
        matching: find.text(l10n.dictionarySectionEnglish),
      ),
    );
    final meanings = find.descendant(
      of: boxes.at(0),
      matching: find.byType(Row),
    );
    // Inside the 1 px outline: the box's own 16.
    out['box->title'] = title.top - en.top - 1;
    gap('title->first meaning', title, at(meanings, 0));
    gap('meaning->meaning', at(meanings, 0), at(meanings, 1));
    out['last meaning->box'] = en.bottom - 1 - at(meanings, 1).bottom;
    final phrases = at(f(find.text(l10n.dictionaryPhrases)));
    gap('Chinese->Phrases', zh, phrases);
    final pills = [
      for (final e in f(find.byType(RecentlyPill)).evaluate())
        t.getRect(
          find
              .descendant(
                of: find.byElementPredicate((x) => x == e),
                matching: find.byType(Material),
              )
              .first,
        ),
    ];
    final first = pills.reduce((a, b) => a.top < b.top ? a : b);
    final last = pills.reduce((a, b) => a.bottom > b.bottom ? a : b);
    gap('Phrases->pills', phrases, first);
    final second = pills.where((p) => p.top > first.bottom).toList();
    if (second.isNotEmpty) {
      final row = pills
          .where((p) => p.top < first.bottom)
          .map((p) => p.bottom)
          .reduce((a, b) => a > b ? a : b);
      out['pill row->pill row'] =
          second.map((p) => p.top).reduce((a, b) => a < b ? a : b) - row;
    }
    final examples = at(f(find.text(l10n.dictionaryExamples)));
    gap('pills->Examples', last, examples);
    final rules = [
      for (final e in f(byTypeName('_ExampleTile')).evaluate())
        t.getRect(find.byElementPredicate((x) => x == e)),
    ];
    gap('Examples->first example', examples, rules[0]);
    gap('example->example', rules[0], rules[1]);
    final fold = at(
      f(
        find.descendant(
          of: find.byType(FoldCard),
          matching: find.byType(Material),
        ),
      ),
    );
    gap('example->Forms & synonyms', rules[1], fold);
    gap('Forms & synonyms->Sources', fold, at(f(find.text(l10n.sourcesTitle))));
    // Inside the open Forms & synonyms card.
    Rect row(String word, String note) => t
        .getRect(
          find
              .ancestor(
                of: f(find.text(word)).first,
                matching: find.byType(InkWell),
              )
              .first,
        )
        .expandToInclude(at(f(find.text(note))));
    final dividers = [
      for (final e
          in find
              .descendant(
                of: find.byType(FoldCard),
                matching: find.byType(Divider),
              )
              .evaluate())
        t.getRect(find.byElementPredicate((x) => x == e)),
    ]..sort((a, b) => a.top.compareTo(b.top));
    final forms = at(f(find.text(l10n.dictionaryEnrichmentForms)));
    final synonyms = at(f(find.text(l10n.dictionaryEnrichmentSynonyms)));
    final ran = row('ran', '形式一');
    final running = row('running', '形式二');
    final sprint = row('sprint', '近义一');
    gap('divider->Forms', dividers[0], forms);
    gap('Forms->first row', forms, ran);
    gap('row->row', ran, running);
    gap('last Forms row->divider', running, dividers[1]);
    gap('divider->Synonyms', dividers[1], synonyms);
    gap('Synonyms->first row', synonyms, sprint);
    // Lookup's Report row sits right under the block, as under an AI
    // answer; Saved words has none: the card's own 16 close it.
    final report = find.descendant(
      of: find.byType(FoldCard),
      matching: find.byType(MessageActions),
    );
    if (report.evaluate().isEmpty) {
      out['last row->card'] = fold.bottom - sprint.bottom;
    } else {
      out['last row->Report row'] = at(report).top - sprint.bottom;
    }
    return out;
  }

  /// The rule's value for every gap [gaps] names.
  const want = {
    'header->English': YoudaoResultCard.sectionGap,
    'English->Chinese': YoudaoResultCard.sectionGap,
    'box->title': AppSpacing.md,
    'title->first meaning': YoudaoResultCard.headingGap,
    'meaning->meaning': YoudaoResultCard.itemGap,
    'last meaning->box': AppSpacing.md,
    'Chinese->Phrases': YoudaoResultCard.sectionGap,
    'Phrases->pills': YoudaoResultCard.headingGap,
    'pill row->pill row': YoudaoResultCard.itemGap,
    'pills->Examples': YoudaoResultCard.sectionGap,
    'Examples->first example': YoudaoResultCard.headingGap,
    'example->example': YoudaoResultCard.itemGap,
    'example->Forms & synonyms': YoudaoResultCard.sectionGap,
    'Forms & synonyms->Sources': YoudaoResultCard.sectionGap,
    'divider->Forms': AppSpacing.md,
    'Forms->first row': YoudaoResultCard.headingGap,
    'row->row': YoudaoResultCard.itemGap,
    'last Forms row->divider': YoudaoResultCard.sectionGap,
    'divider->Synonyms': YoudaoResultCard.sectionGap,
    'Synonyms->first row': YoudaoResultCard.headingGap,
    'last row->card': AppSpacing.md,
    'last row->Report row': 0,
  };

  void check(String screen, Map<String, double> measured) {
    expect(YoudaoResultCard.sectionGap, 16);
    expect(YoudaoResultCard.headingGap, 8);
    expect(YoudaoResultCard.itemGap, 8);
    for (final MapEntry(:key, :value) in measured.entries) {
      expect(
        value,
        closeTo(want[key]!, layerTolerance),
        reason: '$screen: $key should be ${want[key]} px (measured: $measured)',
      );
    }
  }

  for (final win in _windows) {
    group('${win.name}:', () {
      testWidgets("Lookup's result", (tester) async {
        final app = await open(tester, win, true);
        await app.go(tester, '/tools/dictionary');
        unawaited(
          app.container
              .read(dictionaryControllerProvider.notifier)
              .lookup('run'),
        );
        await settleLayerApp(tester);
        final measured = await gaps(tester, find.byType(DictionaryScreen));
        expect(measured, contains('Forms & synonyms->Sources'));
        expect(measured, contains('last row->Report row'));
        check('Lookup', measured);
        await app.dispose(tester);
      });

      testWidgets("Saved words' card view", (tester) async {
        final app = await open(tester, win, true);
        await app.go(tester, '/tools/dictionary');
        await tester.tap(
          findTooltip(l10nOf(tester).dictionarySavedWordsTitle).first,
        );
        await settleLayerApp(tester);
        final measured = await gaps(tester, find.byType(SavedWordsScreen));
        expect(measured, contains('last row->card'));
        check('Saved words card view', measured);
        await app.dispose(tester);
      });

      testWidgets("a word opened from Saved words' list", (tester) async {
        final app = await open(tester, win, false);
        await app.go(tester, '/tools/dictionary');
        await tester.tap(
          findTooltip(l10nOf(tester).dictionarySavedWordsTitle).first,
        );
        await settleLayerApp(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(ListTile),
            matching: find.text('run'),
          ),
        );
        await settleLayerApp(tester);
        final measured = await gaps(tester, byTypeName('_WordCard'));
        check('Saved words opened word', measured);
        await app.dispose(tester);
      });
    });
  }

  testWidgets('Sources is left out with its gap when no source links', (
    tester,
  ) async {
    expect(SourcesSection.shows(const []), isFalse);
    expect(
      SourcesSection.shows(const [
        SourceAttribution(
          title: 'Youdao',
          url: 'https://dict.youdao.com',
          contribution: SourceContribution.dictionary,
        ),
      ]),
      isTrue,
    );
  });
}
