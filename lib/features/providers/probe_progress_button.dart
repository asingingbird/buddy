import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/stop_controls.dart';

/// Auto-detect, which becomes its own Stop while probing: the outlined
/// error-red Stop with the probe's percentage, in exactly the button's place,
/// size and shape. The label slot fits the wider of [label] and "Stop 100%",
/// so the button never resizes between states or as the percentage grows,
/// and the percentage has room for "100%" after "Stop", so "Stop" keeps its
/// place as it goes from 9% to 10% to 100%.
class ProbeProgressButton extends StatelessWidget {
  const ProbeProgressButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.percent,
    this.onStop,
  });

  final String label;
  final int? percent;
  final VoidCallback? onPressed;

  /// Non-null while probing: the button is the Stop.
  final VoidCallback? onStop;

  /// The button's padding in both states: a [TextButton.icon]'s own, scaled
  /// with the text as Flutter scales it, set here so a layout can line the
  /// icon up with text above it (SET-49 line 11).
  static EdgeInsetsGeometry padding(BuildContext context) {
    final size = Theme.of(context).textTheme.labelLarge?.fontSize ?? 14;
    return ButtonStyleButton.scaledPadding(
      const EdgeInsetsDirectional.fromSTEB(12, 8, 16, 8),
      const EdgeInsets.symmetric(horizontal: 4),
      const EdgeInsets.symmetric(horizontal: 4),
      MediaQuery.textScalerOf(context).scale(size) / 14,
    );
  }

  @override
  Widget build(BuildContext context) {
    final stopLabel = LabeledStop.label(context);
    final style = Theme.of(context).textTheme.labelLarge;
    // Every digit as wide as the next, so the % sign doesn't wobble either.
    const figures = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    double widthOf(String text, [TextStyle? extra]) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style?.merge(extra) ?? extra),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final percentSlot = widthOf('100%', figures).ceilToDouble();
    final stopWidth = widthOf(stopLabel) + AppSpacing.xs + percentSlot;
    final slot = math.max(widthOf(label), stopWidth).ceilToDouble();

    final stopping = onStop;
    if (stopping != null) {
      final line = style == null
          ? null
          : StrutStyle.fromTextStyle(style, forceStrutHeight: true);
      return TextButton.icon(
        onPressed: stopping,
        style: LabeledStop.style(
          context,
        ).copyWith(padding: WidgetStatePropertyAll(padding(context))),
        icon: LabeledStop.icon(context, size: 16),
        label: SizedBox(
          width: slot,
          // One line box for Stop and the percent, so the two, centred, sit
          // on one baseline: 停止's taller Chinese line put it 1.3 px under
          // its 42% (owner, 2026-11-14). The box is the same with no
          // percent yet, so Stop doesn't move when the first one comes.
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(stopLabel, strutStyle: line),
              const SizedBox(width: AppSpacing.xs),
              SizedBox(
                width: percentSlot,
                child: Text(
                  percent == null ? '' : '$percent%',
                  strutStyle: line,
                  style: figures,
                  maxLines: 1,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(padding: padding(context)),
      icon: const Icon(AppIcons.connectivityOk, size: 16),
      label: SizedBox(
        width: slot,
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
  }
}
