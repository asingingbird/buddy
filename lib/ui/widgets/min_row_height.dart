import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Keeps wrapped two-line tiles level with their neighbours. ListTile's
/// compact branch uses text plus twice minVerticalPadding (often 62 px),
/// ignoring minTileHeight. Centre that tile without enlarging its tap region.
class MinRowHeight extends StatelessWidget {
  const MinRowHeight({super.key, required this.child, this.minHeight = 72});

  final Widget child;
  final double minHeight;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: minHeight),
    child: Align(heightFactor: 1, child: child),
  );
}

/// The cursor of [FilledMinRow] and [FilledMinCheckRow] on a computer: the
/// hand while the row takes a tap, the arrow when it takes none, as a
/// ListTile's (an InkWell's own default is the arrow off the web).
const MouseCursor _rowMouseCursor = WidgetStateMouseCursor.clickable;

/// A row of Settings' list or of a Settings card that keeps
/// [MinRowHeight]'s 72 px floor with its press, hover and focus highlight
/// filling the whole row, not only the shorter tile centred in it (owner,
/// 2026-11-27, SET-51.17 A): About's stacked rows are boxes under
/// full-width dividers, and the list's first row stands 16 px under the
/// top bar (the layer rule, DESIGN.md §4). [tile] is the row's ListTile
/// with no onTap of its own: the row takes the tap, and is read as one
/// button with the tile's words. A tile with a control of its own (MCP
/// servers' ⋮) passes [merge] false: the row is then read as a ListTile
/// is, its control a stop of its own (owner, 2026-11-27, SET51.17-SCOPE B).
/// On a computer the row shows the hand, as a ListTile with a tap does, and
/// the arrow when it takes no tap; the tile's own control keeps its cursor
/// (owner, 2026-11-28, REG-315.1 A).
/// Agents', Skills' and the agent editor's MCP rows are built so too (owner,
/// 2026-11-28, XC-72.1 A); [focusNode] is the row's own, as a ListTile's.
class FilledMinRow extends StatelessWidget {
  const FilledMinRow({
    super.key,
    required this.tile,
    required this.onTap,
    this.minHeight = 72,
    this.merge = true,
    this.focusNode,
  });

  final Widget tile;
  final VoidCallback? onTap;
  final double minHeight;
  final bool merge;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final row = Semantics(
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        mouseCursor: _rowMouseCursor,
        focusNode: focusNode,
        // The tile's own highlight shape (a box in stacked rows).
        customBorder:
            ListTileTheme.of(context).shape ??
            Theme.of(context).listTileTheme.shape,
        child: MinRowHeight(
          minHeight: minHeight,
          // The tile takes no tap, so it would ask for the arrow over the
          // row's hand: it leaves the cursor to the row.
          child: ListTileTheme.merge(
            mouseCursor: const WidgetStatePropertyAll<MouseCursor?>(
              MouseCursor.defer,
            ),
            child: tile,
          ),
        ),
      ),
    );
    return merge ? MergeSemantics(child: row) : row;
  }
}

/// A [CheckboxListTile] row of a Settings card that keeps [MinRowHeight]'s
/// 72 px floor with its press, hover and focus highlight filling the whole
/// row, as [FilledMinRow]'s (owner, 2026-11-27, SET51.17-SCOPE B: Back up's
/// and Restore's Include rows, boxes under full-width dividers). The row
/// takes the tap, and the keyboard's focus, and toggles [tile] as the tile
/// itself would; [tile], drawn as given, takes neither, and the row is read
/// as its checkbox with the tile's words. On a computer it shows the hand,
/// as [FilledMinRow] does.
class FilledMinCheckRow extends StatelessWidget {
  const FilledMinCheckRow({super.key, required this.tile, this.minHeight = 72});

  final CheckboxListTile tile;
  final double minHeight;

  void _toggle() {
    final onChanged = tile.onChanged!;
    switch (tile.value) {
      case false:
        onChanged(true);
      case true:
        onChanged(tile.tristate ? null : false);
      case null:
        onChanged(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = (tile.enabled ?? true) && tile.onChanged != null;
    return MergeSemantics(
      child: InkWell(
        onTap: enabled ? _toggle : null,
        mouseCursor: _rowMouseCursor,
        customBorder:
            ListTileTheme.of(context).shape ??
            Theme.of(context).listTileTheme.shape,
        child: MinRowHeight(
          minHeight: minHeight,
          child: ExcludeFocus(child: IgnorePointer(child: tile)),
        ),
      ),
    );
  }
}

/// An [ExpansionTile] header's two lines, its title and grey line, given as
/// the tile's title so the row keeps the 72 px floor: laid out as ListTile
/// lays out a two-line row (the title's baseline 32 px down, the grey
/// line's 52) while they fit it, and once the grey line wraps, the two
/// together centred in the 72 px row or growing it, as [MinRowHeight] keeps
/// a wrapped tile. ListTile's own two-line layout drops under 72 px once its
/// grey line wraps, and an ExpansionTile's header can't be wrapped (owner,
/// 2026-11-27, SET51.17-SCOPE B: the provider cards' top rows).
class MinHeightHeaderLines extends MultiChildRenderObjectWidget {
  MinHeightHeaderLines({
    super.key,
    required Widget title,
    required Widget subtitle,
  }) : super(children: [title, subtitle]);

  static _HeaderGeometry _geometry(BuildContext context) {
    final tile = ListTileTheme.of(context);
    final text = Theme.of(context).textTheme;
    return (
      padding: tile.minVerticalPadding ?? 8,
      title:
          (tile.titleTextStyle ?? text.bodyLarge)?.textBaseline ??
          TextBaseline.alphabetic,
      subtitle:
          (tile.subtitleTextStyle ?? text.bodyMedium)?.textBaseline ??
          TextBaseline.alphabetic,
      direction: Directionality.of(context),
    );
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeaderLines(_geometry(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderHeaderLines).geometry = _geometry(context);
}

typedef _HeaderGeometry = ({
  double padding,
  TextBaseline title,
  TextBaseline subtitle,
  TextDirection direction,
});

class _HeaderLinesParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeaderLines extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeaderLinesParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeaderLinesParentData> {
  _RenderHeaderLines(this._geometry);

  _HeaderGeometry _geometry;
  set geometry(_HeaderGeometry value) {
    if (value == _geometry) return;
    _geometry = value;
    markNeedsLayout();
  }

  /// ListTile's two-line row (Material 3, standard density): its height and
  /// where the title's and the grey line's baselines sit in it.
  static const double _row = 72;
  static const double _titleBaseline = 32;
  static const double _subtitleBaseline = 52;

  RenderBox get _title => firstChild!;
  RenderBox get _subtitle => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeaderLinesParentData) {
      child.parentData = _HeaderLinesParentData();
    }
  }

  /// The block's size and its two lines' places, in it.
  (Size, Offset, Offset) _layout(
    BoxConstraints constraints, {
    required bool dry,
  }) {
    final lines = BoxConstraints(maxWidth: constraints.maxWidth);
    final Size title;
    final Size subtitle;
    final double titleBaseline;
    final double subtitleBaseline;
    if (dry) {
      title = _title.getDryLayout(lines);
      subtitle = _subtitle.getDryLayout(lines);
      titleBaseline =
          _title.getDryBaseline(lines, _geometry.title) ?? title.height;
      subtitleBaseline =
          _subtitle.getDryBaseline(lines, _geometry.subtitle) ??
          subtitle.height;
    } else {
      _title.layout(lines, parentUsesSize: true);
      _subtitle.layout(lines, parentUsesSize: true);
      title = _title.size;
      subtitle = _subtitle.size;
      titleBaseline =
          _title.getDistanceToBaseline(_geometry.title, onlyReal: true) ??
          title.height;
      subtitleBaseline =
          _subtitle.getDistanceToBaseline(_geometry.subtitle, onlyReal: true) ??
          subtitle.height;
    }
    final block = _row - 2 * _geometry.padding;
    final width = constraints.constrainWidth(
      math.max(title.width, subtitle.width),
    );
    double x(Size line) =>
        _geometry.direction == TextDirection.rtl ? width - line.width : 0;
    // As ListTile places a two-line row's lines, in the block its padding
    // leaves.
    var titleY = _titleBaseline - _geometry.padding - titleBaseline;
    var subtitleY = _subtitleBaseline - _geometry.padding - subtitleBaseline;
    final overlap = math.max(titleY + title.height - subtitleY, 0.0) / 2;
    titleY -= overlap;
    subtitleY += overlap;
    if (titleY >= 0 && subtitleY + subtitle.height <= block) {
      return (
        constraints.constrain(Size(width, block)),
        Offset(x(title), titleY),
        Offset(x(subtitle), subtitleY),
      );
    }
    // A wrapped line: the two together, centred in the block or growing it.
    final content = title.height + subtitle.height;
    final height = math.max(block, content);
    final top = (height - content) / 2;
    return (
      constraints.constrain(Size(width, height)),
      Offset(x(title), top),
      Offset(x(subtitle), top + title.height),
    );
  }

  @override
  void performLayout() {
    final (size, title, subtitle) = _layout(constraints, dry: false);
    this.size = size;
    (_title.parentData! as _HeaderLinesParentData).offset = title;
    (_subtitle.parentData! as _HeaderLinesParentData).offset = subtitle;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, dry: true).$1;

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final lines = BoxConstraints(maxWidth: constraints.maxWidth);
    final own = _title.getDryBaseline(lines, baseline);
    if (own == null) return null;
    return _layout(constraints, dry: true).$2.dy + own;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    _title.getMinIntrinsicWidth(double.infinity),
    _subtitle.getMinIntrinsicWidth(double.infinity),
  );

  @override
  double computeMaxIntrinsicWidth(double height) => math.max(
    _title.getMaxIntrinsicWidth(double.infinity),
    _subtitle.getMaxIntrinsicWidth(double.infinity),
  );

  @override
  double computeMinIntrinsicHeight(double width) =>
      _layout(BoxConstraints(maxWidth: width), dry: true).$1.height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
