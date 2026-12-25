import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'menu_picker_field.dart';

/// A fixed-option settings choice, with supporting text below the entire row.
class SettingsPickerRow<T> extends StatelessWidget {
  const SettingsPickerRow({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.items,
    required this.itemLabel,
    required this.onChanged,
    this.help,
  });

  final IconData icon;
  final String title;
  final T value;
  final List<T> items;
  final String Function(T) itemLabel;
  final ValueChanged<T> onChanged;
  final String? help;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double measure(String label, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    // As wide as its list: the longest option in the selected row's bold,
    // with the row's padding and check gutters, so no option wraps where the
    // row has room (an option measured lighter than the list draws it wrapped
    // "Ask when risky").
    final pillWidth = MenuPickerField.optionsWidth(
      context,
      value: value,
      items: items,
      itemLabel: itemLabel,
    );
    final titleWidth =
        measure(title, theme.textTheme.bodyLarge) + 24 + AppSpacing.md;
    // The pill announces the title as its name, so the visible title stays
    // out of semantics instead of being read twice.
    final heading = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon),
        const SizedBox(width: AppSpacing.md),
        Flexible(
          child: ExcludeSemantics(
            child: Text(title, style: theme.textTheme.bodyLarge),
          ),
        ),
      ],
    );
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final pill = Tooltip(
              message: title,
              excludeFromSemantics: true,
              child: MenuPickerField<T>.pill(
                semanticLabel: title,
                width: math.min(pillWidth, constraints.maxWidth),
                wrapLabel: true,
                value: value,
                items: items,
                itemLabel: itemLabel,
                onChanged: onChanged,
              ),
            );
            final beside =
                titleWidth + AppSpacing.sm + pillWidth <= constraints.maxWidth;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (beside)
                  Row(
                    children: [
                      Expanded(child: heading),
                      const SizedBox(width: AppSpacing.sm),
                      pill,
                    ],
                  )
                else ...[
                  heading,
                  const SizedBox(height: AppSpacing.sm),
                  pill,
                ],
                if (help != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  // Under the title beside its pill; under a wrapped pill it
                  // starts at the pill's edge and spans the row (owner,
                  // 2026-11-11, XC-50.8).
                  Padding(
                    padding: EdgeInsets.only(
                      left: beside ? 24 + AppSpacing.md : 0,
                    ),
                    child: Text(
                      help!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
