import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reorderable_grid/reorderable_grid.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_picker_sheet.dart';
import 'reorderable_grid_items.dart';
import 'whole_words_text.dart';

/// The shared editor for every list of pills the user owns: Lookup's recent
/// words, Weather's Recently used and a country's cities, a cloud speech
/// model's speakers and the model tags (owner, 2026-11-20). Outside it the
/// pills are plain, a pinned one marked by [PinMarkBorder] or
/// [PinMarkPainter]; the list's pencil raises this editor in a sheet
/// ([showPillListEditorSheet]), where each pill is a row with a drag handle,
/// the name, Pin and Remove. Pinned pills come first, tinted, with a line
/// under them (PILL-2 C), and a drag never crosses that line: each group is
/// its own reorderable grid.

/// One pill of a [PillListEditor].
class PillListItem {
  const PillListItem({
    required this.id,
    required this.label,
    this.pinned = false,
    this.removable = true,
    this.leading,
    this.tooltip,
  });

  /// The item's identity, stable across reorders, pins and renames.
  final Object id;
  final String label;
  final bool pinned;

  /// False for an item the app owns (the Local tag): its row has no ×.
  final bool removable;

  /// Drawn before the name, such as a tag's colour.
  final Widget? leading;

  /// The row's tooltip, such as a speaker's gender and description.
  final String? tooltip;
}

/// The pinned items of [items] first, in their order, then the others.
List<PillListItem> pinnedFirst(List<PillListItem> items) => [
  for (final item in items)
    if (item.pinned) item,
  for (final item in items)
    if (!item.pinned) item,
];

/// Raises the editor [builder] returns in the app's picker sheet, titled
/// [title] with the editor's hint under it, at the standard picker height, as
/// tall as the model picker (owner, 2026-11-20). [builder] runs in the sheet,
/// so it can watch the list it edits.
Future<void> showPillListEditorSheet(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
}) => showAppPickerSheet<void>(
  context: context,
  builder: (context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppPickerHeader(
        title: title,
        subtitle: AppLocalizations.of(context).pillListEditHint,
      ),
      Expanded(child: builder(context)),
    ],
  ),
);

/// The editor's scroll view: the pinned group, a line, the others, then
/// [footer] (a list's own way to add, if it has one).
class PillListEditor extends StatefulWidget {
  const PillListEditor({
    super.key,
    required this.items,
    required this.onReorder,
    required this.onPinnedChanged,
    required this.onRemove,
    this.onOpen,
    this.footer,
    this.closeWhenEmpty = false,
    this.deletes = false,
  });

  /// The list; the pinned items are shown first, in their order here.
  final List<PillListItem> items;

  /// The whole list's new order, pinned first, after a drag or a move.
  final ValueChanged<List<Object>> onReorder;

  final void Function(Object id, bool pinned) onPinnedChanged;
  final ValueChanged<Object> onRemove;

  /// Opens an item's details when its name is tapped (a speaker's editor).
  final ValueChanged<Object>? onOpen;

  final Widget? footer;

  /// Closes the sheet once the last item is removed: a list that is only
  /// ever filled by use (Lookup's recent words, Recently used, a country's
  /// cities) has nothing left to edit and hides behind it.
  final bool closeWhenEmpty;

  /// × deletes the item everywhere it is used, as a tag's does, so it is
  /// named Delete rather than Remove.
  final bool deletes;

  /// The least width a column gives its pills: room for the handle, a name
  /// and two buttons.
  static const double minPillWidth = 240;

  /// The handle's slot at a pill's start.
  static const double handleWidth = 40;

  @override
  State<PillListEditor> createState() => _PillListEditorState();
}

class _PillListEditorState extends State<PillListEditor> {
  /// The group a drag is under way in (true: the pinned), so the other fades.
  bool? _dragging;

  @override
  void didUpdateWidget(PillListEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.closeWhenEmpty &&
        widget.items.isEmpty &&
        oldWidget.items.isNotEmpty) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.items.isEmpty) Navigator.of(context).maybePop();
      });
    }
  }

  void _setDragging(bool? pinned) {
    if (!mounted || _dragging == pinned) return;
    // A drag ends as its proxy leaves the overlay, which may be mid-frame.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _setDragging(pinned),
      );
      return;
    }
    setState(() => _dragging = pinned);
  }

  @override
  Widget build(BuildContext context) {
    final pinned = [
      for (final item in widget.items)
        if (item.pinned) item,
    ];
    final others = [
      for (final item in widget.items)
        if (!item.pinned) item,
    ];
    // A drag or a screen reader's move in one group: the whole list's order,
    // with that group's [from] put at [to] (the index it ends up at).
    void reorder(bool inPinned, int from, int to) {
      final group = [...(inPinned ? pinned : others)];
      group.insert(to, group.removeAt(from));
      widget.onReorder([
        for (final item in inPinned ? group : pinned) item.id,
        for (final item in inPinned ? others : group) item.id,
      ]);
    }

    final footer = widget.footer;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            0,
          ),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              final layout = _PillGridLayout.of(
                context,
                widget.items,
                width: constraints.crossAxisExtent,
                hasOpen: widget.onOpen != null,
              );
              Widget group(List<PillListItem> items, bool inPinned) =>
                  SliverAnimatedOpacity(
                    // The group a drag can't reach fades while it lasts.
                    opacity: _dragging == null || _dragging == inPinned
                        ? 1
                        : 0.4,
                    duration: const Duration(milliseconds: 150),
                    sliver: _PillGroup(
                      items: items,
                      layout: layout,
                      onReorder: (from, to) => reorder(inPinned, from, to),
                      onDragStart: () => _setDragging(inPinned),
                      onDragEnd: () => _setDragging(null),
                      onPinnedChanged: widget.onPinnedChanged,
                      onRemove: widget.onRemove,
                      onOpen: widget.onOpen,
                      deletes: widget.deletes,
                    ),
                  );
              return SliverMainAxisGroup(
                slivers: [
                  if (pinned.isNotEmpty) group(pinned, true),
                  if (pinned.isNotEmpty && others.isNotEmpty)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                        child: Divider(height: 1),
                      ),
                    ),
                  if (others.isNotEmpty) group(others, false),
                ],
              );
            },
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
          ),
          sliver: SliverToBoxAdapter(
            child: footer == null
                ? const SizedBox.shrink()
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: footer,
                  ),
          ),
        ),
      ],
    );
  }
}

/// The columns and row height every group of one editor shares: as many
/// columns as give each pill [PillListEditor.minPillWidth], and rows as tall
/// as the longest name needs, its words never split (XC-45.12).
class _PillGridLayout {
  const _PillGridLayout({required this.columns, required this.rowHeight});

  final int columns;
  final double rowHeight;

  static const double _gap = AppSpacing.sm;

  static TextStyle? nameStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500);

  static _PillGridLayout of(
    BuildContext context,
    List<PillListItem> items, {
    required double width,
    required bool hasOpen,
  }) {
    final columns = math.max(
      1,
      ((width + _gap) / (PillListEditor.minPillWidth + _gap)).floor(),
    );
    final pillWidth = (width - _gap * (columns - 1)) / columns;
    final style = nameStyle(context);
    var lines = 1;
    var leading = false;
    for (final item in items) {
      leading |= item.leading != null;
    }
    // The handle, two 48 px buttons, and a leading mark with its gap.
    final chrome =
        PillListEditor.handleWidth +
        kMinInteractiveDimension * 2 +
        (leading ? _PillRow.leadingWidth + AppSpacing.sm : 0);
    for (final item in items) {
      lines = math.max(
        lines,
        WholeWordsText.lineCount(
          context,
          item.label,
          style: style,
          width: math.max(1, pillWidth - chrome),
        ),
      );
    }
    // A line's height in the names' style, as the names are scaled.
    final painter = TextPainter(
      text: TextSpan(style: DefaultTextStyle.of(context).style.merge(style)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final lineHeight = painter.preferredLineHeight;
    painter.dispose();
    return _PillGridLayout(
      columns: columns,
      rowHeight: math.max(
        kMinInteractiveDimension,
        lineHeight * lines + AppSpacing.sm * 2,
      ),
    );
  }

  SliverGridDelegate get delegate => SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisSpacing: _gap,
    crossAxisSpacing: _gap,
    mainAxisExtent: rowHeight,
  );
}

/// One group's grid: its own reorder scope, so a drag stays in the group.
class _PillGroup extends StatelessWidget {
  const _PillGroup({
    required this.items,
    required this.layout,
    required this.onReorder,
    required this.onDragStart,
    required this.onDragEnd,
    required this.onPinnedChanged,
    required this.onRemove,
    required this.onOpen,
    required this.deletes,
  });

  final List<PillListItem> items;
  final _PillGridLayout layout;
  final bool deletes;
  final ReorderCallback onReorder;
  final VoidCallback onDragStart;
  final VoidCallback onDragEnd;
  final void Function(Object id, bool pinned) onPinnedChanged;
  final ValueChanged<Object> onRemove;
  final ValueChanged<Object>? onOpen;

  @override
  Widget build(BuildContext context) => SliverReorderableGrid(
    gridDelegate: layout.delegate,
    itemCount: items.length,
    onReorder: onReorder,
    onReorderStart: (_) => onDragStart(),
    // The lifted pill only (DESIGN.md §2): its corners, a shadow as the
    // speakers' had, and a note of the drag's end when it leaves.
    proxyDecorator: (child, index, animation) => _DragPresence(
      onEnd: onDragEnd,
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) => Material(
          color: Colors.transparent,
          elevation: 6 * Curves.easeInOut.transform(animation.value),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: child,
        ),
      ),
    ),
    itemBuilder: (context, i) {
      final item = items[i];
      final open = onOpen;
      return reorderableGridItem(
        context,
        key: ValueKey(item.id),
        index: i,
        child: _PillRow(
          index: i,
          item: item,
          moveActions: reorderableGridMoveActions(
            context,
            index: i,
            count: items.length,
            onReorder: onReorder,
          ),
          onPinnedChanged: () => onPinnedChanged(item.id, !item.pinned),
          onRemove: item.removable ? () => onRemove(item.id) : null,
          onOpen: open == null ? null : () => open(item.id),
          deletes: deletes,
        ),
      );
    },
  );
}

/// Reports the drag's end when the lifted pill leaves the overlay, dropped
/// or cancelled: the grid tells only its start.
class _DragPresence extends StatefulWidget {
  const _DragPresence({required this.onEnd, required this.child});

  final VoidCallback onEnd;
  final Widget child;

  @override
  State<_DragPresence> createState() => _DragPresenceState();
}

class _DragPresenceState extends State<_DragPresence> {
  @override
  void dispose() {
    widget.onEnd();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A pill in the editor: the drag handle, the name, Pin and Remove, 48 px
/// tall at least, a pinned one tinted with a filled pin.
class _PillRow extends StatelessWidget {
  const _PillRow({
    required this.index,
    required this.item,
    required this.moveActions,
    required this.onPinnedChanged,
    required this.onRemove,
    required this.onOpen,
    required this.deletes,
  });

  /// A tag's colour mark.
  static const double leadingWidth = 10;

  final int index;
  final PillListItem item;
  final Map<CustomSemanticsAction, VoidCallback> moveActions;
  final VoidCallback onPinnedChanged;
  final VoidCallback? onRemove;
  final VoidCallback? onOpen;
  final bool deletes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = context.appAccent;
    final radius = BorderRadius.circular(AppRadius.sm);
    final leading = item.leading;
    final row = Row(
      children: [
        ReorderableGridDragStartListener(
          index: index,
          child: MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: SizedBox(
              width: PillListEditor.handleWidth,
              height: kMinInteractiveDimension,
              child: Icon(
                AppIcons.dragHandle,
                size: 18,
                color: context.appSecondaryText,
              ),
            ),
          ),
        ),
        if (leading != null) ...[
          SizedBox(width: leadingWidth, child: leading),
          const SizedBox(width: AppSpacing.sm),
        ],
        Expanded(
          child: WholeWordsText(
            item.label,
            style: _PillGridLayout.nameStyle(context),
          ),
        ),
        IconButton(
          tooltip: item.pinned
              ? l10n.pillListUnpin(item.label)
              : l10n.pillListPin(item.label),
          // Pin's highlight is the accent, ×'s the grey (owner, 2026-11-20).
          style: IconButton.styleFrom(
            hoverColor: accent.withValues(alpha: 0.14),
            highlightColor: accent.withValues(alpha: 0.2),
          ),
          isSelected: item.pinned,
          icon: Icon(AppIcons.pin, size: 18, color: context.appSecondaryText),
          selectedIcon: Icon(AppIcons.pinned, size: 18, color: accent),
          onPressed: onPinnedChanged,
        ),
        if (onRemove != null)
          IconButton(
            tooltip: deletes
                ? l10n.deleteNamed(item.label)
                : l10n.removeNamed(item.label),
            icon: Icon(
              AppIcons.close,
              size: 18,
              color: context.appSecondaryText,
            ),
            onPressed: onRemove,
          )
        else
          const SizedBox(width: kMinInteractiveDimension),
      ],
    );
    final open = onOpen;
    final tooltip = item.tooltip;
    // One stop per pill: its name, Pinned when it is, the moves within its
    // group, and Pin and Remove as buttons of their own inside it.
    final pill = Semantics(
      container: true,
      button: open != null,
      value: item.pinned ? l10n.pillListPinned : null,
      tooltip: tooltip,
      customSemanticsActions: moveActions,
      child: Material(
        color: item.pinned
            ? accent.withValues(alpha: dark ? 0.24 : 0.12)
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: radius,
        child: open == null
            ? row
            : InkWell(borderRadius: radius, onTap: open, child: row),
      ),
    );
    return tooltip == null || tooltip.isEmpty
        ? pill
        : Tooltip(
            message: tooltip,
            excludeFromSemantics: true,
            constraints: const BoxConstraints(maxWidth: 260),
            child: pill,
          );
  }
}

/// A rounded pill whose top end corner carries a small pin when [pinned]:
/// how a pinned item shows outside the editor (owner, 2026-11-20, PILL-1 B).
/// It draws the pill's own outline as [RoundedRectangleBorder] does, so a
/// chip keeps its look; the pin is a mark, not a button.
class PinMarkBorder extends RoundedRectangleBorder {
  const PinMarkBorder({
    super.side,
    super.borderRadius,
    required this.pinned,
    required this.markColor,
  });

  /// A chip's outline as Material 3 draws it (8 px corners), marked.
  factory PinMarkBorder.chip(BuildContext context, {required bool pinned}) =>
      PinMarkBorder(
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        pinned: pinned,
        markColor: context.appAccent,
      );

  final bool pinned;
  final Color markColor;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    super.paint(canvas, rect, textDirection: textDirection);
    if (pinned) paintPinMark(canvas, rect, markColor, textDirection);
  }

  @override
  PinMarkBorder copyWith({
    BorderSide? side,
    BorderRadiusGeometry? borderRadius,
  }) => PinMarkBorder(
    side: side ?? this.side,
    borderRadius: borderRadius ?? this.borderRadius,
    pinned: pinned,
    markColor: markColor,
  );

  @override
  PinMarkBorder scale(double t) => PinMarkBorder(
    side: side.scale(t),
    borderRadius: borderRadius * t,
    pinned: pinned,
    markColor: markColor,
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    final base = super.lerpFrom(a, t);
    return base is RoundedRectangleBorder ? _marked(base) : base;
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    final base = super.lerpTo(b, t);
    return base is RoundedRectangleBorder ? _marked(base) : base;
  }

  PinMarkBorder _marked(RoundedRectangleBorder base) => PinMarkBorder(
    side: base.side,
    borderRadius: base.borderRadius,
    pinned: pinned,
    markColor: markColor,
  );

  @override
  bool operator ==(Object other) =>
      other is PinMarkBorder &&
      other.side == side &&
      other.borderRadius == borderRadius &&
      other.pinned == pinned &&
      other.markColor == markColor;

  @override
  int get hashCode => Object.hash(side, borderRadius, pinned, markColor);
}

/// Draws the pinned mark over a hand-painted pill, such as Weather's.
class PinMarkPainter extends CustomPainter {
  const PinMarkPainter({required this.color, required this.textDirection});

  final Color color;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) =>
      paintPinMark(canvas, Offset.zero & size, color, textDirection);

  @override
  bool shouldRepaint(PinMarkPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.textDirection != textDirection;
}

/// The pinned mark's glyph size, and its inset from the pill's top and end.
const double pinMarkSize = 12;
const double pinMarkTop = 2;
const double pinMarkEnd = 3;

/// Paints the pinned mark inside [rect]'s top end corner: a [pinMarkSize]
/// filled pin in [color], leaning in toward the pill.
void paintPinMark(
  Canvas canvas,
  Rect rect,
  Color color,
  TextDirection? textDirection,
) {
  const icon = AppIcons.pinned;
  final painter = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        fontSize: pinMarkSize,
        height: 1,
        color: color,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final rtl = textDirection == TextDirection.rtl;
  final centre = Offset(
    rtl
        ? rect.left + pinMarkEnd + pinMarkSize / 2
        : rect.right - pinMarkEnd - pinMarkSize / 2,
    rect.top + pinMarkTop + pinMarkSize / 2,
  );
  canvas
    ..save()
    ..translate(centre.dx, centre.dy)
    ..rotate((rtl ? -1 : 1) * math.pi / 4);
  painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
  canvas.restore();
  painter.dispose();
}
