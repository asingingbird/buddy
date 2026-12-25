import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';

/// The hub grid's tiles must be SQUARE ("round square", not "round rect"). That
/// is a property of the hub's own sizing math rather than of the shared
/// [ToolTile] widget — the Navigation-settings test constrains its tiles itself,
/// so it would still pass if this grid went back to a fixed rectangular height.
///
/// `ToolsHubScreen` needs the app shell's PRIVATE scope to render, so assert the
/// exported sizing contract the grid feeds into `mainAxisExtent`.
void main() {
  group('ToolsHubScreen.gridMetricsFor', () {
    test('the tile edge exactly fills the row, so tiles are square', () {
      for (final width in [
        320.0,
        360.0,
        400.0,
        700.0,
        1100.0,
        1600.0,
        2400.0,
      ]) {
        final m = ToolsHubScreen.gridMetricsFor(width);
        final avail = width - ToolsHubScreen.pad * 2;
        // columns * edge + gaps == available width → the column width IS the
        // tile edge, and the grid uses that same value for mainAxisExtent.
        final consumed =
            m.tileEdge * m.columns + AppSpacing.md * (m.columns - 1);
        expect(
          consumed,
          closeTo(avail, 0.01),
          reason: 'width $width: ${m.columns} cols of ${m.tileEdge}',
        );
        expect(m.tileEdge, greaterThan(0));
      }
    });

    test('columns grow with width and stay within the 1..8 clamp', () {
      expect(ToolsHubScreen.gridMetricsFor(320).columns, 1);
      final wide = ToolsHubScreen.gridMetricsFor(4000).columns;
      expect(wide, lessThanOrEqualTo(8));
      expect(wide, greaterThan(ToolsHubScreen.gridMetricsFor(700).columns));
    });

    test('a very narrow window still yields one usable column', () {
      final m = ToolsHubScreen.gridMetricsFor(200);
      expect(m.columns, 1);
      expect(m.tileEdge, greaterThan(0));
    });

    test('tiles stay near the target width rather than stretching hugely', () {
      // With the 140px target, a real column should never end up wildly wide.
      for (final width in [360.0, 400.0, 700.0, 1100.0, 1600.0]) {
        final m = ToolsHubScreen.gridMetricsFor(width);
        expect(
          m.tileEdge,
          greaterThanOrEqualTo(ToolsHubScreen.minTileWidth),
          reason: 'width $width shrank below the target',
        );
        expect(
          m.tileEdge,
          lessThan(ToolsHubScreen.minTileWidth * 2),
          reason: 'width $width stretched past 2x the target',
        );
      }
    });
  });
}
