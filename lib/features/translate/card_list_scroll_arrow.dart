import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/following_list_view.dart' show ScrollToBottomButton;
import 'translate_card_bars.dart';

/// The card lists' Scroll to bottom, Translate's and the OCR tool's (owner,
/// 2026-11-24, XC-69.7 A): shown by its list once the list is more than
/// 50 px from its bottom, where new cards come in. Centred [AppSpacing.md]
/// above the list's foot, except where it would cover one of a card's
/// controls (its delete, translate arrow, reorder handle or a bar's action;
/// TR-28). Then it takes
/// the free place on that row nearest the list's end side, [AppSpacing.md]
/// in: mostly the end side itself, which a bottom bar, a stacked card's
/// translation bar and the side-by-side panes leave free; on a stacked card's
/// divider, the gap between the handle and the delete. Where the row has no
/// room (a stacked card's top bar), it rises just above the controls there
/// and looks again. The controls list themselves ([TranslateCardControls])
/// rather than being hit-tested. At rest the place is checked after every
/// frame in which the list changed size or was rebuilt, and when the arrow
/// shows, and the arrow moves there in 200 ms; where its area changed size,
/// or the move would cross a control, it is drawn there at once instead
/// (TR-28.2 follow-up). While a drag, a fling or an
/// animated scroll moves the list ([moving]) it isn't drawn, tappable or read
/// by a screen reader, so it never jumps from place to place; as the list
/// stops it shows at its place at once (owner, 2026-11-11, TR-28.2). A step
/// that moves the list without that (a wheel's) has its place worked out as
/// the frame draws the arrow, after the cards have moved, and it is drawn
/// there at once: it never trails a control passing under it.
class CardListScrollToBottom extends StatefulWidget {
  const CardListScrollToBottom({
    super.key,
    required this.show,
    required this.moving,
    required this.listChanges,
    required this.offset,
    required this.controls,
    required this.onPressed,
  });

  final ValueListenable<bool> show;

  /// Whether a drag, a fling or an animated scroll is moving the list.
  final ValueListenable<bool> moving;

  /// Ticks on every scroll of the list and change of its size.
  final Listenable listChanges;

  /// The list's scroll offset now (null without a position). A wheel step
  /// moves it without the list [moving].
  final double? Function() offset;
  final TranslateCardControls controls;
  final VoidCallback onPressed;

  @override
  State<CardListScrollToBottom> createState() => _CardListScrollToBottomState();
}

class _CardListScrollToBottomState extends State<CardListScrollToBottom>
    with SingleTickerProviderStateMixin {
  final _button = GlobalKey();

  /// The move to a new place at rest.
  late final _move = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1,
  );
  late final _moved = CurvedAnimation(parent: _move, curve: Curves.easeOut);

  /// The button's top-left corner in its area: where its move starts and
  /// ends (null while it is hidden), and where it was last drawn.
  Offset? _from;
  Offset? _to;
  Offset? _drawn;

  /// The list's offset and the arrow's area when the arrow was last drawn.
  double? _drawnOffset;
  Size? _drawnArea;
  bool _checking = false;
  TextDirection _direction = TextDirection.ltr;

  @override
  void initState() {
    super.initState();
    _listen(widget);
  }

  @override
  void didUpdateWidget(CardListScrollToBottom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.show != oldWidget.show ||
        widget.moving != oldWidget.moving ||
        widget.listChanges != oldWidget.listChanges) {
      _unlisten(oldWidget);
      _listen(widget);
    }
    // The list was rebuilt: its cards may have moved without a scroll.
    _check();
  }

  @override
  void dispose() {
    _unlisten(widget);
    _moved.dispose();
    _move.dispose();
    super.dispose();
  }

  void _listen(CardListScrollToBottom arrow) {
    arrow.show.addListener(_check);
    arrow.moving.addListener(_check);
    arrow.listChanges.addListener(_check);
  }

  void _unlisten(CardListScrollToBottom arrow) {
    arrow.show.removeListener(_check);
    arrow.moving.removeListener(_check);
    arrow.listChanges.removeListener(_check);
  }

  /// Places the arrow after this frame, once the cards are laid out.
  void _check() {
    if (_checking) return;
    _checking = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _checking = false;
        if (mounted) _place();
      })
      ..ensureVisualUpdate();
  }

  /// At rest, moves the arrow to its place if that changed.
  void _place() {
    // The arrow's area: the list less its padding at the sides and foot.
    final area = context.findRenderObject();
    final button = _button.currentContext?.size;
    if (area is! RenderBox || !area.hasSize || button == null) {
      // Hidden: it is placed as it shows.
      _to = null;
      return;
    }
    final place = _placeIn(area, button);
    if (place == _to) return;
    _from = _drawn ?? place;
    _to = place;
    _move.forward(from: 0);
  }

  Offset _placeIn(RenderBox area, Size button) => _clearPlace(
    area.size,
    button,
    widget.controls.rectsIn(area).toList(),
    _direction,
  ).topLeft;

  /// Where the arrow is drawn in this frame: at its place at once as it
  /// shows, when the list has moved since it was last drawn, and when its
  /// area has changed size (a window turned, or the language bar going into
  /// or out of the list: the old place means nothing there); else on its
  /// move there, unless that spot would cover a control, when it is drawn at
  /// its place at once too, so it is never drawn over a control (owner,
  /// 2026-11-11, TR-28.2 follow-up). A new place also moves the arrow's
  /// semantics there in this frame: a repaint alone leaves a screen reader's
  /// target for it, and its focus box, where it was.
  Offset _drawnAt(Size button) {
    final area = context.findRenderObject()! as RenderBox;
    final offset = widget.offset();
    final moved = offset != _drawnOffset || area.size != _drawnArea;
    _drawnOffset = offset;
    _drawnArea = area.size;
    if (_to == null || moved) {
      final place = _placeIn(area, button);
      _from = place;
      _to = place;
    }
    var at = Offset.lerp(_from, _to, _moved.value)!;
    if (at != _to &&
        widget.controls.rectsIn(area).any((at & button).overlaps)) {
      at = _from = _to = _placeIn(area, button);
    }
    if (at != _drawn) area.markNeedsSemanticsUpdate();
    return _drawn = at;
  }

  /// Where a [button] in [area] covers none of [controls]: the first free one
  /// of its row's places (centred, at the end side, then [_gap] before each
  /// control from the end), starting at the foot and rising to [_gap] above
  /// the controls of a row with none. The centred place at the foot if no row
  /// has one.
  static Rect _clearPlace(
    Size area,
    Size button,
    List<Rect> controls,
    TextDirection direction,
  ) {
    final rtl = direction == TextDirection.rtl;
    final centred = Alignment.bottomCenter.inscribe(button, Offset.zero & area);
    var bottom = area.height;
    while (bottom - button.height >= 0) {
      final top = bottom - button.height;
      final inRow = [
        for (final control in controls)
          if (control.top < bottom && control.bottom > top) control,
      ];
      // From the end side toward the start.
      inRow.sort(
        (a, b) => rtl ? a.right.compareTo(b.right) : b.left.compareTo(a.left),
      );
      final starts = [
        centred.left,
        rtl ? 0.0 : area.width - button.width,
        for (final control in inRow)
          rtl ? control.right + _gap : control.left - _gap - button.width,
      ];
      for (final start in starts) {
        final place = Rect.fromLTWH(start, top, button.width, button.height);
        if (place.left >= 0 &&
            place.right <= area.width &&
            !inRow.any(place.overlaps)) {
          return place;
        }
      }
      if (inRow.isEmpty) break;
      bottom = inRow.map((control) => control.top).reduce(math.min) - _gap;
    }
    return centred;
  }

  /// The room the arrow leaves beside, or under, a control it moved for.
  static const _gap = AppSpacing.sm;

  @override
  Widget build(BuildContext context) {
    _direction = Directionality.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.show, widget.moving]),
      builder: (context, _) => !widget.show.value || widget.moving.value
          ? const SizedBox.shrink()
          : Flow(
              // At the foot of the list the arrow's circle ends on the
              // area's edge: clipped there, the outline and shadow of its
              // foot were cut off in a straight line (owner, 2026-11-22).
              clipBehavior: Clip.none,
              delegate: _ArrowFlow(
                _drawnAt,
                repaint: Listenable.merge([widget.listChanges, _move]),
              ),
              children: [
                ScrollToBottomButton(
                  key: _button,
                  label: AppLocalizations.of(context).translateScrollToBottom,
                  onPressed: widget.onPressed,
                ),
              ],
            ),
    );
  }
}

/// Draws Scroll to bottom where [drawnAt] says, worked out as it paints, so
/// after the frame's layout has moved the cards; it repaints on [repaint].
class _ArrowFlow extends FlowDelegate {
  const _ArrowFlow(this.drawnAt, {required super.repaint});

  final Offset Function(Size button) drawnAt;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      constraints.loosen();

  @override
  void paintChildren(FlowPaintingContext context) {
    final at = drawnAt(context.getChildSize(0)!);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(at.dx, at.dy, 0),
    );
  }

  @override
  bool shouldRepaint(_ArrowFlow oldDelegate) => true;
}

/// What a card list tells its [CardListScrollToBottom], as Translate's list
/// does: whether it is more than 50 px from its bottom ([show]), whether a
/// drag, a fling or an animated scroll moves it ([moving]), and a tick on
/// every scroll and change of its size ([changes]). The OCR tool's list
/// (XC-69.7 A) runs down as Translate's does (the layer rule, R5).
class CardListArrowFeed {
  final show = ValueNotifier<bool>(false);
  final moving = ValueNotifier<bool>(false);
  final changes = ValueNotifier<int>(0);

  /// What [moving] becomes once the frame in progress ends.
  bool? _movingAfterFrame;
  bool _disposed = false;

  /// The list's notifications, from a `NotificationListener` around it; it
  /// lets them bubble on.
  bool onNotification(Notification notification, ScrollController list) {
    if (notification
        case ScrollNotification(depth: 0) ||
            ScrollMetricsNotification(depth: 0)) {
      if (notification is ScrollStartNotification) {
        _setMoving(true);
      } else if (notification is ScrollEndNotification) {
        _setMoving(false);
      }
      changes.value++;
      // The list's size changes without a scroll too, first of all when it
      // opens: the arrow follows it as well.
      if (notification is ScrollMetricsNotification) update(list);
    }
    return false;
  }

  /// Shows the arrow while [list] is more than 50 px from its bottom, and
  /// says whether it is. A scroll listener calls it on every scroll.
  bool update(ScrollController list) {
    if (_disposed || !list.hasClients) return false;
    final position = list.position;
    final away = position.maxScrollExtent - position.pixels > 50;
    show.value = away;
    return away;
  }

  /// Sets [moving]; a scroll the list starts or ends while a frame is laid
  /// out (a jump in a layout callback) sets it after that frame, as
  /// rebuilding the arrow then is not allowed.
  void _setMoving(bool value) {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _movingAfterFrame = null;
      moving.value = value;
      return;
    }
    final scheduled = _movingAfterFrame != null;
    _movingAfterFrame = value;
    if (scheduled) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final after = _movingAfterFrame;
      _movingAfterFrame = null;
      if (!_disposed && after != null) moving.value = after;
    });
  }

  void dispose() {
    _disposed = true;
    show.dispose();
    moving.dispose();
    changes.dispose();
  }
}
