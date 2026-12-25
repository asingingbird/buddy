import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Keeps the card being worked on in view (owner, 2026-11-24): a picture
/// added to Translate or to OCR scrolls its list to the picture's card, and
/// the list stays on it while it is translated or read, its height changing
/// as results arrive, until the user scrolls the list themselves. The next
/// picture added follows again.
///
/// A card that fits stays whole in view, as near the list's bottom (where
/// new cards come in) as that allows; a card taller than the list shows
/// from its top, its picture, scan and Stop. Several pictures added at once
/// are followed in turn: the first still being worked on.
///
/// The list tells it of every scroll ([scrolled]), and of anything that may
/// have moved a card ([update]): a change to the cards, and a
/// `ScrollMetricsNotification`. Each card followed is wrapped in [target].
class WorkingCardFollow {
  WorkingCardFollow({
    required this.controller,
    required this.isWorking,
    this.isWaiting,
  });

  final ScrollController controller;

  /// Whether card [id] is being worked on.
  final bool Function(String id) isWorking;

  /// Whether card [id] waits for its work to start. A card seen working
  /// that waits again was stopped: it is done with, and the follow goes on
  /// to the next (TR-41).
  final bool Function(String id)? isWaiting;

  /// The cards followed that were seen working.
  final _started = <String>{};

  final _cards = <String, BuildContext>{};
  final _ids = <String>[];

  /// The card last kept in view.
  String? _shown;

  /// Whether the card followed is held in view ([hold]) rather than
  /// followed while it is worked on.
  bool _held = false;
  bool _animate = false;
  bool _animating = false;
  bool _scheduled = false;
  bool _disposed = false;

  /// This follow's own scrolls under way, told apart from the user's.
  int _own = 0;

  /// Frames left to look for a card not built yet, after the list was taken
  /// to its bottom, where new cards come in.
  int _looks = 0;
  static const _maxLooks = 4;

  /// Whether a card is being followed.
  bool get following => _ids.isNotEmpty;

  /// Follows card [id], a picture just added, in place of any before.
  void start(String id) {
    _ids
      ..clear()
      ..add(id);
    _started.clear();
    _shown = null;
    _held = false;
    _animate = true;
    _looks = _maxLooks;
    update();
  }

  /// Keeps card [id] in view as [start] does, at once rather than animated,
  /// whether or not it is worked on, as its size settles (its picture's
  /// shape read late), until a scroll this follow did not make or [start]:
  /// a list opened on its newest card shows a card taller than the list
  /// from its top, as it shows a card just added (TR-41 line 6 C).
  void hold(String id) {
    _ids
      ..clear()
      ..add(id);
    _started.clear();
    _shown = null;
    _held = true;
    _animate = false;
    _looks = _maxLooks;
    update();
  }

  /// The card [hold] keeps in view, if any.
  String? get holding => _held ? _ids.firstOrNull : null;

  /// Follows card [id] after the others, while the follow lasts: the next
  /// picture of the same pick or drop.
  void add(String id) {
    if (_ids.isEmpty || _ids.contains(id)) return;
    _ids.add(id);
    update();
  }

  void stop() {
    _ids.clear();
    _started.clear();
    _shown = null;
    _held = false;
  }

  void dispose() {
    _disposed = true;
    stop();
  }

  /// [child], the card [id], found by this follow while it is built.
  Widget target(String id, Widget child) =>
      _FollowTarget(id: id, cards: _cards, child: child);

  /// The list scrolled: a scroll this follow did not make (a drag, the
  /// wheel, the keyboard, the scrollbar, the list's own Scroll to bottom)
  /// ends it, and so does the user's scroll during one of its own.
  void scrolled() {
    if (_ids.isEmpty || !controller.hasClients) return;
    if (_own == 0 ||
        controller.position.userScrollDirection != ScrollDirection.idle) {
      stop();
    }
  }

  /// Something may have moved: the cards changed, or the list's size.
  void update() {
    if (_disposed || _ids.isEmpty || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        _step();
      })
      ..ensureVisualUpdate();
  }

  void _step() {
    if (_disposed || _ids.isEmpty || _animating || !controller.hasClients) {
      return;
    }
    for (final id in _ids) {
      if (isWorking(id)) _started.add(id);
    }
    final working = _held
        ? _ids.first
        : _ids
              .where(
                (id) =>
                    isWorking(id) ||
                    !_started.contains(id) && (isWaiting?.call(id) ?? false),
              )
              .firstOrNull;
    // A card done before it could be shown (a picture read at once) is
    // still brought into view, once, at once.
    final target = working ?? (_shown == null ? _ids.lastOrNull : null);
    if (target == null) {
      // All done: the last card shown, kept in view once more at its
      // final size, and the follow ends.
      final last = _shown;
      stop();
      if (last != null) _reveal(last, animate: false);
      return;
    }
    if (_reveal(target, animate: working != null && _animate)) return;
    // Not built: the list's bottom, where new cards come in, builds it.
    if (_looks <= 0) return;
    _looks--;
    final position = controller.position;
    final bottom = axisDirectionIsReversed(position.axisDirection)
        ? position.minScrollExtent
        : position.maxScrollExtent;
    if ((position.pixels - bottom).abs() >= 0.5) {
      _own++;
      try {
        controller.jumpTo(bottom);
      } finally {
        _own--;
      }
    }
    update();
  }

  /// Scrolls card [id] into view, if it is built: whole and as near the
  /// list's bottom as that allows, or from its top when taller than the
  /// list.
  bool _reveal(String id, {required bool animate}) {
    final box = _cards[id]?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null || !controller.hasClients) return false;
    final position = controller.position;
    final reversed = axisDirectionIsReversed(position.axisDirection);
    // Alignment 0 puts the card's leading edge at the list's: its top in a
    // list read down, its bottom in one built up from the bottom.
    final leading = viewport.getOffsetToReveal(box, 0).offset;
    final trailing = viewport.getOffsetToReveal(box, 1).offset;
    final top = reversed ? trailing : leading;
    final double to;
    if (box.size.height > position.viewportDimension) {
      to = top;
    } else {
      final bottom = reversed
          ? position.minScrollExtent
          : position.maxScrollExtent;
      to = bottom.clamp(
        math.min(leading, trailing),
        math.max(leading, trailing),
      );
    }
    final target = to.clamp(position.minScrollExtent, position.maxScrollExtent);
    _shown = id;
    _looks = _maxLooks;
    if ((target - position.pixels).abs() < 0.5) {
      _animate = false;
      return true;
    }
    _own++;
    if (animate) {
      _animate = false;
      _animating = true;
      unawaited(
        controller
            .animateTo(
              target,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              _own--;
              _animating = false;
              update();
            }),
      );
    } else {
      try {
        controller.jumpTo(target);
      } finally {
        _own--;
      }
    }
    return true;
  }
}

/// Lets a [WorkingCardFollow] find card [id] while it is built.
class _FollowTarget extends StatefulWidget {
  const _FollowTarget({
    required this.id,
    required this.cards,
    required this.child,
  });

  final String id;
  final Map<String, BuildContext> cards;
  final Widget child;

  @override
  State<_FollowTarget> createState() => _FollowTargetState();
}

class _FollowTargetState extends State<_FollowTarget> {
  @override
  void initState() {
    super.initState();
    widget.cards[widget.id] = context;
  }

  @override
  void didUpdateWidget(_FollowTarget old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id || !identical(old.cards, widget.cards)) {
      if (identical(old.cards[old.id], context)) old.cards.remove(old.id);
    }
    widget.cards[widget.id] = context;
  }

  @override
  void dispose() {
    if (identical(widget.cards[widget.id], context)) {
      widget.cards.remove(widget.id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
