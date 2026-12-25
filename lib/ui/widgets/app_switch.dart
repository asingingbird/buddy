import 'package:material_ui/material_ui.dart';

import 'control_hit_target.dart';

/// The Material [Switch]'s intrinsic size with a shrink-wrapped tap target.
const double _kSwitchWidth = 52;
const double _kSwitchHeight = 32;

/// A compact Material switch with a fixed 20px visual height and 48px target.
/// Text settings and OS text scaling do not resize the control itself.
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeTrackColor,
    required this.label,
    this.hint,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeTrackColor;
  final String label;

  /// Words a screen reader hears after the label and the on/off state, such
  /// as the agent mark on the row (owner, 2026-11-29, AGENT-MARK-SR A).
  final String? hint;

  @override
  Widget build(BuildContext context) {
    const switchHeight = 20.0;
    const scale = switchHeight / _kSwitchHeight;
    return Semantics(
      label: label,
      hint: hint,
      toggled: value,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: ExcludeSemantics(
        child: ControlHitTarget(
          child: Material(
            type: MaterialType.transparency,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onChanged == null ? null : () => onChanged!(!value),
              customBorder: const StadiumBorder(),
              child: SizedBox(
                width: _kSwitchWidth * scale,
                height: switchHeight,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    width: _kSwitchWidth,
                    height: _kSwitchHeight,
                    child: ExcludeFocus(
                      child: Switch(
                        value: value,
                        onChanged: onChanged,
                        activeTrackColor: activeTrackColor,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
