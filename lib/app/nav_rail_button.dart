import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../ui/tokens.dart';
import '../ui/widgets/reorderable_item_spacing.dart';
import 'nav_bar_capacity.dart';

/// Corner rounding of a nav bar button, shared by the real bar and the editor's
/// preview (including its drag highlight) so the two cannot diverge. Sits between
/// AppRadius.sm and .md: sm read too square on a 56px button, md too round.
const double kNavButtonRadius = 12;

class NavItem {
  const NavItem({
    required this.id,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    this.onTap,
    this.alerts,
  });
  final String id;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  /// What waits behind this destination, spoken after its label ("3 alerts"
  /// / "3 条提醒"); while set, the icon carries the app's 8 px red dot, the
  /// Workshop's Changes dot (AGT-38.10). Only the shell's Settings button sets
  /// it, while any notice is saved (owner, 2026-11-14, SET-37 B).
  final String? alerts;
}

/// A nav button (rail or bar) with a box hover/selected highlight.
///
/// An explicit [size] is the planned box; without it the box grows to fit its
/// icon and label. The shell passes its bar's [NavBarLayout.buttonSize]:
/// one square for every rail button, and on the bottom bar a box as wide as
/// the widest label it shows and as tall as icon and label need. A bottom bar
/// or rail that can't hold Chat, Tools and Settings at full size (iOS's largest
/// text) gives a box narrower than an over-wide label, which is drawn smaller
/// to fit it (owner, 2026-11-10, APP-19.2 and APP-19.3).
///
/// A lit button keeps its accent icon on the accent wash; its label takes the
/// normal text colour, as a selected tab's does (owner, 2026-11-10, XC-43).
class NavRailButton extends StatelessWidget {
  const NavRailButton({super.key, required this.item, Size? size})
    : size = size ?? const Size.square(kNavButtonMinSize),
      _hasPlannedSize = size != null;
  final NavItem item;
  final Size size;
  final bool _hasPlannedSize;

  @override
  Widget build(BuildContext context) {
    final iconColor = item.selected
        ? context.appAccent
        : context.appSecondaryText;
    final labelStyle = NavBarMetrics.labelStyle(
      Theme.of(context).textTheme.labelSmall ?? const TextStyle(),
    ).copyWith(color: item.selected ? context.appInk : iconColor);
    final measured = _hasPlannedSize
        ? null
        : NavBarMetrics.measure(
            labels: [item.label],
            style: labelStyle,
            textScaler: MediaQuery.textScalerOf(context),
            textDirection: Directionality.of(context),
          );
    final width = measured == null
        ? size.width
        : math.max(size.width, measured.buttonWidth);
    final height = measured == null
        ? size.height
        : math.max(size.height, measured.buttonHeight);
    return ReorderableItemSpacing(
      // The footprint's 4px around the box: down the rail and across the bar.
      padding: const EdgeInsets.all(AppSpacing.xs),
      child: Center(
        child: Semantics(
          container: true,
          selected: item.selected,
          // A preview-only tile (the editor's non-navigating render of a bar
          // slot) passes a null onTap: it must not claim the button role or a
          // tap action it cannot honor, so both follow onTap's presence rather
          // than being asserted unconditionally.
          button: item.onTap != null,
          label: switch (item.alerts) {
            final alerts? => AppLocalizations.of(
              context,
            ).navLabelWithAlerts(item.label, alerts),
            null => item.label,
          },
          excludeSemantics: true,
          onTap: item.onTap,
          child: Material(
            color: item.selected
                ? context.appAccent.withValues(alpha: 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(kNavButtonRadius),
            child: InkWell(
              onTap: item.onTap,
              borderRadius: BorderRadius.circular(kNavButtonRadius),
              child: SizedBox(
                height: height,
                width: width,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Badge(
                      smallSize: 8,
                      isLabelVisible: item.alerts != null,
                      child: Icon(
                        item.selected ? item.activeIcon : item.icon,
                        size: 24,
                        color: iconColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    // Full size wherever the box holds it; drawn smaller only
                    // in a box narrower than the label (APP-19.2, APP-19.3).
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item.label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        textAlign: TextAlign.center,
                        style: labelStyle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
