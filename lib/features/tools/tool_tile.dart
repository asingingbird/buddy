import 'package:material_ui/material_ui.dart';

import '../../app/nav_registry.dart';
import '../../l10n/app_localizations.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/tokens.dart';

/// A single tool as a tappable card: icon over label, centered.
/// Can optionally display a badge at the top-right corner.
class ToolTile extends StatelessWidget {
  const ToolTile({
    super.key,
    required this.dest,
    this.onTap,
    this.badgeIcon,
    this.onBadgeTap,
    this.badgeColor,
    this.badgeBackgroundColor,
  });

  final NavDestination dest;
  final VoidCallback? onTap;

  /// If provided, shows a badge at the top-right corner.
  final IconData? badgeIcon;
  final VoidCallback? onBadgeTap;
  final Color? badgeColor;
  final Color? badgeBackgroundColor;

  static const iconSize = 30.0;
  static const labelFontSize = UiTextSizeNotifier.defaultSize * 1.1;

  /// Launcher names retain the card-title treatment at the default text size.
  /// Only OS text scaling changes them; the app's text preference does not.
  static TextStyle labelStyle(BuildContext context) => AppTypography.cardTitle(
    context,
  ).copyWith(fontSize: labelFontSize, height: 1);

  /// Grid sizing uses the exact fixed label style and icon painted by the tile.
  static double minimumEdgeFor(BuildContext context, Iterable<String> labels) {
    final style = labelStyle(context);
    var edge = iconSize + AppSpacing.sm + AppSpacing.xs * 2;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
        maxLines: 1,
      )..layout();
      final width = painter.width + AppSpacing.xs * 2;
      final height =
          iconSize + AppSpacing.sm + painter.height + AppSpacing.xs * 2;
      if (width > edge) edge = width;
      if (height > edge) edge = height;
      painter.dispose();
    }
    return edge;
  }

  @override
  Widget build(BuildContext context) {
    // [NavDestination.label] is compile-time English — the registry is const
    // data keyed by the `id` that gets persisted. Resolve the RENDERED label
    // through the catalog here, exactly as the nav bar does, so the tile is
    // localized without touching the stored ids.
    final label = navLabelOf(AppLocalizations.of(context), dest);
    // We use a Stack to place the badge over the main tile.
    Widget content = Material(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.appHairline),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(dest.activeIcon, color: context.appAccent, size: iconSize),
              const SizedBox(height: AppSpacing.sm),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  textAlign: TextAlign.center,
                  style: labelStyle(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // Own the whole main tile's accessible name/action. Keep badge semantics
    // separate below, and do not expose duplicate inner InkWell/Text nodes.
    content = Semantics(
      container: true,
      label: label,
      button: onTap != null,
      onTap: onTap,
      excludeSemantics: true,
      child: content,
    );

    if (badgeIcon != null) {
      // The badge should have a comfortable tap target (>= 28px effective).
      // A 16px icon with 8px padding all around = 32x32 hit area.
      content = Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: content),
          Positioned(
            top: -4,
            right: -4,
            child: Material(
              type: MaterialType.circle,
              color: badgeBackgroundColor ?? context.appCanvas,
              elevation: 2,
              child: InkWell(
                onTap: onBadgeTap,
                customBorder: const CircleBorder(),
                child: Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Icon(
                    badgeIcon,
                    size: 16,
                    // Greyed when there's no handler: a null onTap already makes
                    // it inert, but it must LOOK disabled too.
                    color: badgeIcon != null && onBadgeTap == null
                        ? context.appSecondaryText.withValues(alpha: 0.4)
                        : badgeColor ?? context.appInk,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return content;
  }
}
