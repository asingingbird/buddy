import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';

/// The height of a Translate card's top and bottom bars: one row of 48 px
/// targets, their buttons centred in it. The two bars are the same size.
const double kTranslateCardBarHeight = 48;

/// The small gap between a Translate card's edge and its top or bottom bar,
/// the same at both ends, so the bars mirror each other.
const double kTranslateCardBarInset = AppSpacing.sm;

/// The gap between a bar and the panes, the same under the top bar and above
/// the bottom bar.
const double kTranslateCardBarGap = AppSpacing.sm;

/// The round + under Translate's and Scribe's cards: its glyph's size.
const double kCardListAddIconSize = 32;

/// How far the round +'s 48 px target reaches past its drawn disc (the
/// glyph in the theme's icon-button padding, 40 px) on each side. The lists
/// place the + by its disc, 16 px under the last card and 16 px over the
/// list's end, so they give the target this much of those gaps, as a chip's
/// target takes from the gaps around it; a greyed +, drawn as its ring
/// alone, keeps the same place (owner, 2026-11-28, XC-72.2 A).
const double kCardListAddTargetInset =
    (kMinInteractiveDimension -
        (kCardListAddIconSize + kIconButtonHighlight - 24)) /
    2;

/// A Translate card's bottom bar: the delete, centred under the panes, on
/// side-by-side text cards and image cards. The bar draws no line, but its
/// space is the card's own: the panes and the centre divider end above it.
class TranslateCardBottomBar extends StatelessWidget {
  const TranslateCardBottomBar({super.key, required this.onDelete});

  /// Null greys the delete out (an empty text card).
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: kTranslateCardBarHeight,
    child: Center(child: TranslateDeleteButton(onPressed: onDelete)),
  );
}

/// Marks [child] as one of a card's controls, listed in the
/// [TranslateCardControls] of the [TranslateCardControlScope] above it while
/// it is in the render tree: the delete, the translate arrow, the reorder
/// handle and each action of a card's bars. While the list has scrolled it
/// mostly out of view (less than half of it shows), a screen reader doesn't
/// see it: its focus can't land on a control the user can hardly see, such
/// as the red Delete cut off at the top after Scroll to bottom or a fling
/// (TR-28 line 4). A screen reader's swipe past the shown controls then
/// scrolls the list, and the control shows.
class TranslateCardControl extends StatelessWidget {
  const TranslateCardControl({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _ListedControl(
    controls: context
        .dependOnInheritedWidgetOfExactType<TranslateCardControlScope>()
        ?.controls,
    scrollable: Scrollable.maybeOf(context),
    child: child,
  );
}

/// The controls on a Translate list's cards, so its floating Scroll to bottom
/// can keep clear of them (TR-28).
class TranslateCardControls {
  final _boxes = <RenderBox>{};

  /// The shown controls' rects, in [box]'s coordinates.
  Iterable<Rect> rectsIn(RenderBox box) sync* {
    for (final control in _boxes) {
      if (!control.hasSize) continue;
      final transform = control.getTransformTo(box);
      // A card kept alive out of view has a zero transform: it isn't shown.
      if (transform.determinant() == 0) continue;
      yield MatrixUtils.transformRect(transform, Offset.zero & control.size);
    }
  }
}

/// Lists the [TranslateCardControl]s below it in [controls].
class TranslateCardControlScope extends InheritedWidget {
  const TranslateCardControlScope({
    super.key,
    required this.controls,
    required super.child,
  });

  final TranslateCardControls controls;

  @override
  bool updateShouldNotify(TranslateCardControlScope oldWidget) =>
      controls != oldWidget.controls;
}

/// Keeps its control in [controls] while it is in the render tree, and out
/// of the semantics tree while [scrollable] shows less than half of it.
class _ListedControl extends SingleChildRenderObjectWidget {
  const _ListedControl({
    required this.controls,
    required this.scrollable,
    required super.child,
  });

  final TranslateCardControls? controls;
  final ScrollableState? scrollable;

  @override
  _RenderListedControl createRenderObject(BuildContext context) =>
      _RenderListedControl(controls, scrollable);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderListedControl renderObject,
  ) {
    renderObject
      ..controls = controls
      ..scrollable = scrollable;
  }
}

class _RenderListedControl extends RenderProxyBox {
  _RenderListedControl(this._controls, this._scrollable);

  TranslateCardControls? _controls;
  set controls(TranslateCardControls? value) {
    if (identical(value, _controls)) return;
    if (attached) {
      _controls?._boxes.remove(this);
      value?._boxes.add(this);
    }
    _controls = value;
  }

  ScrollableState? _scrollable;
  ScrollPosition? _position;
  set scrollable(ScrollableState? value) {
    // The same list may have a new position.
    if (attached) _listen(value?.position);
    if (identical(value, _scrollable)) return;
    _scrollable = value;
    _scheduleCheck();
  }

  /// Each scroll moves the control, which may hide or show it.
  void _listen(ScrollPosition? position) {
    if (identical(position, _position)) return;
    _position?.removeListener(_scheduleCheck);
    position?.addListener(_scheduleCheck);
    _position = position;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controls?._boxes.add(this);
    _listen(_scrollable?.position);
    _scheduleCheck();
  }

  @override
  void detach() {
    _controls?._boxes.remove(this);
    _listen(null);
    super.detach();
  }

  /// Whether it is out of the semantics tree. The semantics tree needs it to
  /// change only with a mark, so it is set after a frame has laid the list
  /// out (one frame after a scroll), not worked out as semantics are built.
  bool _hidden = false;
  bool _checking = false;

  void _scheduleCheck() {
    if (_checking || owner?.semanticsOwner == null) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!attached) return;
      final hidden = _mostlyHidden;
      if (hidden == _hidden) return;
      _hidden = hidden;
      markNeedsSemanticsUpdate();
    });
  }

  /// Whether the list shows less than half of the control, though some.
  /// One kept alive out of view, or wholly scrolled out, is left to the
  /// framework, which hides it.
  bool get _mostlyHidden {
    final view = _scrollable?.context.findRenderObject();
    if (view is! RenderBox || !view.attached || !hasSize) return false;
    final transform = getTransformTo(view);
    if (transform.determinant() == 0) return false;
    final rect = MatrixUtils.transformRect(transform, Offset.zero & size);
    final shown = rect.intersect(Offset.zero & view.size);
    if (shown.isEmpty) return false;
    return shown.width * shown.height < rect.width * rect.height / 2;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (!_hidden) super.visitChildrenForSemantics(visitor);
  }
}

/// A Translate card's delete: a red circle in its bottom bar. Without
/// [onPressed] (an empty text card) it is greyed and disabled.
class TranslateDeleteButton extends StatelessWidget {
  const TranslateDeleteButton({super.key, required this.onPressed});

  /// The painted circle, shared with the translate arrow in the top bar.
  static const double size = 34;

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    return TranslateCardControl(
      child: IconButton(
        tooltip: AppLocalizations.of(context).actionDelete,
        icon: const Icon(AppIcons.delete),
        iconSize: 22,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: size, height: size),
        style: IconButton.styleFrom(
          shape: const CircleBorder(),
          backgroundColor: enabled ? scheme.error : Colors.transparent,
          foregroundColor: enabled ? scheme.onError : context.appHairline,
        ),
        onPressed: onPressed,
      ),
    );
  }
}

/// The line between a card's two panes, cut around the reorder handle in its
/// middle with a small gap on each side. [axis] is the line's direction:
/// vertical between side-by-side panes, horizontal between stacked ones.
class TranslateCardDivider extends StatelessWidget {
  const TranslateCardDivider({
    super.key,
    required this.axis,
    required this.handle,
  });

  /// The gap between each end of the cut line and the handle's glyph.
  static const double handleGap = AppSpacing.xs;

  final Axis axis;
  final Widget handle;

  @override
  Widget build(BuildContext context) {
    final vertical = axis == Axis.vertical;
    final line = Container(
      width: vertical ? 1 : null,
      height: vertical ? null : 1,
      color: context.appHairline,
    );
    const cut = TranslateDragHandle.glyphSize + 2 * handleGap;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Flex(
          direction: axis,
          children: [
            Expanded(child: Center(child: line)),
            const SizedBox.square(dimension: cut),
            Expanded(child: Center(child: line)),
          ],
        ),
        handle,
      ],
    );
  }
}

/// Drags a card to a new place in the Translate list. The blank card, and any
/// card emptied of text, cannot move, so its handle is greyed.
class TranslateDragHandle extends StatelessWidget {
  const TranslateDragHandle({
    super.key,
    required this.index,
    required this.enabled,
    required this.axis,
  });

  static const double glyphSize = 20;

  /// The card's index in the reorderable list.
  final int index;
  final bool enabled;

  /// The divider's direction; the grip's dots run along it.
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final glyph = Icon(
      AppIcons.dragHandle,
      size: glyphSize,
      color: enabled ? context.appSecondaryText : context.appHairline,
    );
    // The 48 px target overlaps the line's ends, which stay visible under it.
    final target = TranslateCardControl(
      child: SizedBox.square(
        dimension: kTranslateCardBarHeight,
        child: Center(
          child: axis == Axis.vertical
              ? glyph
              : RotatedBox(quarterTurns: 1, child: glyph),
        ),
      ),
    );
    if (!enabled) {
      return Semantics(
        label: l10n.translateDragToReorder,
        enabled: false,
        child: target,
      );
    }
    return Tooltip(
      message: l10n.translateDragToReorder,
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: ReorderableDragStartListener(index: index, child: target),
      ),
    );
  }
}
