import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';

/// A selection mark; the enclosing interactive control owns its semantics.
class RoundCheck extends StatelessWidget {
  const RoundCheck({super.key, required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Icon(
      checked ? AppIcons.roundCheckOn : AppIcons.roundCheckOff,
      size: 22,
      color: checked ? colors.primary : colors.onSurfaceVariant,
    );
  }
}

/// A labelled round check that selects everything, or clears the selection.
///
/// The text buttons' pill with their own default padding, so the circle and
/// label never reach the pill's rounded ends (owner, 2026-11-15).
class SelectAllButton extends StatelessWidget {
  const SelectAllButton({
    super.key,
    required this.checked,
    required this.label,
    required this.onPressed,
  });

  final bool checked;
  final String label;
  final VoidCallback? onPressed;

  /// The padding the button keeps inside its pill: [TextButton.icon]'s
  /// default at the ambient text scale, for a row that lines up the circle.
  static EdgeInsets padding(BuildContext context) =>
      (TextButton.icon(
                onPressed: null,
                icon: const SizedBox.shrink(),
                label: const SizedBox.shrink(),
              ).defaultStyleOf(context).padding?.resolve(const {}) ??
              EdgeInsets.zero)
          .resolve(Directionality.of(context));

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      checked: checked,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onSurface,
        ),
        icon: RoundCheck(checked: checked),
        label: Text(label),
        onPressed: onPressed,
      ),
    ),
  );
}
