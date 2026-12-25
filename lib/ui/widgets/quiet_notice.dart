import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// Calm emphasis for an important qualifier or active conversation mode.
/// Not an error or notification; interactive only where it names what a tap
/// picks ([onTap]: the Workshop's Working on line).
class QuietNotice extends StatelessWidget {
  const QuietNotice({
    super.key,
    required this.text,
    required this.icon,
    this.textAlign,
    this.maxLines,
    this.trailingIcon,
    this.onTap,
  });

  final String text;
  final IconData icon;

  /// How the lines of a wrapped note align. Chat's notes over the message box
  /// centre theirs, so a note that wraps reads as the one-line pill does
  /// (XC-50.5).
  final TextAlign? textAlign;

  /// At most this many lines, the last cut with an ellipsis; null wraps
  /// the whole text.
  final int? maxLines;

  /// After the text, as [icon] is before it (the same size, gap and colour),
  /// so the words stay in the pill's middle: the Working on line's ▾.
  final IconData? trailingIcon;

  /// Makes the pill one ink-responding tap target, its tint unchanged. The
  /// caller names it for screen readers (a button with a tooltip).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(AppRadius.sm);
    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: colors.onSecondaryContainer),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              text,
              textAlign: textAlign,
              maxLines: maxLines,
              overflow: maxLines == null ? null : TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (trailingIcon case final trailing?) ...[
            const SizedBox(width: AppSpacing.xs),
            Icon(trailing, size: 16, color: colors.onSecondaryContainer),
          ],
        ],
      ),
    );
    if (onTap == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.secondaryContainer,
          borderRadius: radius,
        ),
        child: content,
      );
    }
    // The tint on a Material, so the ink shows over it.
    return Material(
      color: colors.secondaryContainer,
      borderRadius: radius,
      child: InkWell(borderRadius: radius, onTap: onTap, child: content),
    );
  }
}
