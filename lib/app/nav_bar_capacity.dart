/// Shared math for how big the nav bar's buttons are and how many fit.
///
/// Used by the real shell ([lib/app/shell.dart]) AND the Navigation settings
/// editor so the editor's bar preview can never drift from the real one: both
/// call the SAME functions instead of re-deriving the arithmetic.
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../ui/tokens.dart';
import 'nav_registry.dart';

/// The smallest navigation button: a 56px box, grown to fit larger labels.
const double kNavButtonMinSize = 56;

/// Space between a navigation button and the bar edge in the original shell.
/// Dynamic cells keep this unchanged; the BAR grows around them.
const double kNavBarCrossPadding = 10.0;

/// Launcher labels are exempt from the app UI text-size preference.
const double kLauncherLabelFontSize = 12;

/// Geometry of navigation buttons that must hold a given set of labels.
///
/// A bottom-bar button is [buttonWidth] × [buttonHeight]: as wide as the
/// widest label and as tall as its icon and the tallest label need, each at
/// least 56. The wide rail keeps square buttons of [squareSize].
class NavBarMetrics {
  const NavBarMetrics._(this.buttonWidth, this.buttonHeight);

  /// Measures buttons holding labels of [labelSizes] (see [labelSize]).
  factory NavBarMetrics.ofLabelSizes(Iterable<Size> labelSizes) {
    var widest = 0.0;
    var tallest = 0.0;
    for (final size in labelSizes) {
      if (size.width > widest) widest = size.width;
      if (size.height > tallest) tallest = size.height;
    }
    // Preserve breathing room inside the button, including for taller fallback
    // glyphs. The cell grows around the unwrapped, OS-scaled label.
    return NavBarMetrics._(
      math.max(kNavButtonMinSize, widest + AppSpacing.xs),
      math.max(kNavButtonMinSize, 24 + 2 + tallest + AppSpacing.xs),
    );
  }

  final double buttonWidth;
  final double buttonHeight;

  /// The wide rail's square button: the larger of [buttonWidth] and
  /// [buttonHeight].
  double get squareSize => math.max(buttonWidth, buttonHeight);

  /// One rail button's footprint down the rail (4px above and below).
  double get railButtonExtent => squareSize + AppSpacing.xs * 2;
  double get wideBarWidth => squareSize + kNavBarCrossPadding * 2;

  /// One bottom-bar button's footprint across the bar (4px each side).
  double get barButtonExtent => buttonWidth + AppSpacing.xs * 2;
  double get narrowBarHeight => buttonHeight + kNavBarCrossPadding * 2;

  /// These buttons across a bottom bar of [width] that can't hold them at
  /// their labels' width: each footprint is an equal share of it, and a label
  /// wider than its button is drawn smaller to fit (owner, 2026-11-10,
  /// APP-19.2). The height stays what the full-size labels need.
  NavBarMetrics squeezedAcross(double width, int count) => NavBarMetrics._(
    math.max(0.0, width / count - AppSpacing.xs * 2),
    buttonHeight,
  );

  /// Launcher labels ignore the app text-size preference, but keep OS scaling
  /// and the theme's font family/weight. Rendering and measurement share this.
  static TextStyle labelStyle(TextStyle style) =>
      style.copyWith(fontSize: kLauncherLabelFontSize, height: 1);

  /// The unwrapped size of [label] as a launcher label in [style].
  static Size labelSize(
    String label, {
    required TextStyle style,
    required TextScaler textScaler,
    TextDirection textDirection = TextDirection.ltr,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: labelStyle(style)),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }

  static NavBarMetrics measure({
    required Iterable<String> labels,
    required TextStyle style,
    required TextScaler textScaler,
    TextDirection textDirection = TextDirection.ltr,
  }) => NavBarMetrics.ofLabelSizes([
    for (final label in labels)
      labelSize(
        label,
        style: style,
        textScaler: textScaler,
        textDirection: textDirection,
      ),
  ]);
}

/// Measures the launcher label of each of [ids] ('tools' included) once, at
/// [context]'s theme, OS text scale and direction, for [layoutNavBar]'s
/// `labelSize`. Unknown ids measure as [Size.zero].
Size Function(String id) navLabelSizesOf(
  BuildContext context,
  Iterable<String> ids,
) {
  final l10n = AppLocalizations.of(context);
  final style = Theme.of(context).textTheme.labelSmall ?? const TextStyle();
  final textScaler = MediaQuery.textScalerOf(context);
  final textDirection = Directionality.of(context);
  final sizes = <String, Size>{
    for (final id in ids)
      if (navDestinationOf(id) case final d?)
        id: NavBarMetrics.labelSize(
          navLabelOf(l10n, d),
          style: style,
          textScaler: textScaler,
          textDirection: textDirection,
        ),
  };
  return (id) => sizes[id] ?? Size.zero;
}

/// The bar a set of destinations gets: which buttons it shows and their size.
class NavBarLayout {
  const NavBarLayout._({
    required this.wide,
    required this.slots,
    required this.metrics,
  });

  /// The side rail (true) or the bottom bar.
  final bool wide;
  final NavBarSlots slots;

  /// From the labels of the buttons the bar shows: one square for every rail
  /// button, one box for every bottom-bar button.
  final NavBarMetrics metrics;

  /// One button's highlight box: the rail's square, or the bottom bar's
  /// [NavBarMetrics.buttonWidth] × [NavBarMetrics.buttonHeight].
  Size get buttonSize => wide
      ? Size.square(metrics.squareSize)
      : Size(metrics.buttonWidth, metrics.buttonHeight);

  /// One button's footprint along the bar.
  double get slotExtent =>
      wide ? metrics.railButtonExtent : metrics.barButtonExtent;
}

/// Lays out the shell's bar for [visible] (the user's visible ids, Settings
/// included). [hasHiddenOverflow] says whether the Tools entry shows even if
/// every visible tool fits: a tool is off the bar, or the Tools branch shows
/// (REG-237.1); [labelSize] gives any id's label size ('tools'
/// included), see [navLabelSizesOf].
///
/// The wide rail shows the most squares that still fit down [railHeight], each
/// as large as the widest label among them needs (owner, 2026-11-10, APP-18).
/// When three full-size squares don't fit, Chat, Tools and Settings share the
/// height equally; only an over-wide label is drawn smaller (APP-19.3).
/// On the bottom bar a button
/// is only as wide as the widest label among the buttons the bar then shows,
/// so how many fit depends on which they are: the bar shows the most buttons
/// that still fit across [width] at their own width. It keeps at least Chat,
/// Tools and Settings; when even those don't fit, each takes a third of
/// [width] and a label wider than its button is drawn smaller (APP-19.2).
NavBarLayout layoutNavBar({
  required bool wide,
  required double width,
  required double railHeight,
  required List<String> visible,
  required bool hasHiddenOverflow,
  required Size Function(String id) labelSize,
}) {
  final hasSettings = visible.contains('settings');
  final reorderable = [
    for (final id in visible)
      if (id != 'settings') id,
  ];
  NavBarSlots slotsFor(int maxSlots) => computeNavBarSlots(
    reorderable: reorderable,
    hasSettings: hasSettings,
    hasHiddenOverflow: hasHiddenOverflow,
    maxSlots: maxSlots,
  );

  if (wide) {
    // Every button the rail could show; more slots than that change nothing.
    final allButtons =
        reorderable.length +
        (hasSettings ? 1 : 0) +
        (hasHiddenOverflow ? 1 : 0);
    for (var maxSlots = math.max(allButtons, 2); ; maxSlots--) {
      final slots = slotsFor(maxSlots);
      final shown = [
        ...slots.shown,
        if (slots.needsOverflow) 'tools',
        if (hasSettings) 'settings',
      ];
      final metrics = NavBarMetrics.ofLabelSizes(shown.map(labelSize));
      if (shown.length * metrics.railButtonExtent <= railHeight) {
        return NavBarLayout._(wide: true, slots: slots, metrics: metrics);
      }
      if (maxSlots <= 3) {
        final square = math.max(
          0.0,
          railHeight / shown.length - AppSpacing.xs * 2,
        );
        return NavBarLayout._(
          wide: true,
          slots: slots,
          metrics: NavBarMetrics._(square, square),
        );
      }
    }
  }

  // Every button the bar could show; more slots than that change nothing.
  final most =
      reorderable.length + (hasSettings ? 1 : 0) + (hasHiddenOverflow ? 1 : 0);
  for (var maxSlots = math.max(most, 2); ; maxSlots--) {
    final slots = slotsFor(maxSlots);
    final shown = [
      ...slots.shown,
      if (slots.needsOverflow) 'tools',
      if (hasSettings) 'settings',
    ];
    final metrics = NavBarMetrics.ofLabelSizes(shown.map(labelSize));
    if (shown.length * metrics.barButtonExtent <= width) {
      return NavBarLayout._(wide: false, slots: slots, metrics: metrics);
    }
    // Chat, Tools and Settings stay when even they don't fit at full size
    // (iOS's largest text): a third of the width each (owner, 2026-11-10,
    // APP-19.2).
    if (maxSlots <= 3) {
      return NavBarLayout._(
        wide: false,
        slots: slots,
        metrics: metrics.squeezedAcross(width, shown.length),
      );
    }
  }
}

/// The result of splitting a user's visible (non-Settings) destinations into
/// what physically fits on the bar vs. what overflows into the Tools entry.
class NavBarSlots {
  const NavBarSlots({
    required this.shown,
    required this.overflowing,
    required this.needsOverflow,
  });

  /// Ids that fit as their own bar button, in order.
  final List<String> shown;

  /// Ids (reorderable, non-hidden) that don't fit and spill into the Tools
  /// overflow entry.
  final List<String> overflowing;

  /// Whether the Tools overflow entry must be shown at all (either because
  /// some reorderable ids don't fit, or because there are explicitly hidden
  /// tools that are only reachable through it).
  final bool needsOverflow;
}

/// Whether adding [candidate] (an off-bar tool) to the bar would actually fit —
/// i.e. every visible tool still gets its own button afterwards.
///
/// This cannot be answered by asking "is the bar full?", because the Tools
/// overflow entry occupies a slot ITSELF. Adding the last hidden tool removes
/// that entry and frees its slot, so a bar that looks full can still accept one
/// more: with 6 slots, 4 tools shown + a Tools icon becomes 5 tools and no icon.
/// Nor is it the same for every tool: a bottom-bar button is as wide as the
/// widest label the bar shows, so a long name can need more room than a short
/// one. The only reliable answer is to lay out the bar with [candidate] added
/// where `NavConfigNotifier.show` puts it (last before Settings).
///
/// [visible] is the current visible ids, Settings included; [hiddenCount] is how
/// many tools are still off the bar (including [candidate]). The rest are as
/// for [layoutNavBar].
bool canAddOneMoreTool({
  required String candidate,
  required List<String> visible,
  required int hiddenCount,
  required bool wide,
  required double width,
  required double railHeight,
  required Size Function(String id) labelSize,
}) {
  final after = layoutNavBar(
    wide: wide,
    width: width,
    railHeight: railHeight,
    visible: [
      for (final id in visible)
        if (id != 'settings') id,
      candidate,
      if (visible.contains('settings')) 'settings',
    ],
    // After this add, anything still hidden keeps the Tools entry alive.
    hasHiddenOverflow: hiddenCount - 1 > 0,
    labelSize: labelSize,
  );
  return after.slots.overflowing.isEmpty;
}

/// Splits [reorderable] (visible ids, Settings excluded) into what fits on the
/// bar vs. what overflows, given [maxSlots] total button slots. Reserves a
/// slot for Settings (if [hasSettings]) and one for the Tools entry when
/// overflow is needed. [layoutNavBar] plans every bar with it.
NavBarSlots computeNavBarSlots({
  required List<String> reorderable,
  required bool hasSettings,
  required bool hasHiddenOverflow,
  required int maxSlots,
}) {
  final needsOverflow =
      reorderable.length + (hasSettings ? 1 : 0) > maxSlots ||
      hasHiddenOverflow;
  final reserved = (hasSettings ? 1 : 0) + (needsOverflow ? 1 : 0);
  final barSlots = (maxSlots - reserved).clamp(0, maxSlots);
  final shown = reorderable.length > barSlots
      ? reorderable.sublist(0, barSlots)
      : reorderable;
  final overflowing = [
    for (final id in reorderable)
      if (!shown.contains(id)) id,
  ];
  return NavBarSlots(
    shown: shown,
    overflowing: overflowing,
    needsOverflow: needsOverflow,
  );
}
