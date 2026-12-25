import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart';

/// The layer rule (DESIGN.md §4) on the hubs: Tools' first row of tiles and
/// Settings' first row 16 px under the top bar; the tiles 16 px in from the
/// sides, filling the width between them; Settings' rows keep the page's
/// width with their content 16 px in (owner, 2026-11-18, SET-43.7 A).
void main() {
  setUpAll(setUpLayerApp);

  test('a 360 px phone has two 156 px hub tiles, 320 px one column', () {
    expect(ToolsHubScreen.gridMetricsFor(360), (columns: 2, tileEdge: 156.0));
    expect(ToolsHubScreen.gridMetricsFor(320).columns, 1);
    // The Navigation editor keeps its 24 px and its 148 px tiles.
    expect(ToolsHubScreen.gridMetricsFor(360, pad: 24).tileEdge, 148.0);
  });

  for (final win in layerWindows) {
    testWidgets('Tools (${win.name})', (tester) async {
      final app = await pumpLayerApp(tester, win, '/tools');
      final bar = topBarRect(tester);
      final tiles = find.byType(ToolTile);
      final first = topmost(tester, tiles);
      expectGap(bar, first, 16, 'first tile');
      // The first row, 16 px in at both ends.
      final row = tiles
          .evaluate()
          .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)))
          .where((r) => (r.top - first.top).abs() < 0.5)
          .reduce((a, b) => a.expandToInclude(b));
      expectSides(bar, row, 16, 'first row of tiles');
      await closeLayerApp(tester, app);
    });

    testWidgets('Settings (${win.name})', (tester) async {
      final app = await pumpLayerApp(tester, win, '/settings');
      final bar = topBarRect(tester);
      // Measured on the first row's highlight, as the rule asks: a row whose
      // grey line wraps keeps 72 px with its tile centred (owner,
      // 2026-11-27, SET-51.17 A), so its highlight is the row's, not the
      // shorter tile's.
      final first = _topHighlight(tester);
      expectGap(bar, first, 16, 'first row');
      expectSides(bar, first, 0, 'first row');
      final icon = topmost(
        tester,
        find.descendant(
          of: find.byType(ListTile).first,
          matching: find.byType(Icon),
        ),
      );
      expectSides(bar, icon, 16, 'first row icon', right: false);
      await closeLayerApp(tester, app);
    });
  }
}

/// The highlight of the topmost row: the box of the ink that takes its
/// tap, the tile's own or the row's around it.
Rect _topHighlight(WidgetTester tester) {
  Rect rectOf(Element e) =>
      tester.getRect(find.byElementPredicate((x) => x == e));
  final tiles = find.byType(ListTile).evaluate().toList()
    ..sort((a, b) => rectOf(a).top.compareTo(rectOf(b).top));
  expect(tiles, isNotEmpty, reason: 'no row');
  final tile = find.byElementPredicate((x) => x == tiles.first);
  final inks = [
    ...find
        .descendant(of: tile, matching: find.byType(InkWell))
        .evaluate()
        .take(1),
    ...find.ancestor(of: tile, matching: find.byType(InkWell)).evaluate(),
  ].where((e) => (e.widget as InkWell).onTap != null);
  expect(inks, isNotEmpty, reason: "no ink takes the first row's tap");
  return rectOf(inks.first);
}
