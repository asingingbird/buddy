import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'control_hit_target.dart';
import 'pill_list_editor.dart' show PinMarkPainter;
import 'whole_words_text.dart';

/// A "Recently …" card: a framed box with a history sign, its [title], a
/// pencil that edits the list ([editTooltip], [onEdit]) and the list's pills
/// ([children]). Weather's Recently used places and Lookup's Recently looked
/// up words share it, so the two read alike (owner, 2026-11-24: "add a
/// bounding box for the "recent" in lookup, like "recently used" in
/// weather").
class RecentlyCard extends StatelessWidget {
  const RecentlyCard({
    super.key,
    required this.title,
    required this.editTooltip,
    required this.onEdit,
    required this.pillSlack,
    required this.children,
  });

  final String title;
  final String editTooltip;
  final VoidCallback onEdit;

  /// How far each pill's 48 px touch area reaches past its drawn outline,
  /// above and below; 0 once the outline is 48 px or taller.
  final double pillSlack;

  /// The pills, laid out in a wrap 8 px apart on their outlines, the rows
  /// too: wrapped rows overlap their touch areas by [pillSlack] twice
  /// (owner, 2026-11-24, as the model picker's chips).
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                AppIcons.pastItems,
                size: 16,
                color: context.appSecondaryText,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: AppTypography.scaled(context, 1.0),
                    fontWeight: FontWeight.w600,
                    color: context.appSecondaryText,
                  ),
                ),
              ),
              // As a Weather country card's pencil.
              IconButton(
                visualDensity: VisualDensity.standard,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 32,
                ),
                icon: const Icon(AppIcons.edit, size: 16),
                tooltip: editTooltip,
                onPressed: onEdit,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.only(
              right: AppSpacing.md - AppSpacing.xs,
            ),
            child: RecentlyPillWrap(pillSlack: pillSlack, children: children),
          ),
        ],
      ),
    );
  }
}

/// [RecentlyPill]s in a wrap 8 px apart on their outlines, the wrapped rows
/// too, their 48 px touch areas overlapping between the rows by [pillSlack]
/// twice (owner, 2026-11-24, ROWS-1 B): a Recently card's pills, and the
/// Phrases under a Lookup entry. The first row's outlines stand [pillSlack]
/// under the wrap's top and the last row's [pillSlack] over its bottom.
class RecentlyPillWrap extends StatelessWidget {
  const RecentlyPillWrap({
    super.key,
    required this.pillSlack,
    required this.children,
  });

  /// [RecentlyCard.pillSlack]: [RecentlyPill.rowSlack].
  final double pillSlack;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: AppSpacing.sm,
    runSpacing: AppSpacing.sm - 2 * pillSlack,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final child in children) _EvenSlack(slack: pillSlack, child: child),
    ],
  );
}

/// A Recently card's pill: Weather's Recently used places and Lookup's
/// Recently looked up words, drawn alike (owner, 2026-11-25, the follow-up
/// to TOOLS-48 line 4 A: "make Lookup's pills match Weather's grey ones").
/// A plain grey pill, the shape of a country card's city pill, highlighted
/// whole under the mouse (owner, 2026-11-20); a pinned one carries the small
/// pin inside its top end corner and says Pinned (PILL-1 B). As wide as its
/// [label], up to the card's width; past that the label wraps between words
/// (XC-45.12) and the pill grows taller. Lookup's Phrases under an entry are
/// drawn as these pills too (owner, 2026-11-30, TOOLS-54.1 A).
class RecentlyPill extends StatelessWidget {
  const RecentlyPill({
    super.key,
    required this.label,
    required this.pinned,
    required this.onTap,
    this.japanese = false,
  });

  final String label;
  final bool pinned;
  final VoidCallback onTap;

  /// Draws [label] in the Japanese fonts ([AppTypography.japanese]), as
  /// Lookup draws a phrase with kana.
  final bool japanese;

  /// The pill's drawn height for a label of [lines] lines: text grows the
  /// drawn pill; accessibility only grows the room around it. Weather's
  /// city pills are drawn so too.
  static double paintHeight(BuildContext context, {int lines = 1}) {
    final fs = Theme.of(context).textTheme.bodyMedium?.fontSize ?? 12.0;
    final scaled = MediaQuery.textScalerOf(context).scale(fs);
    return (scaled * 1.35 * lines + AppSpacing.md).clamp(34.0, 72.0 * lines);
  }

  /// The label's style, as the pill's [Material] draws it; Weather's city
  /// pills share it.
  static TextStyle labelStyle(BuildContext context) =>
      (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).merge(
        const TextStyle(fontWeight: FontWeight.w500),
      );

  /// How far a one-line pill's 48 px touch area reaches past its outline,
  /// above and below: [RecentlyCard.pillSlack].
  static double rowSlack(BuildContext context) =>
      math.max(0.0, (kMinInteractiveDimension - paintHeight(context)) / 2);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final radius = BorderRadius.circular(AppRadius.sm);
    final style = japanese
        ? AppTypography.japanese(labelStyle(context))
        : labelStyle(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final lines = WholeWordsText.lineCount(
          context,
          label,
          style: style,
          width: constraints.maxWidth - AppSpacing.md * 2,
        );
        // Read as a button with its label, and as Pinned when it is.
        return Semantics(
          container: true,
          button: true,
          value: pinned ? l10n.pillListPinned : null,
          child: ControlHitTarget(
            child: SizedBox(
              height: paintHeight(context, lines: lines),
              child: Material(
                color: context.appSurface,
                shape: RoundedRectangleBorder(
                  borderRadius: radius,
                  side: BorderSide(color: context.appHairline),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: radius,
                  child: CustomPaint(
                    foregroundPainter: pinned
                        ? PinMarkPainter(
                            color: context.appAccent,
                            textDirection: Directionality.of(context),
                          )
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      // As wide as the label's longest line: the pill
                      // doesn't stretch past its label.
                      child: Center(
                        widthFactor: 1,
                        child: DefaultTextStyle.merge(
                          textWidthBasis: TextWidthBasis.longestLine,
                          child: WholeWordsText(
                            label,
                            textAlign: TextAlign.center,
                            style: style,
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
      },
    );
  }
}

/// Gives a pill drawn taller than the others (a name on two lines) the
/// [slack] the others keep above and below their outlines, measured from its
/// own outline, so the rows around it, which overlap the touch areas by that
/// much, still stand 8 px off its outline and stop short of it. A pill
/// taller than its 48 px touch area gets the whole slack; one still inside
/// it, as a two-line pill at a small Text size, what its touch area leaves
/// short of it (owner, 2026-11-25, REG-312 line 8 A: ROWS-1 B as written).
class _EvenSlack extends SingleChildRenderObjectWidget {
  const _EvenSlack({required this.slack, required super.child});

  final double slack;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEvenSlack(slack);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderEvenSlack renderObject,
  ) => renderObject.slack = slack;
}

class _RenderEvenSlack extends RenderShiftedBox {
  _RenderEvenSlack(this._slack) : super(null);

  double _slack;
  set slack(double value) {
    if (value == _slack) return;
    _slack = value;
    markNeedsLayout();
  }

  /// What is added above and below a pill [height] tall, before it is laid
  /// out (intrinsics, dry layout), where its outline isn't known yet.
  double _pad(double height) => height > kMinInteractiveDimension ? _slack : 0;

  /// What is added above and below [child], laid out: the slack less what
  /// its touch area already reaches past its drawn outline (the control in
  /// its [ControlHitTarget]).
  double _padAround(RenderBox child) {
    final box = child.size.height;
    final outline = ControlHitTarget.drawnHeightUnder(child);
    if (outline == null) return _pad(box);
    final pad = _slack - (box - outline) / 2;
    // A one-line pill's touch area already reaches the slack past it.
    return pad < 0.01 ? 0 : pad;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final height = super.computeMinIntrinsicHeight(width);
    return height + 2 * _pad(height);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final height = super.computeMaxIntrinsicHeight(width);
    return height + 2 * _pad(height);
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final size = child?.getDryLayout(constraints) ?? Size.zero;
    return constraints.constrain(
      Size(size.width, size.height + 2 * _pad(size.height)),
    );
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final pad = _padAround(child);
    (child.parentData! as BoxParentData).offset = Offset(0, pad);
    size = constraints.constrain(
      Size(child.size.width, child.size.height + 2 * pad),
    );
  }
}
