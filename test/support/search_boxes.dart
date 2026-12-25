// Every search box in the app (DESIGN.md §4's One search box), each opened
// in its screen in the whole app shell with real fonts, with what stands
// above it and the first content under it, as drawn: for the box's height
// (test/search_box_height_test.dart) and the layer rule's gaps around it
// (test/search_box_layers_test.dart).
import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/library_page.dart';
import 'package:buddy/features/agents/mcp_server_picker.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/agents/workshop/session_attach_picker.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/font_picker_sheet.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import 'layer_rule_app.dart';
import 'layer_spacing_app.dart'
    show completeInLayerApp, segmentedOutline, topBarRect;
import 'tooltip_finder.dart';

/// A search box: where it is, how it is opened (the field it draws), the
/// layer it stands under and the first content under it, both as drawn.
typedef SearchBoxCase = ({
  String name,
  String route,
  Future<Finder> Function(WidgetTester t, LayerApp app) open,

  /// The layer above it, as drawn: the top bar, a control row, a sheet's
  /// title or a drawer's title row.
  Rect Function(WidgetTester t, LayerWindow win) above,

  /// The first thing drawn under it: a card's outline, a row's highlight, a
  /// line of text, a control row.
  Rect Function(WidgetTester t, Rect box) below,

  /// The layer rule's gap above it (DESIGN.md §4): 8, or 4 under a sheet
  /// header's 48 px touch row of buttons, which stays above Search
  /// (LAYOUT-3 A).
  double aboveGap,

  /// The layer rule's gap under it: 16 to content, 8 to a control row under
  /// it.
  double belowGap,
});

/// The search box's drawn outline: its decorator's box.
Rect searchBoxRect(WidgetTester t, Finder field) => t.getRect(
  find.descendant(of: field, matching: find.byType(InputDecorator)).first,
);

class _Call extends CallController {
  @override
  CallState build() => CallState(
    turns: [
      CallTurn(id: 't0', role: Role.user, text: 'Can we talk about travel?'),
      CallTurn(
        id: 't1',
        role: Role.assistant,
        text: 'Of course! Where would you like to go this summer?',
      ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

class _Ocr extends OcrToolController {
  @override
  OcrToolState build() => OcrToolState(
    entries: [
      OcrEntry(
        id: 'old',
        imageBytes: base64Decode(_png),
        blocks: const [
          ['Opening hours 9-18'],
        ],
        phase: OcrPhase.done,
      ),
    ],
  );
}

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

const _provider = ent.Provider(
  id: 'p1',
  name: 'Test',
  kind: ProviderKind.openai,
  baseUrl: 'https://example.test',
  extraHeaders: {},
  keyRef: 'k1',
  enabled: true,
);

/// The overrides every search box's screen opens with: a call that never
/// starts, an OCR tool with one picture read, two system fonts.
List<Override> searchBoxOverrides() => [
  callProvider.overrideWith(_Call.new),
  ocrReadinessProvider.overrideWithValue(
    const AsyncData(ModelReadinessState.ready()),
  ),
  ocrServiceProvider.overrideWithValue(
    OcrService(resolveModel: () async => null),
  ),
  ocrToolControllerProvider.overrideWith(_Ocr.new),
  systemFontsProvider.overrideWith(
    (ref) async => const [
      SystemFont('DejaVu Sans'),
      SystemFont('Noto Sans CJK SC', hasChinese: true),
    ],
  ),
];

/// Something in every list with a search, at Text size [textSize] in
/// [language]: recent lookups and cities, a saved word, a translation, a
/// note, a skill, an agent, a chat, a Workshop session, a drawing and a
/// call.
Future<void> Function(ProviderContainer) searchBoxSeed({
  double textSize = 14,
  String language = 'en',
}) => (container) async {
  final settings = container.read(settingsRepoProvider);
  await settings.setDouble('ui.textSize', textSize);
  await settings.setString('ui.language', language);
  await settings.setString(
    'dictionary.recentLookups',
    jsonEncode(['water', 'ripple', 'compose']),
  );
  await settings.setString(
    'weather.recentCities',
    jsonEncode([
      {'name': 'Paris', 'countryCode': 'FR', 'lat': 48.85, 'lon': 2.35},
      {'name': 'Tokyo', 'countryCode': 'JP', 'lat': 35.68, 'lon': 139.7},
    ]),
  );
  await settings.setString(
    'translate.history',
    jsonEncode([
      {'id': '1', 'src': 'Good morning', 'tgt': '早上好'},
    ]),
  );
  await settings.setString(
    'scribe.history',
    jsonEncode([
      {'id': 'a', 'input': 'Meeting notes.', 'title': 'Trip meeting'},
    ]),
  );
  await container
      .read(savedWordsRepoProvider)
      .upsert(SavedWord('apple', 'en2zh', DateTime(2026, 11, 24, 10)));
  final agents = container.read(agentRepoProvider);
  await agents.upsertSkill(
    const Skill(
      id: 'notes',
      name: 'Notes',
      description: 'Keeps notes short.',
      instructions: 'Keep.',
    ),
  );
  await agents.upsert(
    const Agent(
      id: 'tutor',
      name: 'Tutor',
      surface: AgentSurface.chat,
      description: 'Explains step by step.',
      systemPrompt: 'Explain.',
    ),
  );
  final sessions = container.read(sessionRepoProvider);
  for (final (id, kind, title) in [
    ('c1', SessionKind.chat, 'Boat questions'),
    ('w1', SessionKind.workshop, 'Cooking agent'),
  ]) {
    await sessions.upsertSession(
      SessionRow(
        id: id,
        kind: kind,
        title: title,
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    for (final (i, role, text) in const [
      (0, Role.user, 'How long does a ferry to the island take?'),
      (1, Role.assistant, 'About forty minutes, every hour from the pier.'),
    ]) {
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-$i',
          sessionId: id,
          createdAt: i,
          message: Message(role: role, parts: [TextPart(text)]),
        ),
      );
    }
  }
  // A reply with code long enough to show whole in its panel.
  await sessions.upsertSession(
    SessionRow(
      id: 'c3',
      kind: SessionKind.chat,
      title: 'Code',
      defaultModelRef: 'p1/m1',
      createdAt: 0,
      updatedAt: 0,
    ),
  );
  await sessions.insertMessage(
    StoredMessage(
      id: 'c3-0',
      sessionId: 'c3',
      createdAt: 0,
      message: Message(
        role: Role.assistant,
        parts: [
          TextPart(
            '```text\n${[for (var i = 1; i <= 20; i++) 'line $i'].join('\n')}'
            '\n```',
          ),
        ],
      ),
    ),
  );
  final db = container.read(appDatabaseProvider);
  await db.customStatement(
    'INSERT INTO attachments (id, path, mime, bytes, created_at, '
    "ref_count) VALUES ('f1', 'data:image/png;base64,$_png', "
    "'image/png', 1, 0, 4)",
  );
  await container
      .read(drawingsRepoProvider)
      .insert(
        Drawing(
          id: 'att0.d1',
          sessionId: 'd1',
          prompt: 'A kite',
          modelRef: 'p1/m2',
          attachmentId: 'f1',
          createdAt: 0,
          request: const {'prompt': 'A kite', 'n': 1},
        ),
      );
  await container
      .read(callRepoProvider)
      .saveSession(
        sessionId: 's1',
        language: 'en',
        turns: [CallTurn(id: 'u-s1', role: Role.user, text: 'Hello there')],
      );
};

final _sheet = find.byType(AppPickerSheet);
Finder _inSheet(Finder f) => find.descendant(of: _sheet, matching: f);
BuildContext _host(WidgetTester t) => t.element(find.byType(Scaffold).first);
AppLocalizations _l10n(WidgetTester t) => AppLocalizations.of(_host(t));

Finder _field(Finder of) =>
    find.descendant(of: of, matching: find.byType(TextField));

Rect _rectOf(WidgetTester t, Element e) =>
    t.getRect(find.byElementPredicate((x) => x == e));

/// The topmost of [finder]'s matches whose top is at or under [box]'s
/// bottom.
Rect _firstUnder(WidgetTester t, Finder finder, Rect box) {
  final rects = [
    for (final e in finder.evaluate()) _rectOf(t, e),
  ].where((r) => r.top >= box.bottom - 0.5 && r.height > 0).toList();
  expect(rects, isNotEmpty, reason: 'nothing under the box: $finder');
  rects.sort((a, b) => a.top.compareTo(b.top));
  return rects.first;
}

/// The screen [type]'s own top bar.
Rect _barOf(WidgetTester t, Type type) => t.getRect(
  find.descendant(of: find.byType(type), matching: find.byType(AppBar)).first,
);

/// A sheet's header as drawn, as one box: its title, a subtitle or detail,
/// and the 48 px touch row of its buttons where it has any, which stays
/// above Search (LAYOUT-3 A).
Rect _headerText(WidgetTester t) {
  final parts = find.descendant(
    of: _inSheet(find.byType(AppPickerHeader)),
    matching: find.byWidgetPredicate(
      (w) => w is Text || w is IconButton || w is ButtonStyleButton,
    ),
  );
  return [
    for (final e in parts.evaluate()) _rectOf(t, e),
  ].reduce((a, b) => a.expandToInclude(b));
}

/// A sheet header's row with its buttons: their 48 px touch row, which
/// stays above Search (LAYOUT-3 A).
Rect _headerRow(WidgetTester t, LayerWindow _) => t.getRect(
  find
      .descendant(
        of: _inSheet(find.byType(AppPickerHeader)),
        matching: find.byType(Row),
      )
      .first,
);

/// Scrolls the list holding [item] to its start: a card list opens on its
/// newest card.
Future<void> _listTop(WidgetTester t, Finder item) async {
  final scrollable = t.state<ScrollableState>(
    find.ancestor(of: item, matching: find.byType(Scrollable)).first,
  );
  scrollable.position.jumpTo(scrollable.position.minScrollExtent);
  await settleLayerApp(t);
}

/// The list search, opened from its screen's top-bar Search where the field
/// shows only then.
Future<Finder> _toggled(WidgetTester t, [Type? screen]) async {
  final toggle = screen == null
      ? find.byType(HistorySearchToggle)
      : find.descendant(
          of: find.byType(screen),
          matching: find.byType(HistorySearchToggle),
        );
  if (find.byType(HistorySearchField).evaluate().isEmpty) {
    await t.tap(toggle.first);
    await settleLayerApp(t);
  }
  return _field(find.byType(HistorySearchField));
}

Future<Finder> _drawer(WidgetTester t) async {
  await t.tap(findTooltip(_l10n(t).chatHistory).first);
  await settleLayerApp(t);
  return _field(find.byType(HistorySearchField));
}

Future<Finder> _sheetField(WidgetTester t) async {
  await settleLayerApp(t);
  return _field(_sheet).first;
}

/// A History drawer's title row: its title and its button's target.
Rect _drawerTitleRow(WidgetTester t, LayerWindow _) {
  final page = find.byType(HistoryDrawerPage);
  final title = t.getRect(
    find.descendant(of: page, matching: find.byType(WholeWordsText)).first,
  );
  final action = t.getRect(
    find.descendant(of: page, matching: find.byType(IconButton)).first,
  );
  return title.expandToInclude(action);
}

/// A History drawer's first row's highlight.
Rect _drawerRow(WidgetTester t, Rect box) => _firstUnder(
  t,
  find.descendant(
    of: find.descendant(
      of: find.byType(HistoryDrawerPage),
      matching: find.byType(ListView),
    ),
    matching: find.byType(InkWell),
  ),
  box,
);

/// The first message of a conversation as drawn: its topmost fill (a prompt
/// bubble's) or line of text (REG-312.6 A).
Rect _firstMessage(WidgetTester t, Rect box) {
  final rows = find.byType(AutoScrollTag);
  final first = _firstUnder(t, rows, box);
  final tag = rows.evaluate().firstWhere((e) => _rectOf(t, e) == first);
  return _firstUnder(
    t,
    find.descendant(
      of: find.byElementPredicate((x) => x == tag),
      matching: find.byWidgetPredicate(
        (w) =>
            (w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                ((w.decoration as BoxDecoration).color?.a ?? 0) > 0) ||
            w is RichText,
      ),
    ),
    box,
  );
}

/// A conversation's find bar, opened from the top bar's Search.
Future<Finder> _findBar(WidgetTester t) async {
  await t.tap(findTooltip(_l10n(t).commonSearch).first);
  await settleLayerApp(t);
  return _field(find.byType(FindBar));
}

/// The first row's highlight in a sheet.
Rect _sheetRow(WidgetTester t, Rect box) =>
    _firstUnder(t, _inSheet(find.byType(InkWell)), box);

/// The first line of text, or row, in a sheet.
Rect _sheetLine(WidgetTester t, Rect box) => _firstUnder(
  t,
  _inSheet(find.byWidgetPredicate((w) => w is RichText || w is InkWell)),
  box,
);

/// A library page's first row's highlight (Agents, Skills), or the banner
/// over an empty one (MCP servers).
Rect _libraryRow(WidgetTester t, Rect box) => _firstUnder(
  t,
  find.descendant(
    of: find.byType(LibraryPage),
    matching: find.byWidgetPredicate(
      (w) => w is ListTile || w is SettingsInfoBanner,
    ),
  ),
  box,
);

/// Every search box, as `test/search_box_height_test.dart` lists them.
final List<SearchBoxCase> searchBoxes = [
  (
    name: 'Lookup',
    route: '/tools/dictionary',
    open: (t, _) async => _field(find.byType(DictionaryScreen)).first,
    above: (t, _) => _barOf(t, DictionaryScreen),
    below: (t, _) => t.getRect(find.byType(RecentlyCard).first),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Saved words',
    route: '/tools/dictionary',
    open: (t, _) async {
      await t.tap(findTooltip(_l10n(t).dictionarySavedWordsTitle).first);
      await settleLayerApp(t);
      return _toggled(t, SavedWordsScreen);
    },
    above: (t, _) => _barOf(t, SavedWordsScreen),
    below: (t, box) => _firstUnder(
      t,
      find.descendant(
        of: find.byType(SavedWordsScreen),
        matching: find.byType(ListTile),
      ),
      box,
    ),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Weather',
    route: '/tools/weather',
    open: (t, _) async => _field(find.byType(WeatherScreen)).first,
    above: (t, _) => _barOf(t, WeatherScreen),
    below: (t, _) => t.getRect(find.byType(RecentlyCard).first),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Convert currency picker',
    route: '/tools/convert',
    open: (t, _) async {
      unawaited(
        showAppPickerSheet<String>(
          context: _host(t),
          builder: (_) => const CurrencyPicker(value: 'USD'),
        ),
      );
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    below: _sheetRow,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Translate',
    route: '/tools/translate',
    open: (t, _) => _toggled(t),
    above: (t, _) => [
      for (final e
          in find.byWidgetPredicate((w) => w is MenuPickerField).evaluate())
        _rectOf(t, e),
    ].reduce((a, b) => a.expandToInclude(b)),
    below: (t, box) => _firstUnder(t, byTypeName('_TextTranslationCard'), box),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'OCR',
    route: '/tools/ocr',
    open: (t, _) async {
      final field = await _toggled(t);
      await _listTop(t, find.byKey(const ValueKey('ocr-card-old')));
      return field;
    },
    above: (t, _) => _barOf(t, OcrScreen),
    below: (t, _) => t.getRect(find.byKey(const ValueKey('ocr-card-old'))),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Scribe',
    route: '/tools/summarize',
    open: (t, _) => _toggled(t),
    above: (t, _) => _barOf(t, ScribeScreen),
    below: (t, _) => t.getRect(find.byKey(const ValueKey('a'))),
    aboveGap: 8,
    belowGap: 16,
  ),
  for (final (name, route) in [
    ('Chat History', '/'),
    ('Draw History', '/draw'),
    ('Call History', '/call'),
  ])
    (
      name: name,
      route: route,
      open: (t, _) => _drawer(t),
      above: _drawerTitleRow,
      below: _drawerRow,
      aboveGap: 8,
      belowGap: 16,
    ),
  (
    name: 'Workshop History',
    route: '/workshop',
    open: (t, app) async {
      app.container
          .read(workshopTabProvider.notifier)
          .open(const WorkshopRequest(sessionId: 'w1'));
      await settleLayerApp(t);
      return _drawer(t);
    },
    above: _drawerTitleRow,
    below: _drawerRow,
    aboveGap: 8,
    belowGap: 16,
  ),
  for (final (name, route) in [
    ('Agents', '/settings/agents'),
    ('Skills', '/settings/skills'),
    ('MCP servers', McpServersScreen.route),
  ])
    (
      name: name,
      route: route,
      open: (t, _) async => _field(find.byType(AgentsSearchRow)),
      above: (t, _) => t.getRect(
        find
            .descendant(
              of: find.byType(LibraryPage),
              matching: find.byType(AppBar),
            )
            .first,
      ),
      below: _libraryRow,
      aboveGap: 8,
      belowGap: 16,
    ),
  (
    name: 'Model picker',
    route: '/tools/translate',
    open: (t, _) async {
      await t.tap(find.text('GPT Test').first);
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    // The group chips, a control row: 8 px (the layer rule).
    below: (t, box) => _firstUnder(
      t,
      find.ancestor(
        of: _inSheet(byTypeName('_ChipRenderWidget')),
        matching: find.byType(Ink),
      ),
      box,
    ),
    aboveGap: 8,
    belowGap: 8,
  ),
  (
    name: 'Font picker',
    route: '/settings',
    open: (t, _) async {
      unawaited(showFontPicker(_host(t)));
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    below: _sheetRow,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Skill picker',
    route: '/settings',
    open: (t, _) async {
      unawaited(showSkillPicker(_host(t)));
      return _sheetField(t);
    },
    above: _headerRow,
    below: _sheetRow,
    aboveGap: 4,
    belowGap: 16,
  ),
  (
    name: 'MCP server picker',
    route: '/settings',
    open: (t, _) async {
      unawaited(showMcpServerPicker(_host(t)));
      return _sheetField(t);
    },
    above: _headerRow,
    below: _sheetLine,
    aboveGap: 4,
    belowGap: 16,
  ),
  (
    name: "Chat's Skills sheet",
    route: '/settings',
    open: (t, _) async {
      unawaited(
        showSkillsSheet(
          _host(t),
          SkillsSheetConfig(
            choice: SkillChoice.none,
            hint: 'Turned-on skills are sent with every message.',
            onChanged: (_, _) {},
            onReset: () {},
          ),
        ),
      );
      return _sheetField(t);
    },
    above: _headerRow,
    below: _sheetLine,
    aboveGap: 4,
    belowGap: 16,
  ),
  (
    name: "Chat's MCP tools sheet",
    route: '/settings',
    open: (t, _) async {
      unawaited(
        showMcpToolsSheet(
          _host(t),
          selected: const {},
          incognito: false,
          onChanged: (_, _) {},
        ),
      );
      return _sheetField(t);
    },
    above: _headerRow,
    below: _sheetLine,
    aboveGap: 4,
    belowGap: 16,
  ),
  (
    name: 'Workshop session picker',
    route: '/settings',
    open: (t, _) async {
      final widgetRef = t.allElements.whereType<WidgetRef>().first;
      unawaited(pickSessionAttachment(_host(t), widgetRef));
      return _sheetField(t);
    },
    // Its tabs, a control row over Search.
    above: (t, _) => t.getRect(_inSheet(find.byType(TabBar)).first),
    below: _sheetRow,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Browse models',
    route: '/settings',
    open: (t, _) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(t),
          builder: (_) => BrowseModelsDialog(
            provider: _provider,
            existing: const {},
            fetch: (_) async => ['gpt-4o', 'gpt-4o-mini'],
            onAdd: (_) async {},
          ),
        ),
      );
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    below: (t, box) => _firstUnder(t, _inSheet(find.byType(ListTile)), box),
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    // A speech provider's Browse, some of its models hidden until Show all,
    // which sits in the box (owner, 2026-11-15, BROWSE-1 A); its STT/TTS
    // tabs a control row under the box.
    name: 'Browse models (Show all)',
    route: '/settings',
    open: (t, _) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(t),
          builder: (_) => BrowseModelsDialog.entries(
            provider: _provider,
            existing: const {},
            fetchEntries: (_) async => [
              BrowseModelEntry(apiName: 'whisper-1', kind: ModelKind.stt),
              BrowseModelEntry(apiName: 'tts-1', kind: ModelKind.tts),
              BrowseModelEntry(
                apiName: 'gpt-4o',
                kind: ModelKind.stt,
                primary: false,
              ),
            ],
            onAddEntry: (_) async => true,
          ),
        ),
      );
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    below: (t, box) => _firstUnder(t, _inSheet(find.byType(TabBar)), box),
    aboveGap: 8,
    belowGap: 8,
  ),
  (
    name: 'Backup history picker',
    route: '/settings',
    open: (t, _) async {
      unawaited(
        showBackupHistoryPicker(
          _host(t),
          title: 'Chats',
          entries: [
            {
              'id': 'c1',
              'kind': 'chat',
              'title': 'Boat questions',
              'bytes': 2048,
              'textBytes': 1024,
            },
          ],
          selected: const {},
          textOnly: const {},
        ),
      );
      return _sheetField(t);
    },
    above: (t, _) => _headerText(t),
    // Its control row, 8 px under it: Select all's circle and the Text
    // only chip's outline.
    below: (t, box) => _firstUnder(
      t,
      find.ancestor(
        of: _inSheet(byTypeName('_ChipRenderWidget')),
        matching: find.byType(Ink),
      ),
      box,
    ).expandToInclude(t.getRect(_inSheet(find.byType(RoundCheck)).first)),
    aboveGap: 8,
    belowGap: 8,
  ),
  (
    name: 'Chat find bar',
    route: '/',
    open: (t, app) async {
      await completeInLayerApp(
        t,
        app.container.read(chatControllerProvider.notifier).openSession('c1'),
      );
      await settleLayerApp(t);
      return _findBar(t);
    },
    above: (t, _) => topBarRect(t),
    below: _firstMessage,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Draw find bar',
    route: '/draw',
    open: (t, app) async {
      await completeInLayerApp(
        t,
        app.container.read(drawControllerProvider.notifier).openSession('d1'),
        shown: () => find.byType(AutoScrollTag).evaluate().isNotEmpty,
      );
      await settleLayerApp(t);
      return _findBar(t);
    },
    above: (t, _) => topBarRect(t),
    below: _firstMessage,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Call find bar',
    route: '/call',
    open: (t, _) => _findBar(t),
    above: (t, _) => topBarRect(t),
    below: _firstMessage,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    name: 'Workshop find bar',
    route: '/workshop',
    open: (t, app) async {
      app.container
          .read(workshopTabProvider.notifier)
          .open(const WorkshopRequest(sessionId: 'w1'));
      await settleLayerApp(t);
      return _findBar(t);
    },
    // Under 900 px its Conversation/Changes tabs take the top bar's place.
    above: (t, win) => win.size.width < 900
        ? segmentedOutline(t, find.byType(SegmentedButton<bool>))
        : topBarRect(t),
    below: _firstMessage,
    aboveGap: 8,
    belowGap: 16,
  ),
  (
    // A reply's code shown whole in its panel, searched.
    name: 'Code panel find bar',
    route: '/',
    open: (t, app) async {
      await completeInLayerApp(
        t,
        app.container.read(chatControllerProvider.notifier).openSession('c3'),
      );
      await settleLayerApp(t);
      await t.tap(find.byKey(const ValueKey('code-block-show-all')).first);
      await settleLayerApp(t);
      await t.tap(
        find.descendant(
          of: _sheet,
          matching: findTooltip(_l10n(t).commonSearch),
        ),
      );
      await settleLayerApp(t);
      return find.byKey(const ValueKey('code-panel-search'));
    },
    above: _headerRow,
    // The code's box, 8 px under the bar as under a picker's search.
    below: (t, box) => _firstUnder(
      t,
      _inSheet(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).border != null,
        ),
      ),
      box,
    ),
    aboveGap: 4,
    belowGap: 8,
  ),
];
