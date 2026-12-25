import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// The servers set up here, as each language names them: one On, one Off,
/// one without its address, one without its key and one whose last ask
/// failed.
const _names = {
  'en': ['Notes', 'Archive', 'Personal server', 'Secure server', 'Offline'],
  'zh': ['笔记', '存档', '个人服务器', '安全服务器', '离线'],
};

/// A server the agent names that isn't set up here (REG-276.2).
const _missingId = 'mcp-77aa88bb99cc';

/// The editor [_pumpEditor] opened: its words, and each MCP row's name with
/// the line under it, in the editor's order.
typedef _Editor = ({AppLocalizations l10n, List<(String, String)> rows});

/// The agent editor on an agent with the six rows, [width] px wide at text
/// scale [scale]. A row's layout follows its width alone, so the view is
/// tall enough for every row to be built.
Future<_Editor> _pumpEditor(
  WidgetTester tester,
  String lang, {
  required double width,
  double scale = 1,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureKeyStoreProvider.overrideWithValue(_Keys()),
    ],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  tester.view.physicalSize = Size(width, 4000);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final l10n = lookupAppLocalizations(Locale(lang));
  final names = _names[lang]!;
  final agent = (await tester.runAsync(() async {
    for (var i = 0; i < names.length; i++) {
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: 'mcp-$i',
              title: names[i],
              url: i == 2 ? '' : 'https://server$i.invalid/mcp',
              authKind: i == 2 || i == 3
                  ? McpAuthKind.bearer
                  : McpAuthKind.none,
              status: i == 4
                  ? const McpServerStatus(error: 'network')
                  : McpServerStatus.unchecked,
              createdAt: DateTime(2026, 11, 1, i),
            ),
          );
    }
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    final saved = await c
        .read(agentLoaderProvider)
        .saveAgent(
          const Agent(
            id: 'row-agent',
            name: 'Research assistant',
            surface: AgentSurface.chat,
            settings: AgentSettings(
              tools: {
                'mcp:mcp-0': true,
                'mcp:mcp-1': false,
                'mcp:mcp-2': true,
                'mcp:mcp-3': true,
                'mcp:mcp-4': true,
                'mcp:$_missingId': true,
              },
            ),
          ),
        );
    await c.read(agentsProvider.future);
    return saved;
  }))!;
  final router = GoRouter(
    initialLocation: '/editor',
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const SizedBox(),
        routes: [
          GoRoute(
            path: 'editor',
            builder: (_, _) => AgentEditorScreen(agent: agent),
          ),
        ],
      ),
      GoRoute(
        path: '/settings/mcp/server/:id',
        builder: (_, s) =>
            Scaffold(body: Text('server page ${s.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        routerConfig: router,
        locale: Locale(lang),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await _settle(tester);
  return (
    l10n: l10n,
    rows: [
      (names[0], l10n.agentMcpServerOn),
      (names[1], l10n.agentMcpServerOff),
      (names[2], l10n.mcpSettingsStatusNeedsAddress),
      (names[3], l10n.mcpSettingsStatusNeedsKey),
      (names[4], l10n.mcpSettingsStatusError),
      (l10n.mcpAgentServerUnknown('99cc'), l10n.mcpAgentServerNotAdded),
    ],
  );
}

Finder _row(String name) => find.widgetWithText(ListTile, name);

Finder _toggle(String row) =>
    find.descendant(of: _row(row), matching: find.byType(AppSwitch));

Finder _button(String row, String tooltip) => find.descendant(
  of: _row(row),
  matching: find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
  ),
);

/// [text] in [row] as drawn.
RenderParagraph _drawn(WidgetTester tester, String row, String text) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.descendant(of: _row(row), matching: find.text(text)),
        matching: find.byType(RichText),
      ),
    );

/// How many lines [paragraph] takes.
int _lines(RenderParagraph paragraph) => paragraph
    .getBoxesForSelection(
      TextSelection(
        baseOffset: 0,
        extentOffset: paragraph.text.toPlainText().length,
      ),
    )
    .map((b) => b.top)
    .toSet()
    .length;

/// The colour [button]'s icon is painted in.
Color? _painted(WidgetTester tester, Finder button) => tester
    .widget<RichText>(
      find.descendant(of: button, matching: find.byType(RichText)),
    )
    .text
    .style
    ?.color;

/// [row]'s name and the line under it [line] are drawn whole.
void _expectWhole(WidgetTester tester, String row, String line, String at) {
  for (final text in [row, line]) {
    final drawn = _drawn(tester, row, text);
    expect(drawn.text.toPlainText(), text, reason: '$at $row');
    expect(drawn.didExceedMaxLines, isFalse, reason: '$at $row: "$text"');
  }
}

/// [row] as the owner chose where Edit and Remove beside its switch would
/// leave its text less than about 14 characters: they sit under the line
/// beneath the name, Edit then Remove, ending where the text ends; the
/// switch stays at the row's end, 16 px from the text, centred on the row.
void _expectUnder(
  WidgetTester tester,
  AppLocalizations l10n,
  String row,
  String line,
  String at,
) {
  final reason = '$at $row';
  final tile = tester.getRect(_row(row));
  final name = tester.getRect(
    find.descendant(of: _row(row), matching: find.text(row)),
  );
  final under = tester.getRect(
    find.descendant(of: _row(row), matching: find.text(line)),
  );
  final toggle = tester.getRect(_toggle(row));
  final edit = tester.getRect(_button(row, l10n.agentEditMcpServer));
  final remove = tester.getRect(_button(row, l10n.agentRemoveSkill));
  expect(edit.top, moreOrLessEquals(under.bottom), reason: reason);
  expect(remove.top, moreOrLessEquals(edit.top), reason: reason);
  expect(remove.left, moreOrLessEquals(edit.right), reason: reason);
  expect(remove.right, moreOrLessEquals(name.right), reason: reason);
  expect(edit.left, greaterThanOrEqualTo(name.left), reason: reason);
  expect(toggle.left, moreOrLessEquals(name.right + 16), reason: reason);
  expect(toggle.right, moreOrLessEquals(tile.right - 16), reason: reason);
  expect(toggle.center.dy, moreOrLessEquals(tile.center.dy), reason: reason);
  _expectWhole(tester, row, line, at);
  // Never cut: as many lines as it takes.
  expect(_drawn(tester, row, line).maxLines, isNull, reason: reason);
}

/// [row] as before the owner's answer, where its text has the room: the
/// switch, Edit and Remove side by side at the row's end, centred on it,
/// and the line under the name on one line.
void _expectBeside(
  WidgetTester tester,
  AppLocalizations l10n,
  String row,
  String line,
  String at,
) {
  final reason = '$at $row';
  final tile = tester.getRect(_row(row));
  final toggle = tester.getRect(_toggle(row));
  final edit = tester.getRect(_button(row, l10n.agentEditMcpServer));
  final remove = tester.getRect(_button(row, l10n.agentRemoveSkill));
  expect(edit.left, moreOrLessEquals(toggle.right), reason: reason);
  expect(remove.left, moreOrLessEquals(edit.right), reason: reason);
  expect(remove.right, moreOrLessEquals(tile.right - 16), reason: reason);
  for (final control in [toggle, edit, remove]) {
    expect(control.center.dy, moreOrLessEquals(tile.center.dy), reason: reason);
  }
  expect(_lines(_drawn(tester, row, line)), 1, reason: reason);
  _expectWhole(tester, row, line, at);
}

/// Where keyboard focus is: `Notes: switch`, or `Notes: Edit server` with
/// a button's tooltip.
String _focused() {
  final at = FocusManager.instance.primaryFocus?.context;
  if (at == null) return 'nothing';
  final tile = at.findAncestorWidgetOfExactType<ListTile>();
  final name = (tile?.title as Text?)?.data ?? '';
  if (at.findAncestorWidgetOfExactType<AppSwitch>() != null) {
    return '$name: switch';
  }
  final button = at.findAncestorWidgetOfExactType<IconButton>();
  return '$name: ${button?.tooltip ?? at.widget.runtimeType}';
}

/// The owner's REG-275 A (answered in chat, 2026-11-19): in the agent
/// editor's MCP SERVERS, where Edit and Remove beside a server's switch
/// would leave its text less than about 14 characters (every phone held
/// upright), they go under the text at the row's end, as on Settings ›
/// Agents; the switch stays at the row's end, and the line under the name
/// wraps, never cut. At x1.0, rows in a window wider than 600 px, a phone
/// on its side included, are unchanged, and no words are new. Every
/// row takes it: On, Off, Needs its address, Needs a key, Error, and a
/// server not added on this device in REG-276.2's greyed look.
///
/// The phone, threshold, 600 px x2.0, not-added and Chinese 360 px tests
/// fail at main 88d06d4c, where Edit and Remove sat beside the switch at
/// every width and the line under the name was cut after two lines: in
/// Chinese at 360 px, 在使用此智能体的对话中开启 and …关闭 both lost the 开启
/// and 关闭 that tell them apart. The tablet, order and controls tests pass
/// there too: they guard what the answer keeps.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final lang in ['en', 'zh']) {
    for (final width in [320.0, 360.0, 390.0, 412.0]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        final at = '$lang ${width.toInt()} px x$scale';
        testWidgets('REG-275 A $at: on a phone every row has Edit and Remove '
            'under its text, the switch at its end, its words whole', (
          tester,
        ) async {
          final e = await _pumpEditor(tester, lang, width: width, scale: scale);
          for (final (row, line) in e.rows) {
            _expectUnder(tester, e.l10n, row, line, at);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        });
      }
    }

    for (final (width, scales) in [
      (600.0, [1.0, 1.3]),
      (800.0, [1.0, 1.3, 2.0]),
      (1280.0, [1.0, 1.3, 2.0]),
    ]) {
      for (final scale in scales) {
        final at = '$lang ${width.toInt()} px x$scale';
        testWidgets('REG-275 A $at: on a tablet or desktop every row is '
            'unchanged, the switch, Edit and Remove beside its text', (
          tester,
        ) async {
          final e = await _pumpEditor(tester, lang, width: width, scale: scale);
          for (final (row, line) in e.rows) {
            _expectBeside(tester, e.l10n, row, line, at);
            // The two-line row's own height, as before (it grows only at
            // larger text, where its lines do).
            if (scale < 2) {
              expect(tester.getSize(_row(row)).height, 72, reason: '$at $row');
            }
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        });
      }
    }

    // The measure, as the card's prototype takes it: beside the switch, the
    // row's 32 px of padding, its 32 px icon, two 16 px gaps, the switch
    // counted as Material's 52 px and two 48 px buttons (244 px), then 14
    // characters of 14 px at the text scale. A row is the window less the
    // page's 16 px each side.
    for (final (scale, row) in [(1.0, 440.0), (1.3, 499.0), (2.0, 636.0)]) {
      testWidgets('REG-275 A $lang x$scale: Edit and Remove stay beside the '
          'switch in a ${row.toInt()} px row, about 14 characters left for '
          'the text; a pixel narrower, they go under it', (tester) async {
        for (final (width, under) in [(row + 32, false), (row + 31, true)]) {
          final at = '$lang ${width.toInt()} px x$scale';
          final e = await _pumpEditor(tester, lang, width: width, scale: scale);
          for (final (name, line) in e.rows) {
            (under ? _expectUnder : _expectBeside)(
              tester,
              e.l10n,
              name,
              line,
              at,
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('REG-275 A $lang 600 px x2.0: a 600 px window at twice the '
        'text size leaves its text under 14 characters too, so Edit and '
        'Remove go under it', (tester) async {
      final e = await _pumpEditor(tester, lang, width: 600, scale: 2);
      for (final (row, line) in e.rows) {
        _expectUnder(tester, e.l10n, row, line, '$lang 600 px x2.0');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    for (final width in [360.0, 390.0]) {
      testWidgets('REG-275 A $lang ${width.toInt()} px: the row of a server '
          "not added here keeps REG-276.2's look, Edit and Remove under its "
          'text, and Remove still removes it', (tester) async {
        final e = await _pumpEditor(tester, lang, width: width);
        final (name, line) = e.rows.last;
        _expectUnder(tester, e.l10n, name, line, '$lang $width');
        expect(_lines(_drawn(tester, name, line)), 1);
        expect(tester.widget<ListTile>(_row(name)).enabled, isFalse);
        final theme = Theme.of(tester.element(_row(name)));
        final toggle = tester.widget<AppSwitch>(_toggle(name));
        expect(toggle.value, isTrue, reason: "the agent's saved On");
        expect(toggle.onChanged, isNull);
        expect(
          toggle.activeTrackColor,
          theme.colorScheme.onSurface.withValues(alpha: 0.12),
        );
        final edit = _button(name, e.l10n.agentEditMcpServer);
        final remove = _button(name, e.l10n.agentRemoveSkill);
        expect(tester.widget<IconButton>(edit).onPressed, isNull);
        expect(_painted(tester, edit), theme.disabledColor);
        expect(tester.widget<IconButton>(remove).onPressed, isNotNull);
        expect(
          _painted(tester, remove),
          _painted(tester, _button(e.rows.first.$1, e.l10n.agentRemoveSkill)),
          reason: "Remove in an enabled row's colour",
        );
        await tester.tap(remove);
        await tester.pump();
        expect(_row(name), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('REG-275 A zh 360 px: 在使用此智能体的对话中开启 and …关闭 show in '
      'full, so 开启 and 关闭 tell the two rows apart', (tester) async {
    final e = await _pumpEditor(tester, 'zh', width: 360);
    for (final (row, line) in e.rows.take(2)) {
      final drawn = _drawn(tester, row, line);
      expect(drawn.didExceedMaxLines, isFalse, reason: line);
      expect(_lines(drawn), 1, reason: line);
      final word = drawn.getBoxesForSelection(
        TextSelection(baseOffset: line.length - 2, extentOffset: line.length),
      );
      expect(word, isNotEmpty, reason: '${line.substring(11)} drawn');
      for (final box in word) {
        expect(box.right, lessThanOrEqualTo(drawn.size.width + 0.01));
        expect(box.bottom, lessThanOrEqualTo(drawn.size.height + 0.01));
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final (lang, width, scale) in [
    ('en', 360.0, 1.0),
    ('zh', 320.0, 2.0),
    ('en', 1280.0, 1.0),
  ]) {
    final at = '$lang ${width.toInt()} px x$scale';
    testWidgets('REG-275 A $at: a screen reader and Tab reach each row\'s '
        'switch, then Edit, then Remove, wherever they sit', (tester) async {
      final semantics = tester.ensureSemantics();
      final e = await _pumpEditor(tester, lang, width: width, scale: scale);
      final l10n = e.l10n;
      final spoken = [
        for (final node in tester.semantics.simulatedAccessibilityTraversal())
          node.label.isNotEmpty ? node.label : node.tooltip,
      ];
      for (final (row, line) in e.rows) {
        final heard = spoken.indexOf('$row\n$line');
        expect(heard, isNot(-1), reason: '$at $row');
        expect(spoken.sublist(heard + 1, heard + 4), [
          l10n.agentUseMcpServer(row),
          l10n.agentEditMcpServer,
          l10n.agentRemoveSkill,
        ], reason: '$at $row');
      }
      // From Skills' Add, Tab reaches each control that works, in that
      // order: a server without its address or its key has its switch
      // locked (owner, 2026-11-21), and one not added here has only Remove.
      Focus.of(
        tester.element(find.text(l10n.agentAddFromLibrary).first),
      ).requestFocus();
      await tester.pump();
      final reached = <String>[];
      for (var i = 0; i < 14; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reached.add(_focused());
      }
      final names = [for (final (row, _) in e.rows) row];
      String sw(int i) => '${names[i]}: switch';
      String ed(int i) => '${names[i]}: ${l10n.agentEditMcpServer}';
      String rm(int i) => '${names[i]}: ${l10n.agentRemoveSkill}';
      expect(reached, [
        sw(0), ed(0), rm(0), //
        sw(1), ed(1), rm(1), //
        ed(2), rm(2), //
        ed(3), rm(3), //
        sw(4), ed(4), rm(4), //
        rm(5),
      ], reason: at);
      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('REG-275 A en 360 px: the switch, Edit and Remove work from '
      'their places', (tester) async {
    final e = await _pumpEditor(tester, 'en', width: 360);
    final (notes, _) = e.rows.first;
    await tester.tap(_toggle(notes));
    await tester.pump();
    expect(tester.widget<AppSwitch>(_toggle(notes)).value, isFalse);
    expect(
      find.descendant(
        of: _row(notes),
        matching: find.text(e.l10n.agentMcpServerOff),
      ),
      findsOneWidget,
    );
    await tester.tap(_button(notes, e.l10n.agentRemoveSkill));
    await tester.pump();
    expect(_row(notes), findsNothing);
    final (archive, _) = e.rows[1];
    await tester.tap(_button(archive, e.l10n.agentEditMcpServer));
    await _settle(tester);
    expect(find.text('server page mcp-1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
