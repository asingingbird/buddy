import 'package:material_ui/material_ui.dart';
import '../../l10n/app_localizations.dart';
import 'named_slider.dart';

/// A speed [Slider] (0.5×–2.0×) with the live value shown in the drag bubble.
/// Shared by the Call options sheet and Settings › Voice & Speech so both speed
/// controls look and behave identically.
class LabeledSpeedSlider extends StatelessWidget {
  const LabeledSpeedSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0.5,
    this.max = 2.0,
    this.divisions = 15,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int divisions;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return NamedSlider(
      label: l10n.callSpeed,
      child: Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: divisions,
        label: '${value.toStringAsFixed(2)}×',
        semanticFormatterCallback: (v) =>
            l10n.speedSemanticValue(v.toStringAsFixed(2)),
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
      ),
    );
  }
}
