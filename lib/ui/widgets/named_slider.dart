import 'package:material_ui/material_ui.dart';

/// Keeps the slider's visual value bubble while exposing one setting name and
/// its real value, rather than a second label node and a range percentage.
class NamedSlider extends StatefulWidget {
  const NamedSlider({
    super.key,
    required this.label,
    required this.child,
    this.semanticValue,
    this.hint,
  });

  final String label;
  final Slider child;
  final String? semanticValue;

  /// Words a screen reader hears after the name and value, such as the
  /// agent mark on the row (owner, 2026-11-29, AGENT-MARK-SR A).
  final String? hint;

  @override
  State<NamedSlider> createState() => _NamedSliderState();
}

class _NamedSliderState extends State<NamedSlider> {
  // Observe the native Slider's focus without adding another traversal stop.
  final _focus = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _requestSliderFocus() {
    final descendants = _focus.traversalDescendants;
    if (descendants.isNotEmpty) descendants.first.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final enabled = child.onChanged != null;
    final apple =
        Theme.of(context).platform == TargetPlatform.iOS ||
        Theme.of(context).platform == TargetPlatform.macOS;
    final step =
        (child.max - child.min) *
        (child.divisions == null ? (apple ? 0.1 : 0.05) : 1 / child.divisions!);
    double adjusted(int direction) =>
        (child.value + step * direction).clamp(child.min, child.max);
    String value(double v) => child.semanticFormatterCallback?.call(v) ?? '$v';
    void change(int direction) {
      child.onChangeStart?.call(child.value);
      final next = adjusted(direction);
      child.onChanged!(next);
      child.onChangeEnd?.call(next);
    }

    return Focus(
      focusNode: _focus,
      includeSemantics: false,
      onFocusChange: (_) => setState(() {}),
      child: Semantics(
        container: true,
        label: widget.label,
        value: widget.semanticValue ?? value(child.value),
        hint: widget.hint,
        slider: true,
        enabled: enabled,
        focusable: enabled,
        focused: enabled && _focus.hasFocus,
        onFocus: enabled ? _requestSliderFocus : null,
        increasedValue: enabled ? value(adjusted(1)) : null,
        decreasedValue: enabled ? value(adjusted(-1)) : null,
        onIncrease: enabled ? () => change(1) : null,
        onDecrease: enabled ? () => change(-1) : null,
        excludeSemantics: true,
        child: child,
      ),
    );
  }
}
