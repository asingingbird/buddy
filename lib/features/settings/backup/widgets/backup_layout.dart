import 'package:material_ui/material_ui.dart';

import '../../../../ui/app_icons.dart';
import '../../../../ui/tokens.dart';
import '../../../../ui/widgets/first_line_icon.dart';
import '../../../../ui/widgets/whole_words_text.dart';

/// Both responsibilities remain visible together on wide settings pages.
class BackupTwoColumns extends StatelessWidget {
  const BackupTwoColumns({super.key, required this.left, required this.right});
  final Widget left;
  final Widget right;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (MediaQuery.sizeOf(context).width >= 680 &&
          constraints.maxWidth >= 600) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 6, child: left),
            const SizedBox(width: AppSpacing.lg),
            Expanded(flex: 5, child: right),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          left,
          const SizedBox(height: AppSpacing.lg),
          right,
        ],
      );
    },
  );
}

/// The page's sticky action bar. What else runs is the page's notice, not a
/// line here, so the bar never grows with it (owner, 2026-11-08, REG-229).
class BackupBottomBar extends StatelessWidget {
  const BackupBottomBar({
    super.key,
    required this.summary,
    required this.actions,
    this.supporting,
  });
  final String summary;
  final String? supporting;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final text = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(summary, style: theme.textTheme.titleSmall),
          if (supporting != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              supporting!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
      if (constraints.maxWidth >= 520) {
        return Row(
          children: [
            Expanded(child: text),
            const SizedBox(width: AppSpacing.md),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .6),
              // A wrapped run ends where the one-line run does (DATA-46.5).
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: actions,
              ),
            ),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          text,
          const SizedBox(height: AppSpacing.sm),
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.sm),
            actions[i],
          ],
        ],
      );
    },
  );
}

class BackupIconBadge extends StatelessWidget {
  const BackupIconBadge({
    super.key,
    required this.icon,
    this.error = false,
    this.small = false,
    this.neutral = false,
  });
  final IconData icon;
  final bool error;
  final bool small;
  final bool neutral;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: small ? 36 : 48,
      height: small ? 36 : 48,
      decoration: BoxDecoration(
        color: neutral
            ? context.appSurfaceSecondary
            : error
            ? cs.errorContainer
            : cs.primaryContainer,
        shape: small ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: small ? BorderRadius.circular(AppRadius.sm) : null,
        border: neutral ? Border.all(color: context.appHairline) : null,
      ),
      child: Icon(
        icon,
        size: small ? 20 : 24,
        color: neutral
            ? cs.onSurfaceVariant
            : error
            ? cs.onErrorContainer
            : cs.onPrimaryContainer,
      ),
    );
  }
}

/// A highlighted [warning] (the default) or neutral note; its icon sits on
/// the first line of the text at any size (XC-41.1).
class BackupNotice extends StatelessWidget {
  const BackupNotice({super.key, required this.text, this.warning = true});
  final String text;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final style = theme.textTheme.bodySmall?.copyWith(color: cs.onSurface);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: warning
            ? cs.error.withValues(alpha: .08)
            : context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FirstLineIcon(
            AppIcons.statusWarning,
            style: style,
            size: 16,
            color: warning ? cs.error : cs.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

/// A small spinner and [text] for work in progress on a card, such as a
/// picked backup that is still being copied (REG-239); [centered] centres the
/// pair, as under a state card's buttons (REG-249.2).
class BackupBusyLine extends StatelessWidget {
  const BackupBusyLine({super.key, required this.text, this.centered = false});
  final String text;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Row(
      mainAxisAlignment: centered
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          fit: centered ? FlexFit.loose : FlexFit.tight,
          child: Text(text, style: style),
        ),
      ],
    );
  }
}

/// A restore summary's label and value, side by side in half the row each;
/// where a word of the label wouldn't fit its half (large text on a phone),
/// or a line of the value wouldn't fit on one line in its half, the value
/// goes under the label instead, at the row's width (DATA-45, DATA-51
/// line 2), in every language (owner, 2026-12-01, SE3-SKIPPED-KEYS-LENGTH
/// C: English kept a wrapping value beside its label before).
class BackupSummaryRow extends StatelessWidget {
  const BackupSummaryRow({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w500,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final half = (constraints.maxWidth - AppSpacing.md) / 2;
          // Each line of the value whole on one line beside the label, or
          // the whole value under it: a Chinese phrase stays intact, and an
          // English sentence reads at the card's width rather than in a
          // narrow column.
          final fits =
              WholeWordsText.longestWord(context, label, style: labelStyle) <=
                  half &&
              value
                  .split('\n')
                  .every(
                    (line) =>
                        WholeWordsText.lineCount(
                          context,
                          line,
                          style: valueStyle,
                          width: half,
                        ) ==
                        1,
                  );
          if (!fits) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: labelStyle),
                const SizedBox(height: AppSpacing.xs),
                Text(value, style: valueStyle),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(label, style: labelStyle)),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(value, textAlign: TextAlign.end, style: valueStyle),
              ),
            ],
          );
        },
      ),
    );
  }
}

class BackupFileReceipt extends StatelessWidget {
  const BackupFileReceipt({super.key, required this.name, required this.size});
  final String name;
  final String size;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm + AppSpacing.actionGap,
    ),
    decoration: BoxDecoration(
      color: context.appSurfaceSecondary,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: context.appHairline),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          AppIcons.backupArchive,
          size: 18,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: name,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                TextSpan(
                  text: ' · $size',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
