import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reorderable_grid/reorderable_grid.dart';

/// Items for the reorderable_grid package's [ReorderableGrid], which, unlike
/// its `ReorderableGridView`, does not merge each item into one semantics
/// node: that merge left an item's own buttons a single screen-reader stop
/// with one action, and its move actions passed indexes past the end to an
/// `onReorder` that takes the index the item ends up at.

/// The drag start the view gave each item: a long press anywhere on it on a
/// touch screen, a drag at once with a mouse. [key] is the item's key.
Widget reorderableGridItem(
  BuildContext context, {
  required Key key,
  required int index,
  required Widget child,
}) => switch (Theme.of(context).platform) {
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.fuchsia => ReorderableGridDelayedDragStartListener(
    key: key,
    index: index,
    child: child,
  ),
  TargetPlatform.linux || TargetPlatform.macOS || TargetPlatform.windows =>
    ReorderableGridDragStartListener(key: key, index: index, child: child),
};

/// A screen reader's way to move item [index] of [count] without a drag, with
/// Flutter's own action names; [horizontal] names the moves left and right.
/// [onReorder] takes the index the item ends up at, as the grid's drag does.
Map<CustomSemanticsAction, VoidCallback> reorderableGridMoveActions(
  BuildContext context, {
  required int index,
  required int count,
  required ReorderCallback onReorder,
  bool horizontal = false,
}) {
  final l10n = WidgetsLocalizations.of(context);
  final ltr = Directionality.of(context) == TextDirection.ltr;
  final before = !horizontal
      ? l10n.reorderItemUp
      : (ltr ? l10n.reorderItemLeft : l10n.reorderItemRight);
  final after = !horizontal
      ? l10n.reorderItemDown
      : (ltr ? l10n.reorderItemRight : l10n.reorderItemLeft);
  return {
    if (index > 0) ...{
      CustomSemanticsAction(label: l10n.reorderItemToStart): () =>
          onReorder(index, 0),
      CustomSemanticsAction(label: before): () => onReorder(index, index - 1),
    },
    if (index < count - 1) ...{
      CustomSemanticsAction(label: after): () => onReorder(index, index + 1),
      CustomSemanticsAction(label: l10n.reorderItemToEnd): () =>
          onReorder(index, count - 1),
    },
  };
}
