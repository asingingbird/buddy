import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/nav_registry.dart';
import '../../app/shell.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/tokens.dart';
import 'tool_tile.dart';

/// The Tools hub: a grid of every tool destination, itself a router BRANCH.
/// A tile whose tool is not on the nav bar pushes that tool as a page in this
/// branch, like a Settings sub-page (it slides in, Back slides it out); a tile
/// whose tool is on the bar switches to that tool's tab (Oracle #3).
class ToolsHubScreen extends StatelessWidget {
  const ToolsHubScreen({super.key});

  /// Target tile width; the grid fits as many columns as the width allows.
  static const double minTileWidth = 140;

  /// The grid's padding: its first row 16 px under the top bar and its
  /// sides 16 px in, as every page's first item (the layer rule, DESIGN.md
  /// §4).
  static const double pad = AppSpacing.md;

  /// Columns and the SQUARE tile edge for a given available width. Tiles are
  /// 1:1, so the same value is the grid's `mainAxisExtent` — exposed (and shared
  /// with the Navigation settings grid, which passes its own [pad]) so the
  /// squareness can be asserted directly instead of re-deriving the
  /// arithmetic in a test.
  static ({int columns, double tileEdge}) gridMetricsFor(
    double maxWidth, {
    double gap = AppSpacing.md,
    double pad = ToolsHubScreen.pad,
    double minimumTileEdge = minTileWidth,
  }) {
    final avail = maxWidth - pad * 2;
    final minimum = minimumTileEdge > minTileWidth
        ? minimumTileEdge
        : minTileWidth;
    final columns = ((avail + gap) / (minimum + gap)).floor().clamp(1, 8);
    return (
      columns: columns,
      tileEdge: (avail - gap * (columns - 1)) / columns,
    );
  }

  @override
  Widget build(BuildContext context) {
    final nav = shellNavOf(context);
    final l10n = AppLocalizations.of(context);
    // All tool-like destinations (exclude the hub itself + settings; those
    // aren't "tools"). Order follows the registry.
    final tools = [
      for (final d in navRegistry)
        if (isHubTool(d.id)) d,
    ];

    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text(l10n.navTools)),
      // Clear of a side system bar or cutout, as the top bar; the rail's side
      // is already taken off by the shell (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        child: nav == null
            ? Center(child: Text(l10n.toolsNavUnavailable))
            : LayoutBuilder(
                builder: (context, constraints) {
                  const gap = AppSpacing.md;
                  final m = gridMetricsFor(
                    constraints.maxWidth,
                    minimumTileEdge: ToolTile.minimumEdgeFor(
                      context,
                      tools.map((d) => navLabelOf(l10n, d)),
                    ),
                  );
                  return GridView.builder(
                    padding: const EdgeInsets.all(pad),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: m.columns,
                      mainAxisSpacing: gap,
                      crossAxisSpacing: gap,
                      // Square: the main-axis extent IS the column width.
                      mainAxisExtent: m.tileEdge,
                    ),
                    itemCount: tools.length,
                    itemBuilder: (context, i) {
                      final d = tools[i];
                      return ToolTile(
                        dest: d,
                        onTap: () {
                          if (nav.barToolIds.contains(d.id)) {
                            nav.shell.goBranch(navIndexOf(d.id));
                          } else {
                            context.go(hubToolLocation(d.id));
                          }
                        },
                      );
                    },
                  );
                },
              ),
      ),
    );
  }
}
