// The layer rule (DESIGN.md §4) in the picker sheets with a
// search: the model picker (its group chips, a drilled-in view and its
// results), the skill, MCP server, font and currency pickers, a chat's
// Skills and Tools sheets, the Workshop's session picker (its tabs above the
// search), Browse models and the backup history picker (its control row
// under the search); and in sheets with no search, whose bare title plays
// the top bar's part, the first content 16 px under it (owner, 2026-11-25,
// XC-70.1 A): Convert's Category and Unit sheets and Weather's Air quality
// source, and (XC-70 line 18) the Draw agent's choice sheet, the agent avatar,
// the Workshop's Choose target, the voice picker, a local model's details,
// an attached session, a tool step's details (its Input | Output switch 8 px
// under the status line and each tab's first content 16 px under the switch:
// XC-71.12 A), Chat's outline and the pill editor; and (XC-71.14 A) the
// picture text sheets, their Copy and Read 8 px under the title and the text
// 16 px under them. Share's list is the owner's named exception (CHAT-33
// line 4). Each is raised in the whole app shell with real fonts
// at 1920×1080, 1280×800 and on a 390×844 phone, and its gaps are measured
// on the visible boxes: the search field's outline, a chip's outline, the
// tabs' line and the first row's highlight or the first line of content.
import 'dart:async';

import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/draw_agent_settings_editor.dart';
import 'package:buddy/features/agents/mcp_server_picker.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/agents/workshop/attached_session_chip.dart';
import 'package:buddy/features/agents/workshop/session_attach_picker.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/font_picker_sheet.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/features/translate/picture_text_sheet.dart';
import 'package:buddy/features/weather/weather_aqi_sheet.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/app_text_area.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/layer_spacing_app.dart' show completeInLayerApp;
import 'support/tooltip_finder.dart';

Future<void> _seed(ProviderContainer container) async {
  final agents = container.read(agentRepoProvider);
  await agents.upsertSkill(
    const Skill(
      id: 'notes',
      name: 'Notes',
      description: 'Keeps notes short.',
      instructions: 'Keep.',
    ),
  );
  await agents.upsertSkill(
    const Skill(
      id: 'cite',
      name: 'Cite sources',
      description: 'Adds sources.',
      instructions: 'Cite.',
    ),
  );
  final sessions = container.read(sessionRepoProvider);
  for (final (id, title) in [('c1', 'Boat questions'), ('c2', 'Trip plan')]) {
    await sessions.upsertSession(
      SessionRow(
        id: id,
        kind: SessionKind.chat,
        title: title,
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
  }
}

/// The open sheet.
final _sheet = find.byType(AppPickerSheet);

Finder _inSheet(Finder finder) => find.descendant(of: _sheet, matching: finder);

/// The sheet's search field: its first text field.
Rect _search(WidgetTester tester) =>
    rectOf(tester, _inSheet(find.byType(TextField)));

/// The drawn outlines of the sheet's chips (each chip's ink, which its
/// 1 px outline is painted on, inside its 48 px touch area), as one box over
/// all their runs.
Rect _chips(WidgetTester tester) {
  final chips = _inSheet(byTypeName('_ChipRenderWidget'));
  return [
    for (var i = 0; i < chips.evaluate().length; i++)
      tester.getRect(
        find.ancestor(of: chips.at(i), matching: find.byType(Ink)).first,
      ),
  ].reduce((a, b) => a.expandToInclude(b));
}

/// The gap between the first two runs of the sheet's chips, on their drawn
/// outlines, or null while they fit one run.
double? _chipRunGap(WidgetTester tester) {
  final chips = _inSheet(byTypeName('_ChipRenderWidget'));
  final rects = [
    for (var i = 0; i < chips.evaluate().length; i++)
      tester.getRect(
        find.ancestor(of: chips.at(i), matching: find.byType(Ink)).first,
      ),
  ]..sort((a, b) => a.top.compareTo(b.top));
  final first = rects.first;
  final below = rects.where((r) => r.top >= first.bottom).toList();
  if (below.isEmpty) return null;
  final firstRunBottom = rects
      .where((r) => r.top < first.bottom)
      .map((r) => r.bottom)
      .reduce((a, b) => a > b ? a : b);
  return below.first.top - firstRunBottom;
}

/// A sheet's gaps from its search field down: to [first] (the first row's
/// highlight or the first line of content), and the field's sides.
Map<String, double> _searchGaps(WidgetTester tester, Rect first) {
  final sheet = rectOf(tester, _sheet);
  final search = _search(tester);
  return {
    'search->first': first.top - search.bottom,
    'search start': search.left - sheet.left,
    'search end': sheet.right - search.right,
  };
}

/// A context in the app's navigator, to raise a sheet from.
BuildContext _host(WidgetTester tester) =>
    tester.element(find.byType(Scaffold).first);

/// The header's text, as one box: its title, and a subtitle or detail.
Rect _headerText(WidgetTester tester) {
  final texts = find.descendant(
    of: _inSheet(find.byType(AppPickerHeader)),
    matching: find.byType(Text),
  );
  return [
    for (final e in texts.evaluate()) tester.getRect(find.byWidget(e.widget)),
  ].reduce((a, b) => a.expandToInclude(b));
}

/// A sheet with no search: its bare header text (the box 'title->next'
/// measures) to [first], and [first]'s sides.
Map<String, double> _titleGaps(WidgetTester tester, Rect first) => {
  'title->first': first.top - _headerText(tester).bottom,
};

/// A picture's text sheet (PictureTextSheet: the OCR tool's Detected text,
/// a Translate picture's Translated text): its bare title to Copy's
/// highlight box, and that box to the text box.
Map<String, double> _pictureTextGaps(WidgetTester tester) {
  final sheet = find.byType(PictureTextSheet);
  final chip = rectOf(
    tester,
    find.descendant(of: sheet, matching: find.byType(InkWell)),
  );
  final text = rectOf(
    tester,
    find.descendant(of: sheet, matching: find.byType(AppTextArea)),
  );
  return {
    'title->chips': chip.top - _headerText(tester).bottom,
    'chips->text': text.top - chip.bottom,
  };
}

/// Opens a picture's text sheet titled by [title].
Future<void> _openPictureText(
  WidgetTester tester,
  String Function(AppLocalizations l10n) title, {
  String? localeId,
}) async {
  unawaited(
    showAppPickerSheet<void>(
      context: _host(tester),
      builder: (context) => PictureTextSheet(
        title: title(AppLocalizations.of(context)),
        text: 'Opening hours\n\nThe museum opens at nine every morning.',
        localeId: localeId,
      ),
    ),
  );
}

/// A tool step's details from its status line down (owner, 2026-11-27,
/// XC-71.12 A): the Input | Output switch's drawn outline (40 px inside its
/// 48 px box) 8 px under the status line, and the tab's first drawn
/// content (a line of text, a picture, or a code block's or notice's box)
/// 16 px under
/// the outline; the status line 16 px under the title, as before.
Map<String, double> _stepGaps(WidgetTester tester) {
  final status = tester.getRect(_inSheet(find.byType(Wrap)).first);
  final box = rectOf(
    tester,
    _inSheet(byTypeName('_SegmentedButtonRenderWidget<bool>')),
  );
  final outline = Rect.fromLTRB(
    box.left,
    box.top + 4,
    box.right,
    box.bottom - 4,
  );
  final drawn =
      [
          for (final e in _inSheet(
            find.byWidgetPredicate(
              (w) =>
                  w is RichText ||
                  w is Image ||
                  (w is DecoratedBox &&
                      w.decoration is BoxDecoration &&
                      ((w.decoration as BoxDecoration).color?.a ?? 0) > 0),
            ),
          ).evaluate())
            tester.getRect(find.byElementPredicate((x) => x == e)),
        ].where((r) => r.top >= outline.bottom - 0.5).toList()
        ..sort((a, b) => a.top.compareTo(b.top));
  return {
    ..._titleGaps(tester, status),
    'status->switch': outline.top - status.bottom,
    'switch->first': drawn.first.top - outline.bottom,
  };
}

/// Raises a tool step's details sheet on [step], and with [input] switches
/// it to its Input tab.
Future<void> _openStep(
  WidgetTester tester,
  ToolStep step, {
  bool input = false,
}) async {
  unawaited(
    showAppPickerSheet<void>(
      context: _host(tester),
      builder: (_) => McpToolStepDetails(step: step, fontSize: 14),
    ),
  );
  if (!input) return;
  await settleLayerApp(tester);
  await tester.tap(_inSheet(find.textContaining('Input')).first);
}

/// Opens Convert's Units tab and the picker field [index] in it: the
/// Category, then the From and To units.
Future<void> _openUnitsField(WidgetTester tester, int index) async {
  await tester.tap(find.text('Units'));
  await settleLayerApp(tester);
  await tester.tap(
    find
        .byWidgetPredicate(
          (w) => w.runtimeType.toString().startsWith('_PickerField<'),
        )
        .at(index),
  );
}

const _provider = ent.Provider(
  id: 'p1',
  name: 'Test',
  kind: ProviderKind.openai,
  baseUrl: 'https://example.test',
  extraHeaders: {},
  keyRef: 'k1',
  enabled: true,
);

/// A conversation of two messages, for the sheets that list one's prompts.
Future<void> _addConversation(
  WidgetTester tester,
  String id,
  SessionKind kind,
) async {
  final container = ProviderScope.containerOf(_host(tester));
  await tester.runAsync(() async {
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: id,
        kind: kind,
        title: 'Ferries',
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
  });
}

typedef _Sheet = ({
  String name,
  String route,
  Future<void> Function(WidgetTester tester) open,
  Map<String, double> Function(WidgetTester tester) measure,
  Map<String, double> want,
});

final _sheets = <_Sheet>[
  (
    name: 'Convert Category (no search)',
    route: '/tools/convert',
    open: (tester) => _openUnitsField(tester, 0),
    measure: (tester) =>
        _titleGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {'title->first': 16},
  ),
  (
    name: 'Convert Unit (no search)',
    route: '/tools/convert',
    open: (tester) => _openUnitsField(tester, 1),
    measure: (tester) =>
        _titleGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {'title->first': 16},
  ),
  (
    name: 'Air quality source (no search)',
    route: '/tools/weather',
    open: (tester) async {
      unawaited(AqiSettingsSheet.show(_host(tester)));
    },
    // The first choice card's outline.
    measure: (tester) =>
        _titleGaps(tester, rectOf(tester, _inSheet(byTypeName('ChoiceCard')))),
    want: {'title->first': 16},
  ),
  (
    name: 'Agent avatar (no search)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(pickAvatar(_host(tester)));
    },
    // The first emoji's highlight.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(InkWell)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Attached session (title, detail)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(
        showAttachedSessionPreview(
          _host(tester),
          name: 'Boat questions',
          detail: '2 turns',
          transcript: 'User: Where is the boat?\n\nAssistant: In the harbour.',
        ),
      );
    },
    // The first prompt's bubble.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(MessageBubble)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Tool step details (status line)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(tester),
          builder: (_) => const McpToolStepDetails(
            step: ToolStep(
              serverId: 's1',
              server: 'GitHub',
              tool: 'search_repositories',
              ok: true,
              output: 'Found 3 repositories.',
            ),
            fontSize: 14,
          ),
        ),
      );
    },
    // The status line: the server's name and the status badge.
    measure: (tester) =>
        _titleGaps(tester, tester.getRect(_inSheet(find.byType(Wrap)).first)),
    want: {'title->first': 16},
  ),
  (
    name: 'Tool step details (Markdown output)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        output: '# Ferry API\n\nUse **GET /ferries** to list sailings.',
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (JSON output)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        output: '{"ferry": "Island", "time": "06:10"}',
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (Python output)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        output: 'import os\n\ndef main():\n    return os.getcwd()',
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (picture only)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        // A 1×1 PNG.
        images: [
          ToolImage(
            data:
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
                '+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
            mime: 'image/png',
          ),
        ],
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (No output)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        output: '',
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (failed call)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: false,
        input: {'query': 'ferry', 'limit': 3},
        failure: 'timeout',
      ),
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Tool step details (Input table)',
    route: '/tools/convert',
    open: (tester) => _openStep(
      tester,
      const ToolStep(
        serverId: 's1',
        server: 'GitHub',
        tool: 'search_repositories',
        ok: true,
        input: {'query': 'ferry', 'limit': 3},
        output: 'Found 3 repositories.',
      ),
      input: true,
    ),
    measure: _stepGaps,
    want: {'title->first': 16, 'status->switch': 8, 'switch->first': 16},
  ),
  (
    name: 'Local model details (summary)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(tester),
          builder: (_) => const LocalModelDetailsSheet(
            title: 'SenseVoice',
            summary: 'Fast speech recognition on this device.',
            children: [Text('Size')],
          ),
        ),
      );
    },
    // The summary's first line.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(
        _inSheet(find.text('Fast speech recognition on this device.')),
      ),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Pill list editor (hint)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(
        showPillListEditorSheet(
          _host(tester),
          title: 'Edit recent',
          builder: (_) => PillListEditor(
            items: const [
              PillListItem(id: 'a', label: 'Paris'),
              PillListItem(id: 'b', label: 'Oslo'),
            ],
            onReorder: (_) {},
            onPinnedChanged: (_, _) {},
            onRemove: (_) {},
          ),
        ),
      );
    },
    // The first pill.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(byTypeName('_PillRow')).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Chat outline (prompts)',
    route: '/',
    open: (tester) async {
      await _addConversation(tester, 'o1', SessionKind.chat);
      final container = ProviderScope.containerOf(_host(tester));
      await completeInLayerApp(
        tester,
        container.read(chatControllerProvider.notifier).openSession('o1'),
      );
      await settleLayerApp(tester);
      await tester.tap(findTooltip('Outline'));
    },
    // The first prompt's row.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(ListTile)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Workshop target (choices)',
    route: '/workshop',
    open: (tester) async {
      await _addConversation(tester, 'o2', SessionKind.workshop);
      ProviderScope.containerOf(_host(tester))
          .read(workshopTabProvider.notifier)
          .open(const WorkshopRequest(sessionId: 'o2'));
      await settleLayerApp(tester);
      await tester.tap(findTooltip('Choose what to work on'));
    },
    // New agent's row.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(ListTile)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Voice (no search)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(showVoicePickerSheet(_host(tester)));
    },
    // The first voice's row.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(ListTile)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Draw agent choice (no search)',
    route: '/tools/convert',
    open: (tester) async {
      unawaited(
        Navigator.of(_host(tester)).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: SingleChildScrollView(
                child: DrawAgentSettingsEditor(
                  settings: const AgentSettings(),
                  modelRef: null,
                  onChanged: (_) {},
                  onModelChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await settleLayerApp(tester);
      await tester.tap(find.byKey(const ValueKey('draw-agent-model')));
    },
    // The first choice's row.
    measure: (tester) => _titleGaps(
      tester,
      tester.getRect(_inSheet(find.byType(ListTile)).first),
    ),
    want: {'title->first': 16},
  ),
  (
    name: 'Model picker (chips)',
    route: '/tools/translate',
    open: (tester) async {
      await tester.tap(find.text('GPT Test').first);
    },
    measure: (tester) {
      final search = _search(tester);
      final chips = _chips(tester);
      final row = rectOf(tester, _inSheet(byTypeName('_ModelPickerTile')));
      final sides = _searchGaps(tester, row);
      return {
        'search->chips': chips.top - search.bottom,
        'chips->first': row.top - chips.bottom,
        'search start': sides['search start']!,
        'search end': sides['search end']!,
      };
    },
    want: {
      'title->next': 8,
      'search->chips': 8,
      'chips->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    // Owner, 2026-11-24: wrapped, the group chips' rows stood too far apart.
    // Measured where they wrap (larger text on a phone).
    name: 'Model picker (chip rows)',
    route: '/tools/translate',
    open: (tester) async {
      await tester.tap(find.text('GPT Test').first);
    },
    measure: (tester) => {'chip rows': _chipRunGap(tester) ?? double.nan},
    want: {'chip rows': 8},
  ),
  (
    name: 'Model picker (By provider)',
    route: '/tools/translate',
    open: (tester) async {
      await tester.tap(find.text('GPT Test').first);
      await settleLayerApp(tester);
      await tester.tap(_inSheet(find.text('By provider')));
    },
    measure: (tester) =>
        _searchGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {'search->first': 16, 'search start': 16, 'search end': 16},
  ),
  (
    name: 'Model picker (results)',
    route: '/tools/translate',
    open: (tester) async {
      await tester.tap(find.text('GPT Test').first);
      await settleLayerApp(tester);
      await tester.enterText(_inSheet(find.byType(TextField)), 'gpt');
    },
    measure: (tester) => _searchGaps(
      tester,
      rectOf(tester, _inSheet(byTypeName('_ModelPickerTile'))),
    ),
    want: {
      'title->next': 8,
      'search->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    name: 'Skill picker',
    route: '/settings',
    open: (tester) async {
      unawaited(showSkillPicker(_host(tester)));
    },
    measure: (tester) =>
        _searchGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {'search->first': 16, 'search start': 16, 'search end': 16},
  ),
  (
    name: 'MCP server picker',
    route: '/settings',
    open: (tester) async {
      unawaited(showMcpServerPicker(_host(tester)));
    },
    measure: (tester) =>
        _searchGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {'search->first': 16, 'search start': 16, 'search end': 16},
  ),
  (
    name: 'Chat Skills',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showSkillsSheet(
          _host(tester),
          SkillsSheetConfig(
            choice: SkillChoice.none,
            hint: 'Turned-on skills are sent with every message.',
            onChanged: (_, _) {},
            onReset: () {},
          ),
        ),
      );
    },
    measure: (tester) => _searchGaps(
      tester,
      rectOf(
        tester,
        _inSheet(find.text('Turned-on skills are sent with every message.')),
      ),
    ),
    want: {'search->first': 16, 'search start': 16, 'search end': 16},
  ),
  (
    name: 'Chat Tools',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showMcpToolsSheet(
          _host(tester),
          selected: const {},
          incognito: false,
          onChanged: (_, _) {},
        ),
      );
    },
    measure: (tester) {
      // The hint, the first line of the sheet's content.
      final texts = _inSheet(find.byType(Text));
      final search = _search(tester);
      final first = tester
          .widgetList<Text>(texts)
          .map((t) => tester.getRect(find.byWidget(t)))
          .where((r) => r.top >= search.bottom)
          .reduce((a, b) => a.top <= b.top ? a : b);
      return _searchGaps(tester, first);
    },
    want: {'search->first': 16, 'search start': 16, 'search end': 16},
  ),
  (
    name: 'Font picker',
    route: '/settings',
    open: (tester) async {
      unawaited(showFontPicker(_host(tester)));
    },
    measure: (tester) =>
        _searchGaps(tester, rectOf(tester, _inSheet(find.byType(InkWell)))),
    want: {
      'title->next': 8,
      'search->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    name: 'Currency picker',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showAppPickerSheet<String>(
          context: _host(tester),
          builder: (_) => const CurrencyPicker(value: 'USD'),
        ),
      );
    },
    measure: (tester) => _searchGaps(
      tester,
      rectOf(
        tester,
        find.descendant(
          of: _inSheet(
            find.byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(
                    'currency-row-',
                  ),
            ),
          ),
          matching: find.byType(InkWell),
        ),
      ),
    ),
    want: {
      'title->next': 8,
      'search->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    name: 'Workshop session picker',
    route: '/settings',
    open: (tester) async {
      final ref = tester.element(find.byType(Scaffold).first);
      final widgetRef = tester.allElements.whereType<WidgetRef>().first;
      unawaited(pickSessionAttachment(ref, widgetRef));
    },
    measure: (tester) {
      final tabs = rectOf(tester, _inSheet(find.byType(TabBar)));
      final search = _search(tester);
      return {
        ..._searchGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
        'tabs->search': search.top - tabs.bottom,
      };
    },
    want: {
      'title->next': 8,
      'tabs->search': 8,
      'search->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    name: 'Browse models',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(tester),
          builder: (_) => BrowseModelsDialog(
            provider: _provider,
            existing: const {},
            fetch: (_) async => ['gpt-4o', 'gpt-4o-mini'],
            onAdd: (_) async {},
          ),
        ),
      );
    },
    measure: (tester) =>
        _searchGaps(tester, rectOf(tester, _inSheet(find.byType(ListTile)))),
    want: {
      'title->next': 8,
      'search->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  (
    name: 'Browse models (tabs)',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showAppPickerSheet<void>(
          context: _host(tester),
          builder: (_) => BrowseModelsDialog.entries(
            provider: _provider,
            existing: const {},
            fetchEntries: (_) async => [
              BrowseModelEntry(apiName: 'whisper-1', kind: ModelKind.stt),
              BrowseModelEntry(apiName: 'tts-1', kind: ModelKind.tts),
            ],
            onAddEntry: (_) async => true,
          ),
        ),
      );
    },
    measure: (tester) {
      final search = _search(tester);
      final tabs = rectOf(tester, _inSheet(find.byType(TabBar)));
      final row = rectOf(tester, _inSheet(find.byType(ListTile)));
      return {
        ..._searchGaps(tester, row),
        'search->tabs': tabs.top - search.bottom,
        'tabs->first': row.top - tabs.bottom,
      };
    },
    want: {
      'title->next': 8,
      'search->tabs': 8,
      'tabs->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
  // XC-71.14 A (owner, 2026-11-27): a picture's text sheets, the layer
  // rule's control row under a bare title: Copy and Read's highlight boxes
  // 8 px under it, the text box 16 px under them.
  (
    name: 'OCR Detected text',
    route: '/tools/ocr',
    open: (tester) => _openPictureText(tester, (l10n) => l10n.ocrDetectedText),
    measure: _pictureTextGaps,
    want: {'title->chips': 8, 'chips->text': 16},
  ),
  (
    name: 'Translate picture text',
    route: '/tools/translate',
    open: (tester) => _openPictureText(
      tester,
      (l10n) => l10n.translateTitleText,
      localeId: 'en',
    ),
    measure: _pictureTextGaps,
    want: {'title->chips': 8, 'chips->text': 16},
  ),
  (
    name: 'Backup history picker',
    route: '/settings',
    open: (tester) async {
      unawaited(
        showBackupHistoryPicker(
          _host(tester),
          title: 'Chats',
          entries: [
            for (final (id, title) in [
              ('c1', 'Boat questions'),
              ('c2', 'Trip'),
            ])
              {
                'id': id,
                'kind': 'chat',
                'title': title,
                'bytes': 2048,
                'textBytes': 1024,
              },
          ],
          selected: const {},
          textOnly: const {},
        ),
      );
    },
    measure: (tester) {
      final search = _search(tester);
      // The control row: Select all's circle and the Text only chip's
      // outline.
      final chips = _chips(
        tester,
      ).expandToInclude(rectOf(tester, _inSheet(find.byType(RoundCheck))));
      // The first item: its circle and its title's highlight.
      final name = _inSheet(find.text('Boat questions'));
      final title = rectOf(
        tester,
        find.ancestor(of: name, matching: find.byType(InkWell)),
      );
      final item = find.ancestor(of: name, matching: find.byType(Row)).last;
      final row = title.expandToInclude(
        rectOf(
          tester,
          find.descendant(of: item, matching: find.byType(RoundCheck)),
        ),
      );
      return {
        ..._searchGaps(tester, row),
        'search->chips': chips.top - search.bottom,
        'chips->first': row.top - chips.bottom,
      };
    },
    want: {
      'title->next': 8,
      'search->chips': 8,
      'chips->first': 16,
      'search start': 16,
      'search end': 16,
    },
  ),
];

Future<void> _check(
  WidgetTester tester,
  LayerWindow win,
  _Sheet sheet, {
  double textScale = 1,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final app = await pumpLayerApp(
    tester,
    win,
    seed: _seed,
    overrides: [
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.ready()),
      ),
      systemFontsProvider.overrideWith(
        (ref) async => const [
          SystemFont('DejaVu Sans'),
          SystemFont('Noto Sans CJK SC', hasChinese: true),
        ],
      ),
    ],
  );
  await app.go(tester, sheet.route);
  await sheet.open(tester);
  await settleLayerApp(tester);
  final sheetRect = rectOf(tester, _sheet);
  final header = find.descendant(
    of: _sheet,
    matching: find.byType(AppPickerHeader),
  );
  final gaps = sheet.measure(tester);
  if (header.evaluate().isNotEmpty) {
    // The title to the first layer under it (the search field, or the
    // session picker's tabs): 8 under a bare title; a header with buttons
    // is their 48 px row.
    final title = _headerText(tester);
    final next = _inSheet(
      find.byWidgetPredicate((w) => w is TextField || w is TabBar),
    );
    if (next.evaluate().isNotEmpty) {
      gaps['title->next'] = rectOf(tester, next).top - title.bottom;
    }
    gaps['title start'] = title.left - sheetRect.left;
  }
  expectLayerGaps(
    '${sheet.name} ${win.name}${textScale == 1 ? '' : ' x$textScale'}',
    gaps,
    sheet.want,
  );
  await app.dispose(tester);
}

/// Voice & speech's Voice sheet with read-aloud on a cloud model that has no
/// voices imported: its line takes the first voice row's place, 16 px under
/// the bare title, in line with it, at the start of the line, never centred
/// (owner, 2026-11-28, CALL-55.1 A; XC-70.1 A). In Chinese at 1280 px the
/// line fits one line, where a centring sheet would show it.
Future<void> _checkVoiceNoVoices(
  WidgetTester tester,
  LayerWindow win,
  String language,
) async {
  final app = await pumpLayerApp(
    tester,
    win,
    seed: (container) async {
      final settings = container.read(settingsRepoProvider);
      await settings.setString('ui.language', language);
      await container
          .read(providerRepoProvider)
          .upsertModel(
            const ent.Model(
              id: 'tts1',
              providerId: 'p1',
              apiName: 'gpt-4o-mini-tts',
              displayName: 'Mini TTS',
              kind: ModelKind.tts,
              caps: ent.ModelCapabilities(),
              tagIds: [],
            ),
          );
      await settings.setString(
        SpeechBackendResolver.kReadAloudModel,
        'p1/tts1',
      );
    },
  );
  await app.go(tester, '/tools/convert');
  unawaited(showVoicePickerSheet(_host(tester)));
  await settleLayerApp(tester);
  final l10n = AppLocalizations.of(tester.element(_sheet));
  expect(l10n.localeName, language);
  final text = _inSheet(find.byType(SettingsPathText));
  expect(
    tester.widget<SettingsPathText>(text).text,
    l10n.settingsVoiceNoVoicesImportedLong,
  );
  final sheet = rectOf(tester, _sheet);
  final line = rectOf(tester, text);
  final title = _headerText(tester);
  expectLayerGaps(
    'Voice (no voices) ${win.name} $language',
    {
      ..._titleGaps(tester, line),
      'title start': title.left - sheet.left,
      'line start': line.left - sheet.left,
    },
    {'title->first': 16, 'title start': 16, 'line start': 16},
  );
  await app.dispose(tester);
}

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in layerWindows) {
    for (final language in ['en', 'zh']) {
      testWidgets(
        '${win.name}: Voice (no voices, $language): title->first, '
        'title start, line start',
        (tester) => _checkVoiceNoVoices(tester, win, language),
      );
    }
  }

  for (final win in layerWindows) {
    group('${win.name}:', () {
      for (final sheet in _sheets.where(
        (s) => s.name != 'Model picker (chip rows)',
      )) {
        testWidgets(
          '${sheet.name}: ${sheet.want.keys.join(', ')}',
          (tester) => _check(tester, win, sheet),
        );
      }
    });
  }

  // The chips are placed by their outlines, which larger text makes taller
  // inside the same 48 px touch area. (At x2 on a phone the backup picker's
  // chip wraps under Select all, whose touch area then heads the row.)
  group('phone at larger text:', () {
    for (final (scale, names) in [
      (1.3, ['Model picker (chips)', 'Backup history picker']),
      (1.3, ['Model picker (chip rows)']),
      (2.0, ['Model picker (chips)', 'Model picker (chip rows)']),
    ]) {
      for (final sheet in _sheets.where((s) => names.contains(s.name))) {
        testWidgets(
          'x$scale ${sheet.name}: ${sheet.want.keys.join(', ')}',
          (tester) =>
              _check(tester, layerWindows.last, sheet, textScale: scale),
        );
      }
    }
  });
}
