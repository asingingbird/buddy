import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ChildLayoutHelper,
        ChildLayouter,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';
import '../tokens.dart';

/// The action footer shown at the bottom of a provider card: Edit · Browse ·
/// Model · Remove.
///
/// Shared by the LLM Providers screen and the cloud-speech provider cards in
/// Voice & Speech settings so both render an identical row (same icons, labels,
/// density, spacing and destructive-colour treatment) instead of drifting copies.
/// Any button whose callback is null is omitted, so a surface that can't support
/// an action (e.g. no model-listing endpoint to browse) just leaves it out.
///
/// One evenly spaced row where it fits; otherwise two rows of two, each
/// column centred in its half of the card, Remove last (owner, 2026-11-11,
/// SET-33.17). A column's buttons are as wide as its widest and start their
/// icons at one edge, so Edit's and Model's icons line up rather than each
/// being centred by its own label.
class ProviderActionsFooter extends StatelessWidget {
  const ProviderActionsFooter({
    super.key,
    required this.editLabel,
    required this.browseLabel,
    required this.modelLabel,
    required this.removeLabel,
    this.onEdit,
    this.onBrowse,
    this.onAddModel,
    this.onRemove,
  });

  final String editLabel;
  final String browseLabel;
  final String modelLabel;
  final String removeLabel;
  final VoidCallback? onEdit;
  final VoidCallback? onBrowse;
  final VoidCallback? onAddModel;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const compact = VisualDensity.standard;
    // Start-aligned content: a button widened to its column's width keeps its
    // icon at the column's start edge. At its own width it looks the same.
    const alignment = AlignmentDirectional.centerStart;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xs),
      child: _ActionsLayout(
        children: [
          if (onEdit != null)
            TextButton.icon(
              icon: const Icon(AppIcons.edit, size: 18),
              label: Text(editLabel),
              style: TextButton.styleFrom(
                visualDensity: compact,
                foregroundColor: context.appAccentText,
                alignment: alignment,
              ),
              onPressed: onEdit,
            ),
          if (onBrowse != null)
            TextButton.icon(
              icon: const Icon(AppIcons.browseModels, size: 18),
              label: Text(browseLabel),
              style: TextButton.styleFrom(
                visualDensity: compact,
                foregroundColor: context.appAccentText,
                alignment: alignment,
              ),
              onPressed: onBrowse,
            ),
          if (onAddModel != null)
            TextButton.icon(
              icon: const Icon(AppIcons.add, size: 18),
              label: Text(modelLabel),
              style: TextButton.styleFrom(
                visualDensity: compact,
                foregroundColor: context.appAccentText,
                alignment: alignment,
              ),
              onPressed: onAddModel,
            ),
          if (onRemove != null)
            TextButton.icon(
              icon: const Icon(AppIcons.delete, size: 18),
              label: Text(removeLabel),
              style: TextButton.styleFrom(
                visualDensity: compact,
                foregroundColor: cs.error,
                alignment: alignment,
              ),
              onPressed: onRemove,
            ),
        ],
      ),
    );
  }
}

/// The footer's buttons in one evenly spaced row while their widths fit;
/// otherwise in rows of two, the first, third… in the start half and the
/// others in the end half. Each column is as wide as its widest button
/// (capped at the half) and centred in its half; each button is vertically
/// centred in its row.
class _ActionsLayout extends MultiChildRenderObjectWidget {
  const _ActionsLayout({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderActionsLayout(Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderActionsLayout renderObject,
  ) => renderObject.textDirection = Directionality.of(context);
}

class _ActionsLayoutData extends ContainerBoxParentData<RenderBox> {}

class _RenderActionsLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ActionsLayoutData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ActionsLayoutData> {
  _RenderActionsLayout(this._textDirection);

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ActionsLayoutData) {
      child.parentData = _ActionsLayoutData();
    }
  }

  /// Lays the children out by [layoutChild] within [constraints] and returns
  /// the size; with [place], also sets their offsets.
  Size _layout(
    BoxConstraints constraints,
    ChildLayouter layoutChild, {
    required bool place,
  }) {
    final children = getChildrenAsList();
    final width = constraints.maxWidth;
    final rtl = _textDirection == TextDirection.rtl;
    void put(RenderBox child, double x, double y) {
      if (!place) return;
      (child.parentData! as _ActionsLayoutData).offset = Offset(
        rtl ? width - x - child.size.width : x,
        y,
      );
    }

    final natural = [
      for (final c in children) layoutChild(c, BoxConstraints(maxWidth: width)),
    ];
    final total = natural.fold(0.0, (sum, s) => sum + s.width);
    if (total <= width || !width.isFinite) {
      final height = natural.fold(0.0, (h, s) => math.max(h, s.height));
      final gap = width.isFinite
          ? (width - total) / (children.length + 1)
          : 0.0;
      var x = gap;
      for (var i = 0; i < children.length; i++) {
        put(children[i], x, (height - natural[i].height) / 2);
        x += natural[i].width + gap;
      }
      return constraints.constrain(
        Size(width.isFinite ? width : total, height),
      );
    }

    final half = width / 2;
    final columns = [
      for (var c = 0; c < 2; c++)
        math.min(
          half,
          [
            for (var i = c; i < children.length; i += 2) natural[i].width,
          ].fold(0.0, math.max),
        ),
    ];
    final sizes = [
      for (var i = 0; i < children.length; i++)
        layoutChild(
          children[i],
          BoxConstraints.tightFor(width: columns[i % 2]),
        ),
    ];
    var top = 0.0;
    for (var i = 0; i < children.length; i += 2) {
      final row = math.max(
        sizes[i].height,
        i + 1 < children.length ? sizes[i + 1].height : 0.0,
      );
      for (var j = i; j < math.min(i + 2, children.length); j++) {
        final c = j % 2;
        put(
          children[j],
          c * half + (half - columns[c]) / 2,
          top + (row - sizes[j].height) / 2,
        );
      }
      top += row;
    }
    return constraints.constrain(Size(width, top));
  }

  @override
  void performLayout() {
    size = _layout(constraints, ChildLayoutHelper.layoutChild, place: true);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, ChildLayoutHelper.dryLayoutChild, place: false);

  @override
  double computeMinIntrinsicWidth(double height) => getChildrenAsList().fold(
    0.0,
    (w, c) => math.max(w, c.getMinIntrinsicWidth(double.infinity)),
  );

  @override
  double computeMaxIntrinsicWidth(double height) => getChildrenAsList().fold(
    0.0,
    (w, c) => w + c.getMaxIntrinsicWidth(double.infinity),
  );

  @override
  double computeMinIntrinsicHeight(double width) => _layout(
    BoxConstraints(maxWidth: width),
    ChildLayoutHelper.dryLayoutChild,
    place: false,
  ).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToHighestActualBaseline(baseline);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
