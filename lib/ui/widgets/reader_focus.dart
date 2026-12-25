import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A request to move a screen reader's focus to the [ReaderFocusTarget] with
/// [id] ([ReaderFocus.request]).
class ReaderFocusRequest {
  ReaderFocusRequest._(this.id, {required this.reveal});

  final Object id;

  /// Scroll the target into view too.
  final bool reveal;

  int _framesLeft = ReaderFocus.frames;

  /// Sent (or found with no screen reader to send it to).
  bool _done = false;

  /// Not yet sent, and not lapsed.
  bool get open => !_done && _framesLeft > 0;
}

/// Moves a screen reader's focus to a row once it is built. After a Move a
/// reorderable list rebuilds the moved row, as it keys each item by its
/// index too, and the screen reader's focus on it is dropped: TalkBack's
/// falls back to the top of the screen or to the row that took its place.
/// A request lapses after [frames] frames counted from it, not after a
/// time, so a slow machine's late frames still answer it, and a row built
/// long after doesn't take the focus then.
class ReaderFocus extends ValueNotifier<ReaderFocusRequest?> {
  ReaderFocus() : super(null);

  /// How many frames a request stays open: a Move's rebuild and the frame
  /// after it, with room to spare.
  static const frames = 10;

  /// Asks the target with [id] for the focus, in the frame after this or
  /// after the target is built. With [reveal] the target is also scrolled
  /// into view. [ifUnbuilt] is called once, two frames on, when no target has
  /// answered yet: to bring a row moved past what a lazy list has built into
  /// view.
  void request(Object id, {bool reveal = false, VoidCallback? ifUnbuilt}) {
    final request = ReaderFocusRequest._(id, reveal: reveal);
    value = request;
    void tick(Duration _) {
      if (!request.open || !identical(value, request)) return;
      request._framesLeft--;
      if (request._framesLeft == ReaderFocus.frames - 2) ifUnbuilt?.call();
      if (!request.open) return;
      SchedulerBinding.instance
        ..addPostFrameCallback(tick)
        ..ensureVisualUpdate();
    }

    SchedulerBinding.instance
      ..addPostFrameCallback(tick)
      ..ensureVisualUpdate();
  }
}

/// Sends a screen reader's focus to the node around [child] when [focus]
/// asks for [id], in the frame after the request, or after it is built. It
/// has no semantics node of its own, so the focus goes to the nearest one
/// around it: in a reorderable list the row's Move node.
class ReaderFocusTarget extends SingleChildRenderObjectWidget {
  const ReaderFocusTarget({
    super.key,
    required this.id,
    required this.focus,
    required super.child,
  });

  final Object id;
  final ValueListenable<ReaderFocusRequest?> focus;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReaderFocusTarget(id, focus);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderReaderFocusTarget)
      ..id = id
      ..focus = focus;
  }
}

class _RenderReaderFocusTarget extends RenderProxyBox {
  _RenderReaderFocusTarget(this.id, this._focus);

  Object id;

  ValueListenable<ReaderFocusRequest?> _focus;
  set focus(ValueListenable<ReaderFocusRequest?> value) {
    if (identical(value, _focus)) return;
    if (attached) {
      _focus.removeListener(_check);
      value.addListener(_check);
    }
    _focus = value;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _focus.addListener(_check);
    _check();
  }

  @override
  void detach() {
    _focus.removeListener(_check);
    super.detach();
  }

  void _check() {
    final request = _focus.value;
    if (request == null || request.id != id || !request.open) return;
    // After this frame's semantics are sent, so the event names the node a
    // screen reader has.
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (!attached || !identical(request, _focus.value) || !request.open) {
          return;
        }
        request._done = true;
        if (request.reveal) showOnScreen();
        sendSemanticsEvent(const FocusSemanticEvent());
      })
      ..ensureVisualUpdate();
  }
}
