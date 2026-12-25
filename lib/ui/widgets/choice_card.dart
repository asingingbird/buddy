import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';
import '../tokens.dart';
import 'first_line_icon.dart';

/// One option in a pick-one list, drawn as a card: a radio mark, a title, a
/// short line under it, and optional [child] content (a field, key caps) that
/// belongs to the option. The chosen card is outlined and tinted in the accent.
class ChoiceCard extends StatelessWidget {
  const ChoiceCard({
    super.key,
    required this.selected,
    required this.onTap,
    required this.title,
    this.subtitle,
    this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final String title;
  final String? subtitle;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(AppRadius.md);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? context.appAccent.withValues(alpha: 0.08)
            : context.appSurface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? context.appAccent : context.appHairline,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(borderRadius: radius),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm + 2,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // On the title's first line at any text size (owner,
                // 2026-11-11, XC-50.6), not a fixed 1 px from the top.
                FirstLineIcon(
                  selected ? AppIcons.radioOn : AppIcons.roundCheckOff,
                  style: theme.textTheme.titleSmall,
                  size: 20,
                  color: selected
                      ? context.appAccent
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleSmall),
                      if (subtitle != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          subtitle!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: context.appSecondaryText,
                          ),
                        ),
                      ],
                      if (child != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        child!,
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
