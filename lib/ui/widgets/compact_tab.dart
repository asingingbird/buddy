import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/settings/ui_font_size_provider.dart';

/// The tabs of a compact tab bar (DESIGN.md's compact-target exceptions: the
/// Convert tab bar and the cloud-speech Browse tab bar): [height] tall at the
/// default text size,
/// taller by as much as the tallest label's line grows with Buddy's Text size
/// and the system text scale, so a label is never cut at the bottom. A label
/// wider than its tab is drawn smaller as a whole, just enough to fit, on one
/// line: an English word as before (XC-44), and a Chinese label or one of
/// several words ("TTS (128)") too, each tab at its own size, rather than
/// cut at its end (owner, 2026-11-11, XC-45.20).
List<Tab> compactTabs(
  BuildContext context, {
  required double height,
  required List<String> labels,
}) {
  final tall = height + compactTabGrowth(context, labels);
  return [
    for (final label in labels)
      Tab(
        height: tall,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1, softWrap: false),
        ),
      ),
  ];
}

/// How much taller [labels]' tallest line is in [context] than at the
/// default text size with no system text scale: what a compact tab grows by.
double compactTabGrowth(BuildContext context, List<String> labels) {
  final theme = Theme.of(context);
  final style = DefaultTextStyle.of(context).style
      .merge(theme.textTheme.titleSmall)
      .merge(TabBarTheme.of(context).labelStyle);
  final direction = Directionality.of(context);
  final locale = Localizations.maybeLocaleOf(context);
  double tallest(TextStyle style, TextScaler scaler) {
    var line = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
        maxLines: 1,
      )..layout();
      line = math.max(line, painter.height);
      painter.dispose();
    }
    return line;
  }

  final now = tallest(style, MediaQuery.textScalerOf(context));
  final atDefault = tallest(
    style.copyWith(
      fontSize:
          (style.fontSize ?? UiTextSizeNotifier.defaultSize) /
          (theme.textTheme.bodyMedium?.fontSize ??
              UiTextSizeNotifier.defaultSize) *
          UiTextSizeNotifier.defaultSize,
    ),
    TextScaler.noScaling,
  );
  return math.max(0, now - atDefault);
}
