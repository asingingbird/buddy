// The 72 px row floor on every Settings page (owner, 2026-11-27,
// SET51.17-SCOPE B: SET-51.17 A's "Every Settings row gets the 72 px floor"
// for the main list and About, now every Settings page's rows with a grey
// line). A row whose grey line leaves it short (ListTile's compact layout,
// a wrapped address, a custom row's own padding) keeps 72 px, its text
// centred; one-line rows stay 56 px. The whole app, with the fonts a phone
// draws, in English and Chinese.
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_history_scope_row.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart'
    show RenderObject, RenderParagraph, SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/layer_spacing_app.dart';

const _windows = [
  LayerWindow('320x640', Size(320, 640), TargetPlatform.android, 24, 16),
  LayerWindow('360x780', Size(360, 780), TargetPlatform.android, 24, 16),
  LayerWindow('390x844', Size(390, 844), TargetPlatform.android, 24, 16),
];

/// Each row [rows] finds as the page scrolls from its top to its end: its
/// words, and its box ([row]'s, the found widget's own when null) and that
/// of the tile drawn in it ([tile], the row's own box when null).
Future<Map<String, (Rect, Rect)>> _rowsSeen(
  WidgetTester tester,
  Finder rows, {
  Finder Function(Finder found)? row,
  Finder Function(Finder found)? tile,
}) async {
  final seen = <String, (Rect, Rect)>{};
  final scrollable = find
      .byType(Scrollable)
      .evaluate()
      .map((e) {
        return (e as StatefulElement).state as ScrollableState;
      })
      .where((s) => s.axisDirection == AxisDirection.down)
      .toList();
  final page = scrollable.isEmpty
      ? null
      : scrollable.reduce(
          (a, b) => a.position.viewportDimension >= b.position.viewportDimension
              ? a
              : b,
        );
  page?.position.jumpTo(0);
  await tester.pump();
  for (var step = 0; step < 20; step++) {
    for (final e in rows.evaluate()) {
      final found = find.byElementPredicate((x) => x == e);
      final words = [
        for (final r
            in find
                .descendant(of: found, matching: find.byType(RichText))
                .evaluate())
          (r.widget as RichText).text.toPlainText(),
      ].where((t) => t.trim().isNotEmpty).take(2).join(' / ');
      final box = tester.getRect(row == null ? found : row(found));
      seen[words] = (box, tile == null ? box : tester.getRect(tile(found)));
    }
    final p = page?.position;
    if (p == null || p.pixels >= p.maxScrollExtent - 1) break;
    p.jumpTo(
      (p.pixels + p.viewportDimension * 0.5).clamp(0, p.maxScrollExtent),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
  return seen;
}

/// Every row 72 px or more, the tile drawn in it centred.
void _expectFloor(Map<String, (Rect, Rect)> rows, String where) {
  expect(rows, isNotEmpty, reason: where);
  for (final MapEntry(key: words, value: (row, tile)) in rows.entries) {
    expect(
      row.height,
      greaterThanOrEqualTo(72 - 0.5),
      reason: '$where: "$words"',
    );
    expect(
      tile.center.dy,
      closeTo(row.center.dy, 0.5),
      reason: '$where: "$words" centred',
    );
  }
}

Future<void> _zh(WidgetTester tester, String lang) async {
  if (lang != 'zh') return;
  tester.platformDispatcher.localesTestValue = [const Locale('zh', 'CN')];
  await settleLayerApp(tester);
}

void main() {
  setUpAll(setUpLayerApp);

  for (final win in _windows) {
    for (final lang in ['en', 'zh']) {
      testWidgets("Back up's Include and History rows (${win.name}, $lang)", (
        tester,
      ) async {
        final app = await pumpLayerApp(tester, win, '/settings/backup/export');
        await _zh(tester, lang);
        // A row is its checkbox tile, or the slot the tile is centred in.
        final include = await _rowsSeen(
          tester,
          find.byType(CheckboxListTile),
          row: (tile) {
            final slot = find.ancestor(
              of: tile,
              matching: find.byType(FilledMinCheckRow),
            );
            return slot.evaluate().isEmpty ? tile : slot;
          },
          tile: (tile) =>
              find.descendant(of: tile, matching: find.byType(ListTile)),
        );
        expect(include.length, 3);
        _expectFloor(include, 'Include');
        _expectFloor(
          await _rowsSeen(tester, find.byType(BackupHistoryScopeRow)),
          'History',
        );
        await closeLayerApp(tester, app);
      });

      testWidgets("MCP servers' rows (${win.name}, $lang)", (tester) async {
        final app = await pumpLayerApp(
          tester,
          win,
          '/settings/mcp',
          seed: (c, db) async {
            final tool = McpToolInfo.fromJson({
              'name': 'find',
              'description': 'Find notes.',
              'inputSchema': {'type': 'object'},
            })!;
            await c
                .read(mcpServerRepoProvider)
                .upsert(
                  McpServerConfig(
                    id: 'docs',
                    title: 'Docs',
                    url: 'https://docs.example.com/mcp',
                    toolPolicy: {'find': tool.policy(on: true)},
                    createdAt: DateTime(2026, 2),
                    status: McpServerStatus(
                      checkedAt: DateTime(2026, 11, 27),
                      listedHashes: {'find': tool.definitionHash},
                    ),
                  ),
                );
          },
        );
        await _zh(tester, lang);
        final rows = await _rowsSeen(
          tester,
          find.byType(McpServerTile),
          tile: (row) =>
              find.descendant(of: row, matching: find.byType(ListTile)),
        );
        expect(rows.length, greaterThanOrEqualTo(3));
        _expectFloor(rows, 'MCP servers');
        await closeLayerApp(tester, app);
      });

      testWidgets("Providers & models' provider cards (${win.name}, $lang)", (
        tester,
      ) async {
        final app = await pumpLayerApp(
          tester,
          win,
          '/settings/providers',
          seed: (c, db) => c
              .read(providerRepoProvider)
              .upsertProvider(
                const ent.Provider(
                  id: 'p2',
                  name: 'Anthropic',
                  kind: ProviderKind.anthropic,
                  baseUrl: 'https://anthropic.example.test',
                  extraHeaders: {},
                  keyRef: 'k1',
                  enabled: true,
                ),
              ),
        );
        await _zh(tester, lang);
        // Each card's header lines in one block, at the floor.
        expect(
          find.descendant(
            of: find.byType(ExpansionTile),
            matching: find.byType(MinHeightHeaderLines),
          ),
          findsAtLeastNWidgets(2),
        );
        final rows = await _rowsSeen(
          tester,
          find.byType(ExpansionTile),
          tile: (card) =>
              find.descendant(of: card, matching: find.byType(ListTile)).first,
        );
        // The header row is the card when it is folded.
        _expectFloor(rows, 'provider cards');
        // A card whose address takes one line keeps ListTile's own
        // two-line row: the name's baseline 32 px down, the address's 52.
        if (lang == 'en') {
          final mainPage = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.text('Test'),
            -200,
            scrollable: mainPage,
          );
          await tester.pump();
          final header = tester.getRect(
            find
                .ancestor(
                  of: find.text('Test'),
                  matching: find.byType(ListTile),
                )
                .first,
          );
          // Read outside a layout, as an intrinsics check may.
          double baseline(Finder text) {
            RenderObject.debugCheckingIntrinsics = true;
            try {
              return tester.getTopLeft(text).dy +
                  tester
                      .renderObject<RenderParagraph>(text)
                      .getDistanceToBaseline(TextBaseline.alphabetic)!;
            } finally {
              RenderObject.debugCheckingIntrinsics = false;
            }
          }

          expect(baseline(find.text('Test')) - header.top, closeTo(32, 0.5));
          expect(
            baseline(find.text('OpenAI · https://example.test')) - header.top,
            closeTo(52, 0.5),
          );
        }
        await closeLayerApp(tester, app);
      });
    }
  }

  backupTestWidgets("Restore's Include rows keep 72 px and their checks", (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final file = await fixture.backup(tester, providers: true, keys: true);
    await fixture.pump(
      tester,
      BackupRestoreScreen(filePath: file.path),
      size: const Size(390, 2400),
    );
    final l10n = AppLocalizations.of(
      tester.element(find.byType(BackupRestoreScreen)),
    );
    await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
    await tester.pump();
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, l10n.backupUnlock),
    );
    await backupWait(
      tester,
      () => backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
    );
    final rows = await _rowsSeen(
      tester,
      find.byType(CheckboxListTile),
      row: (tile) {
        final slot = find.ancestor(
          of: tile,
          matching: find.byType(FilledMinCheckRow),
        );
        return slot.evaluate().isEmpty ? tile : slot;
      },
      tile: (tile) =>
          find.descendant(of: tile, matching: find.byType(ListTile)),
    );
    expect(rows.length, 3);
    _expectFloor(rows, 'Restore');
    // API keys takes Providers & models with it, which can't be unticked
    // then; unticking API keys gives it back.
    bool? checked(String label) =>
        tester.widget<Checkbox>(backupCheckbox(label)).value;
    expect(checked(l10n.backupSecrets), isFalse);
    expect(checked(l10n.backupProviders), isTrue);
    await backupTap(tester, find.text(l10n.backupProviders));
    expect(checked(l10n.backupProviders), isFalse);
    await backupTap(tester, find.text(l10n.backupSecrets));
    expect(checked(l10n.backupSecrets), isTrue);
    expect(checked(l10n.backupProviders), isTrue);
    await backupTap(tester, find.text(l10n.backupProviders));
    expect(checked(l10n.backupProviders), isTrue, reason: 'held by API keys');
    await backupTap(tester, find.text(l10n.backupSecrets));
    expect(checked(l10n.backupSecrets), isFalse);
    await backupTap(tester, find.text(l10n.backupProviders));
    expect(checked(l10n.backupProviders), isFalse);
  });

  testWidgets("An MCP server's row: its highlight fills the 72 px row, and "
      'its ⋮ stays a control of its own', (tester) async {
    final app = await pumpLayerApp(tester, _windows[2], '/settings/mcp');
    final row = find.ancestor(
      of: find.text('Context7'),
      matching: find.byType(McpServerTile),
    );
    final box = tester.getRect(row);
    expect(box.height, greaterThanOrEqualTo(72 - 0.5));
    final rowNode = tester.getSemantics(find.text('Context7'));
    final menuNode = tester.getSemantics(
      find.descendant(of: row, matching: find.byType(IconButton)),
    );
    expect(menuNode.id, isNot(rowNode.id));
    expect(
      rowNode.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason: 'the row opens the server',
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(box.centerLeft + const Offset(40, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final ink = Material.of(tester.element(find.text('Context7')));
    final local = box.shift(-(ink as RenderBox).localToGlobal(Offset.zero));
    // The row's own rounded highlight, top to bottom of its 72 px.
    expect(
      ink,
      paints..clipPath(
        pathMatcher: isPathThat(
          includes: [
            local.center,
            local.topCenter + const Offset(0, 1),
            local.bottomCenter + const Offset(0, -1),
          ],
        ),
      ),
    );
    await closeLayerApp(tester, app);
  });

  testWidgets("Back up's Providers & models row takes a tap anywhere in its "
      '72 px, and a hover highlights all of it', (tester) async {
    final app = await pumpLayerApp(
      tester,
      _windows[2],
      '/settings/backup/export',
    );
    final row = find.ancestor(
      of: find.text('Providers & models'),
      matching: find.byType(FilledMinCheckRow),
    );
    await tester.ensureVisible(row);
    await tester.pump();
    final box = tester.getRect(row);
    final tile = tester.getRect(
      find.descendant(of: row, matching: find.byType(ListTile)),
    );
    expect(box.height, greaterThanOrEqualTo(72 - 0.5));
    expect(tile.height, lessThan(box.height), reason: 'a 62 px tile');
    // The row takes the pointer and is one stop for the keyboard; the tile
    // drawn in it takes neither.
    expect(
      find.descendant(of: row, matching: find.byType(ListTile)).hitTestable(),
      findsNothing,
    );
    final rowWidget = tester.widget(row);
    expect(
      FocusManager.instance.rootScope.traversalDescendants.where(
        (n) =>
            n.context?.findAncestorWidgetOfExactType<FilledMinCheckRow>() ==
            rowWidget,
      ),
      hasLength(1),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(box.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final ink = Material.of(tester.element(row));
    final local = box.shift(-(ink as RenderBox).localToGlobal(Offset.zero));
    expect(
      ink,
      paints..clipPath(
        pathMatcher: isPathThat(
          includes: [
            local.center,
            local.topLeft + const Offset(1, 1),
            local.bottomRight + const Offset(-1, -1),
          ],
        ),
      ),
    );
    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(milliseconds: 500));
    bool? checked() => tester
        .widget<Checkbox>(
          find.descendant(of: row, matching: find.byType(Checkbox)),
        )
        .value;
    final before = checked();
    // In the band above the tile, inside the row.
    await tester.tapAt(Offset(box.center.dx, (box.top + tile.top) / 2));
    await tester.pump();
    expect(checked(), isNot(before));
    await tester.tapAt(tile.center);
    await tester.pump();
    expect(checked(), before);

    await closeLayerApp(tester, app);
  });
}
