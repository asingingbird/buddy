import 'package:material_ui/material_ui.dart';

import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';

class SettingsInfoBanner extends StatelessWidget {
  const SettingsInfoBanner({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final textStyle = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
      height: 1.5,
    );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      // Centred, not top-aligned: the icon labels the whole message rather
      // than its first line, so it belongs in the middle of the box however
      // many lines the text wraps to.
      child: Row(
        children: [
          Icon(
            AppIcons.statusInfo,
            size: LabelIconSize.forFontSize(textStyle?.fontSize),
            color: cs.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(text, style: textStyle)),
        ],
      ),
    );
  }
}

class SettingsSectionLabel extends StatelessWidget {
  const SettingsSectionLabel({
    super.key,
    required this.label,
    this.upperCase = true,
  });

  final String label;

  /// False for a label already cased as shown, such as one naming the
  /// user's own content (an agent's name keeps its case).
  final bool upperCase;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    // Section labels are navigable headings, like Weather's section labels.
    return Semantics(
      container: true,
      header: true,
      child: Text(
        upperCase ? label.toUpperCase() : label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: cs.onSurfaceVariant,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

/// A bounded settings surface. Its text and outlined buttons use
/// `appAccentText`: the accent fill reads only 4.31:1 on the card.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.child});

  final Widget child;

  /// The card's fill, 16 px corners and hairline outline.
  static BoxDecoration decorationOf(BuildContext context) => BoxDecoration(
    color: context.appSurface,
    borderRadius: BorderRadius.circular(AppRadius.md),
    border: Border.all(color: context.appHairline),
  );

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadius.md);
    final ink = context.appAccentText;
    final text = TextButtonTheme.of(context);
    final outlined = OutlinedButtonTheme.of(context);
    return DecoratedBox(
      decoration: decorationOf(context),
      // A transparent Material lets ListTile children paint their ink/hover/
      // background correctly (a bare DecoratedBox has no Material ancestor);
      // ClipRRect keeps those effects inside the rounded corners.
      child: ClipRRect(
        borderRadius: radius,
        child: Material(
          type: MaterialType.transparency,
          child: TextButtonTheme(
            data: TextButtonThemeData(
              style: TextButton.styleFrom(
                foregroundColor: ink,
              ).merge(text.style),
            ),
            child: OutlinedButtonTheme(
              data: OutlinedButtonThemeData(
                style: OutlinedButton.styleFrom(
                  foregroundColor: ink,
                ).merge(outlined.style),
              ),
              child: _OutsideButtonThemes(
                text: text,
                outlined: outlined,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Rows stacked as boxes in a card, each after a full-width divider: a
/// row's hover, focus and press highlight fills its whole box rather than
/// the list rows' rounded rect inside it, and the card's rounded corners
/// clip the first and last. For a card that draws its own dividers; a
/// [StackedRowsCard] draws them. Every card whose rows are divided so takes
/// it (owner, 2026-11-16 for the options panel's cards, 2026-11-20 for
/// Settings'); rows not divided so, and rows behind inset dividers, keep the
/// theme's rounded shape.
class StackedRows extends StatelessWidget {
  const StackedRows({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ListTileTheme.merge(shape: const RoundedRectangleBorder(), child: child);
}

/// A [SettingsCard] of [StackedRows], each after a full-width divider: the
/// options panel's AGENTS card (Chat, the Workshop, Draw) and the cards of
/// the Skills and MCP servers sheets it opens.
class StackedRowsCard extends StatelessWidget {
  const StackedRowsCard({super.key, required this.rows});

  final List<Widget> rows;

  /// The full-width divider before every row but the first.
  static Widget dividerOf(BuildContext context) => Divider(
    height: 1,
    thickness: 1,
    color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.6),
  );

  @override
  Widget build(BuildContext context) {
    final divider = dividerOf(context);
    return SettingsCard(
      child: StackedRows(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, row) in rows.indexed) ...[if (i > 0) divider, row],
          ],
        ),
      ),
    );
  }
}

/// A [StackedRowsCard] for a list that can be long, as a sliver: the same
/// card ([SettingsCard.decorationOf]), rows and dividers
/// ([StackedRowsCard.dividerOf]), each row built as it scrolls into view.
/// The first and last rows' highlight follows the card's rounded corners,
/// where [StackedRowsCard] clips it: Saved words' list (owner, 2026-12-01:
/// "the list view of saved words should use similiar UI as the chat config
/// bar skill/mcp servers list").
class SliverStackedRowsCard extends StatelessWidget {
  const SliverStackedRowsCard({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    const corner = Radius.circular(AppRadius.md);
    return DecoratedSliver(
      decoration: SettingsCard.decorationOf(context),
      sliver: SliverList.separated(
        itemCount: itemCount,
        separatorBuilder: (context, _) => StackedRowsCard.dividerOf(context),
        // A transparent Material under each row, for its ink, which the
        // card's fill would otherwise hide.
        itemBuilder: (context, i) => Material(
          type: MaterialType.transparency,
          child: ListTileTheme.merge(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(
                top: i == 0 ? corner : Radius.zero,
                bottom: i == itemCount - 1 ? corner : Radius.zero,
              ),
            ),
            child: itemBuilder(context, i),
          ),
        ),
      ),
    );
  }
}

/// Keeps [SettingsCard]'s button ink on the card. A dialog or sheet opened
/// from inside a card captures the themes around the context that opened it;
/// captured nearer than the card's own button themes, this restores the
/// button themes from outside the card, so the route's buttons are unchanged.
class _OutsideButtonThemes extends InheritedTheme {
  const _OutsideButtonThemes({
    required this.text,
    required this.outlined,
    required super.child,
  });

  final TextButtonThemeData text;
  final OutlinedButtonThemeData outlined;

  @override
  Widget wrap(BuildContext context, Widget child) => TextButtonTheme(
    data: text,
    child: OutlinedButtonTheme(data: outlined, child: child),
  );

  @override
  bool updateShouldNotify(_OutsideButtonThemes oldWidget) =>
      text != oldWidget.text || outlined != oldWidget.outlined;
}

class SettingsHeaderBadge extends StatelessWidget {
  static const double badgeWidth = 56.0;

  const SettingsHeaderBadge({
    super.key,
    required this.text,
    required this.bg,
    required this.fg,
    this.width,
  });

  final String text;
  final Color bg;
  final Color fg;

  /// Overrides [badgeWidth] when a screen sizes its badges together — the web
  /// search card measures one width for its status pill and both badges, so
  /// the right-hand column is a single size rather than three.
  final double? width;

  /// The badge's text style, before its colour: for a screen that sizes a
  /// badge to its own text.
  static TextStyle? textStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width ?? badgeWidth,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: textStyle(context)?.copyWith(color: fg),
      ),
    );
  }
}
