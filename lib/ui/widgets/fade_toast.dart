import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'notice_badge.dart';
import 'settings_paths.dart';
import 'top_bar.dart';

/// One fading, sliding pop-up in the app overlay, independent of the keyboard
/// and bottom navigation. The app shows one at a time: a new message, even the
/// same one again, removes the current one at once and appears afresh.
///
/// [showFadeToast] handles insertion, the fade lifecycle, auto-dismiss, and
/// manual dismiss — callers just provide the message, its level, and what a
/// tap or the one action does.
///
/// Shows one toast and completes when it closes: dismissed, replaced or acted
/// on. A toast closes when its fade-out starts, not when the fade ends, so its
/// eight seconds end on time while Buddy is hidden and draws no frames (owner,
/// 2026-11-08, REG-213). It replaces the current toast at once, whichever
/// overlay that one is in. When [removeWhen] completes first, the toast is
/// removed at once, without fading (an Undo window closed from outside).
///
/// The toast draws in [theme], the visible page's (a dark canvas in a light
/// app), or the overlay's. It says [message], or [summary] where [message]
/// would take more than two lines in it (owner, 2026-11-13: a long notice is
/// shorter in the toast, whole in the notification centre). Tapping it runs
/// [onTap] and dismisses it (a saved notice opens the notification centre);
/// without [onTap] a tap on it does nothing (a passing notice, an Undo).
/// [tapHint] is what a screen reader says a tap does, and [title] what it
/// says before the message (the notification centre's title of the notice,
/// XC-55). [action] is its one button (Undo), a rounded rectangle.
Future<ToastDismissReason> showFadeToast(
  OverlayState overlay, {
  required String message,
  String? summary,
  String? title,
  required NotificationLevel level,
  ThemeData? theme,
  double? width,
  Duration duration = const Duration(seconds: 8),
  VoidCallback? onTap,
  String? tapHint,
  ToastAction? action,
  Future<Object?>? removeWhen,
}) {
  return _FadeToastHost.show(
    overlay,
    message: message,
    summary: summary,
    title: title,
    level: level,
    theme: theme,
    width: width,
    duration: duration,
    onTap: onTap,
    tapHint: tapHint,
    action: action,
    removeWhen: removeWhen,
  );
}

void hideFadeToast() => _FadeToastHost.hide();

void repositionFadeToast() =>
    _FadeToastHost._key?.currentState?._schedulePosition();

/// The app's one toast slot: two toasts are never on screen together, even
/// from different overlays (owner, 2026-11-06, REG-195).
abstract final class _FadeToastHost {
  static OverlayEntry? _entry;
  static GlobalKey<_FadeToastState>? _key;
  static Completer<ToastDismissReason>? _completion;

  static void hide() {
    if (_key?.currentState case final state?) {
      state._dismiss();
      return;
    }
    // A hide can arrive between insertion and the first overlay frame.
    _close(ToastDismissReason.dismissed);
  }

  /// Removes the current toast at once, without fading it out.
  static void _close(ToastDismissReason reason) {
    if (_completion case final completion? when !completion.isCompleted) {
      completion.complete(reason);
    }
    _completion = null;
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
    _key = null;
  }

  static Future<ToastDismissReason> show(
    OverlayState overlay, {
    required String message,
    required String? summary,
    required String? title,
    required NotificationLevel level,
    required ThemeData? theme,
    required double? width,
    required Duration duration,
    VoidCallback? onTap,
    String? tapHint,
    ToastAction? action,
    Future<Object?>? removeWhen,
  }) {
    _close(ToastDismissReason.replaced);
    final completion = _completion = Completer<ToastDismissReason>();
    final key = _key = GlobalKey<_FadeToastState>();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _FadeToast(
        key: key,
        message: message,
        summary: summary,
        title: title,
        level: level,
        theme: theme,
        width: width,
        duration: duration,
        onTap: onTap,
        tapHint: tapHint,
        action: action == null
            ? null
            : ToastAction(
                label: action.label,
                onPressed: () {
                  // Record Undo before its async work can replace this toast on error.
                  if (!completion.isCompleted) {
                    completion.complete(ToastDismissReason.action);
                  }
                  action.onPressed();
                },
              ),
        // Closed as the fade-out starts; the entry leaves when it ends.
        onClosing: (reason) {
          if (!completion.isCompleted) completion.complete(reason);
        },
        onRemoved: (reason) {
          if (_entry == entry) _close(reason);
        },
        // Its overlay went away (an app restart): the slot must not keep it.
        onDisposed: () {
          if (_entry == entry) _close(ToastDismissReason.replaced);
        },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    unawaited(
      removeWhen?.then((_) {
        if (_entry == entry && !completion.isCompleted) {
          _close(ToastDismissReason.dismissed);
        }
      }),
    );
    return completion.future;
  }
}

class _FadeToast extends StatefulWidget {
  const _FadeToast({
    super.key,
    required this.message,
    required this.summary,
    required this.title,
    required this.level,
    required this.theme,
    required this.width,
    required this.duration,
    required this.onClosing,
    required this.onRemoved,
    required this.onDisposed,
    this.onTap,
    this.tapHint,
    this.action,
  });

  final String message;
  final String? summary;

  /// Said before the message by a screen reader.
  final String? title;
  final NotificationLevel level;
  final ThemeData? theme;
  final double? width;
  final Duration duration;
  final ValueChanged<ToastDismissReason> onClosing;
  final ValueChanged<ToastDismissReason> onRemoved;
  final VoidCallback onDisposed;
  final VoidCallback? onTap;
  final String? tapHint;
  final ToastAction? action;

  @override
  State<_FadeToast> createState() => _FadeToastState();
}

class _FadeToastState extends State<_FadeToast> with TickerProviderStateMixin {
  static const _maxWidth = 520.0;
  static const _padStart = AppSpacing.md;
  static const _padEnd = AppSpacing.sm;
  static const _badgeGap = 12.0;

  /// The most lines a toast's message takes before its short text shows.
  static const _maxLines = 2;
  static const _gap = AppSpacing.xs;

  /// Undo and Dismiss on the bottom row: its gap under the message and the
  /// card's foot under it.
  static const _wrappedGap = 6.0;
  static const _wrappedFoot = 10.0;
  static const _pillPadding = 12.0;
  static const _pillHeight = 32.0;

  /// A swipe up this far, or this fast in pixels a second, dismisses the
  /// toast; short of both it glides back from where the finger left it over
  /// [_glide], fast at first, fading back in as it goes, and a finger coming
  /// down again catches it there (owner, 2026-11-14, REG-254.3). It fades as
  /// it rises.
  static const _swipeDistance = 24.0;
  static const _swipeVelocity = 200.0;
  static const _swipeFade = 96.0;
  static const _glide = Duration(milliseconds: 180);

  /// The slide and fade in and out.
  static const _fade = Duration(milliseconds: 240);

  /// Whether the system asks for less motion: iOS's Reduce Motion or
  /// Android's Remove animations. Then the toast appears whole, leaves and
  /// glides back at once (owner, 2026-11-14, XC-55.4); a swipe still follows
  /// the finger and fades as it rises, since that is the finger's motion.
  static bool get _lessMotion =>
      SemanticsBinding.instance.disableAnimations ||
      SemanticsBinding
          .instance
          .platformDispatcher
          .accessibilityFeatures
          .reduceMotion;

  /// [duration], or none where the system asks for less motion.
  static Duration _motion(Duration duration) =>
      _lessMotion ? Duration.zero : duration;

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: _fade,
  );

  /// Carries a short swipe's [_drag] back from [_backFrom] to 0; made by the
  /// first short swipe.
  AnimationController? _back;
  double _backFrom = 0;
  Timer? _hold;
  bool _dismissing = false;
  double? _top;

  /// How far the visible page sits in from the window's sides: beside the
  /// side rail the toast is centred on the page, clear of the rail (APP-20).
  ({double left, double right})? _page;
  bool _positionScheduled = false;
  final _message = ScrollController();

  /// How far a swipe has carried the toast up (negative), or 0.
  final _drag = ValueNotifier<double>(0);

  /// The least height of the toast in its roomy layout (Dismiss beside its
  /// message, or under it with Undo): the room that layout needs.
  double? _least;

  void _leastLaidOut(double least) {
    if (least == _least) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && least != _least) setState(() => _least = least);
    });
  }

  void _schedulePosition() {
    if (_positionScheduled) return;
    _positionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _positionScheduled = false;
      if (!mounted) return;
      final top = visibleTopBarBottom(context) + AppSpacing.sm;
      final page = visibleTopBarPageInsets(context);
      if (_top != top || _page != page) {
        setState(() {
          _top = top;
          _page = page;
        });
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _schedulePosition();
  }

  late final _appear = CurvedAnimation(
    parent: _c,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeIn,
  );

  @override
  void initState() {
    super.initState();
    _c
      ..duration = _motion(_fade)
      ..forward(); // fade in
    _hold = Timer(widget.duration, () => _dismiss());
  }

  void _dismiss([ToastDismissReason reason = ToastDismissReason.dismissed]) {
    if (_dismissing || !mounted) return;
    _dismissing = true;
    _hold?.cancel();
    // Closed now: the fade-out needs frames, which a hidden Buddy doesn't draw.
    widget.onClosing(reason);
    _c
      ..duration = _motion(_fade)
      ..reverse().then((_) {
        if (mounted) widget.onRemoved(reason);
      });
  }

  void _tapped() {
    if (_dismissing) return;
    widget.onTap!();
    _dismiss();
  }

  void _dragged(DragUpdateDetails details) {
    if (_dismissing) return;
    _drag.value = math.min(0.0, _drag.value + details.delta.dy);
  }

  void _released(DragEndDetails details) {
    if (_dismissing) return;
    if (_drag.value <= -_swipeDistance ||
        (details.primaryVelocity ?? 0) < -_swipeVelocity) {
      _dismiss();
    } else {
      _glideBack();
    }
  }

  void _glideBack() {
    _backFrom = _drag.value;
    if (_backFrom == 0) return;
    final back = _back ??= AnimationController(vsync: this)
      ..addListener(_glided);
    back
      ..duration = _motion(_glide)
      ..forward(from: 0);
  }

  void _glided() => _drag.value =
      _backFrom * (1 - Curves.easeOutCubic.transform(_back!.value));

  @override
  void dispose() {
    widget.onDisposed();
    _hold?.cancel();
    _appear.dispose();
    _c.dispose();
    _message.dispose();
    _back?.dispose();
    _drag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final theme = widget.theme ?? Theme.of(context);
    final scheme = theme.colorScheme;
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final style = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface);
    final line = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: direction,
      textScaler: media.textScaler,
    )..layout();
    final lineHeight = line.height;
    line.dispose();
    // The room: under the status bar, above the keyboard or the gesture bar,
    // and across the visible page (right of the side rail), clear of a cutout
    // at the side.
    final room = EdgeInsets.fromLTRB(
      math.max(media.viewPadding.left, _page?.left ?? 0),
      media.viewPadding.top + AppSpacing.sm,
      math.max(media.viewPadding.right, _page?.right ?? 0),
      math.max(media.viewInsets.bottom, media.viewPadding.bottom) +
          AppSpacing.sm,
    );
    // A room shorter than the toast with one line of its message (a phone on
    // its side with the keyboard up at large text) puts Dismiss on a row of
    // its own, with Undo; the message keeps its one line, so the toast rises
    // over the bar as far as the room allows (APP-21.3), and scrolls in that.
    final tight = (_least ?? 0) > media.size.height - room.vertical;
    final dismiss = _ToastIconButton(
      icon: AppIcons.close,
      tooltip: AppLocalizations.of(context).actionDismiss,
      color: scheme.onSurfaceVariant,
      onPressed: () => _dismiss(),
    );
    final action = widget.action;
    Widget? pill;
    var pillWidth = 0.0;
    if (action != null) {
      final label = TextPainter(
        text: TextSpan(text: action.label, style: theme.textTheme.labelLarge),
        textDirection: direction,
        textScaler: media.textScaler,
        locale: locale,
        maxLines: 1,
      )..layout();
      pillWidth = math.max(
        kMinInteractiveDimension,
        (label.width + 2 * _pillPadding).ceilToDouble(),
      );
      label.dispose();
      pill = SizedBox(
        width: pillWidth,
        child: FilledButton.tonal(
          style: FilledButton.styleFrom(
            backgroundColor: scheme.primary.withValues(alpha: 0.14),
            foregroundColor: AppColors.accentText(theme.brightness),
            minimumSize: const Size(kMinInteractiveDimension, _pillHeight),
            padding: const EdgeInsets.symmetric(horizontal: _pillPadding),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            tapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
          ),
          onPressed: _dismissing
              ? null
              : () {
                  if (_dismissing) return;
                  try {
                    action.onPressed();
                  } finally {
                    _dismiss(ToastDismissReason.action);
                  }
                },
          child: Text(action.label, maxLines: 1),
        ),
      );
    }
    // The message's width beside the badge, Undo and Dismiss on one line.
    final card = math.min(
      widget.width ?? _maxWidth,
      math.max(0.0, media.size.width - room.horizontal - 2 * AppSpacing.md),
    );
    final beside = math.max(
      0.0,
      card -
          _padStart -
          _padEnd -
          NoticeBadge.size -
          _badgeGap -
          (pill == null ? 0 : _gap + pillWidth) -
          _gap -
          kMinInteractiveDimension,
    );

    /// [text] as drawn [width] wide: its Settings paths kept whole where
    /// they fit a line (owner, 2026-11-15, REG-263.22 B: every path, in
    /// pop-ups too).
    String drawn(String text, double width) => fitSettingsPaths(
      text,
      width: width,
      style: style ?? const TextStyle(),
      span: (text, _) => TextSpan(text: text, style: style),
      textScaler: media.textScaler,
      textDirection: direction,
      locale: locale,
    ).text;
    int lines(String text) {
      final painter = TextPainter(
        text: TextSpan(text: drawn(text, beside), style: style),
        textDirection: direction,
        textScaler: media.textScaler,
        locale: locale,
      )..layout(maxWidth: beside);
      final count = painter.computeLineMetrics().length;
      painter.dispose();
      return count;
    }

    /// Whether a Settings path in [text], drawn [width] wide, still breaks
    /// across lines: one [fitSettingsPaths] couldn't keep whole, so it is
    /// left as written (its characters unchanged in the drawn text) and
    /// breaks at its spaces.
    bool splitsPath(String text, double width) {
      final paths = settingsPathRanges(text);
      if (paths.isEmpty) return false;
      final shown = drawn(text, width);
      final painter = TextPainter(
        text: TextSpan(text: shown, style: style),
        textDirection: direction,
        textScaler: media.textScaler,
        locale: locale,
      )..layout(maxWidth: width);
      double lineOf(int offset) =>
          painter.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
      var from = 0;
      var splits = false;
      for (final path in paths) {
        final written = path.textInside(text);
        final at = shown.indexOf(written, from);
        if (at < 0) continue; // joined: on one line
        from = at + written.length;
        if (lineOf(at) != lineOf(from - 1)) {
          splits = true;
          break;
        }
      }
      painter.dispose();
      return splits;
    }

    // A long notice says its short text here, its whole one in the centre.
    final summary = widget.summary;
    final message = summary != null && lines(widget.message) > _maxLines
        ? summary
        : widget.message;
    // The message's width on the card's whole row, inside the badge, where
    // ✕ (and Undo) have a row of their own under it.
    final own = math.max(
      0.0,
      card - _padStart - _padEnd - NoticeBadge.size - _badgeGap,
    );
    // Undo and Dismiss sit on the message's line where the message fits on
    // one line beside them, and on a row of their own under it where it
    // wraps (owner, 2026-11-13). ✕ alone takes that row too where a Settings
    // path can't fit a line beside it but fits the card's whole row, so the
    // path stays whole (owner, 2026-11-16, XC-58 line 3 A).
    final wraps = pill != null && !tight && lines(message) > 1;
    final ownRow =
        tight ||
        wraps ||
        (pill == null &&
            splitsPath(message, beside) &&
            !splitsPath(message, own));
    // The message's own width: beside Undo and Dismiss, or the card's
    // inside the badge where they have a row of their own.
    final shown = drawn(
      message,
      ownRow
          ? tight
                ? math.max(
                    0.0,
                    card - 2 * AppSpacing.xs - NoticeBadge.size - _badgeGap,
                  )
                : own
          : beside,
    );
    final content = Padding(
      padding: tight
          ? const EdgeInsets.all(AppSpacing.xs)
          : EdgeInsetsDirectional.fromSTEB(
              _padStart,
              AppSpacing.sm,
              _padEnd,
              ownRow && !tight ? _wrappedFoot : AppSpacing.sm,
            ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The message scrolls in what the window leaves, so Dismiss and
          // Undo stay in view. The badge is centred on the whole message
          // (owner, 2026-11-13).
          Flexible(
            child: Row(
              children: [
                NoticeBadge(level: widget.level),
                const SizedBox(width: _badgeGap),
                Expanded(
                  child: _LeastOneLine(
                    line: lineHeight,
                    // Read once, by the live region's label.
                    child: ExcludeSemantics(
                      child: Scrollbar(
                        controller: _message,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: _message,
                          // Its plain sentence, without the joiners, is its
                          // text to finders (its live region says it too).
                          child: Text.rich(
                            TextSpan(
                              text: shown,
                              semanticsLabel: shown == message ? null : message,
                            ),
                            style: style,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (!ownRow) ...[
                  if (pill != null) ...[const SizedBox(width: _gap), pill],
                  const SizedBox(width: _gap),
                  dismiss,
                ],
              ],
            ),
          ),
          if (ownRow)
            Padding(
              padding: EdgeInsets.only(top: tight ? 0 : _wrappedGap),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (pill != null) ...[pill, const SizedBox(width: _gap)],
                  dismiss,
                ],
              ),
            ),
        ],
      ),
    );
    final surface = Theme(
      data: theme,
      child: Material(
        color: theme.brightness == Brightness.light
            ? scheme.surfaceContainerLow
            : scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        // A saved notice's whole card is one tap: no text to select, on a
        // computer either; the centre keeps the text to copy.
        child: InkWell(
          onTap: widget.onTap == null ? null : _tapped,
          // The hand over a toast that opens the centre, on a computer.
          mouseCursor: widget.onTap == null
              ? MouseCursor.defer
              : SystemMouseCursors.click,
          child: SizedBox(width: widget.width ?? _maxWidth, child: content),
        ),
      ),
    );
    return Positioned.fill(
      child: _ToastPlacement(
        // Clear the whole bar, including model lines, tabs and workshop headers.
        top: _top ?? media.viewPadding.top,
        room: room,
        onLeast: tight ? null : _leastLaidOut,
        // Screen readers speak a live region from its own label (Android
        // sends the change only when that label changes; iOS announces it),
        // so the message is the live region's label, not a node under the
        // scroll view's boundary (REG-241). A notice's title comes first,
        // as the notification centre's row reads it first; the badge's icon
        // says nothing (XC-55). Dismiss and Undo stay stops of their own; a
        // saved notice's tap is the live region's own action.
        child: Semantics(
          container: true,
          liveRegion: true,
          label: [?widget.title, message].join('\n'),
          // "Double tap to open notifications": the tap's hint, where a
          // tap opens the centre (the old View button said so).
          onTapHint: widget.onTap == null ? null : widget.tapHint,
          child: FadeTransition(
            // Unseen until it is placed below the bar: appearing whole at
            // once, its first frame would show it over the bar.
            opacity: _top == null ? kAlwaysDismissedAnimation : _appear,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0, -0.25),
                end: Offset.zero,
              ).animate(_appear),
              child: ValueListenableBuilder<double>(
                valueListenable: _drag,
                builder: (context, dy, child) => Transform.translate(
                  offset: Offset(0, dy),
                  child: Opacity(
                    opacity: (1 + dy / _swipeFade).clamp(0.35, 1.0),
                    child: child,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  // A finger or a pen swipes the toast up and away, on a
                  // phone or a tablet (owner, 2026-11-13); a mouse drags
                  // nothing. Dismiss is the screen reader's way.
                  child: GestureDetector(
                    supportedDevices: const {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                    },
                    excludeFromSemantics: true,
                    // The swipe counts from where the finger came down.
                    dragStartBehavior: DragStartBehavior.down,
                    // A finger coming down again catches a gliding toast.
                    onVerticalDragDown: (_) => _back?.stop(),
                    onVerticalDragUpdate: _dragged,
                    onVerticalDragEnd: _released,
                    onVerticalDragCancel: _glideBack,
                    child: surface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Places the toast at [top], centred across [room], the window's safe area
/// across the visible page, as tall as its message needs within it: a message
/// too long for the room below [top] scrolls there, and where that room can't
/// hold the toast with one line of its message (a phone on its side with the
/// keyboard up) the toast rises over the bar as far as it must. Tells
/// [onLeast] the toast's least height. Taps outside the toast reach the app.
class _ToastPlacement extends SingleChildRenderObjectWidget {
  const _ToastPlacement({
    required this.top,
    required this.room,
    required this.onLeast,
    required super.child,
  });

  final double top;
  final EdgeInsets room;
  final ValueChanged<double>? onLeast;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderToastPlacement(top, room, onLeast);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderToastPlacement renderObject,
  ) {
    renderObject
      ..top = top
      ..room = room
      ..onLeast = onLeast;
  }
}

class _RenderToastPlacement extends RenderShiftedBox {
  _RenderToastPlacement(this._top, this._room, this.onLeast) : super(null);

  double _top;
  set top(double value) {
    if (value == _top) return;
    _top = value;
    markNeedsLayout();
  }

  EdgeInsets _room;
  set room(EdgeInsets value) {
    if (value == _room) return;
    _room = value;
    markNeedsLayout();
  }

  ValueChanged<double>? onLeast;

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    final width = math.max(0.0, size.width - _room.horizontal);
    final floor = math.max(0.0, size.height - _room.bottom);
    final ceiling = math.min(_room.top, floor);
    final top = _top.clamp(ceiling, floor);
    final needed = child.getMinIntrinsicHeight(width);
    onLeast?.call(needed);
    final least = math.min(needed, floor - ceiling);
    final placed = math.min(top, floor - least);
    // Too tall for the room with Dismiss beside the message: its one frame,
    // still faded out, before the toast takes its tight layout, is laid out
    // whole, past the room's foot.
    final tooTall = onLeast != null && needed > floor - ceiling;
    child.layout(
      BoxConstraints(
        maxWidth: width,
        maxHeight: tooTall ? needed : floor - placed,
      ),
      parentUsesSize: true,
    );
    (child.parentData! as BoxParentData).offset = Offset(
      _room.left + (width - child.size.width) / 2,
      placed,
    );
  }
}

/// The toast's message, which scrolls: at least one [line] of it is what the
/// toast needs to show (its least height), however long it is.
class _LeastOneLine extends SingleChildRenderObjectWidget {
  const _LeastOneLine({required this.line, required super.child});

  final double line;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLeastOneLine(line);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLeastOneLine renderObject,
  ) {
    renderObject.line = line;
  }
}

class _RenderLeastOneLine extends RenderProxyBox {
  _RenderLeastOneLine(this._line);

  double _line;
  set line(double value) {
    if (value == _line) return;
    _line = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.min(super.computeMinIntrinsicHeight(width), _line);
}

/// Dismiss: an icon button's compact highlight in its 48 px touch target.
class _ToastIconButton extends StatelessWidget {
  const _ToastIconButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onPressed,
  });
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon),
      color: color,
      iconSize: 18,
      tooltip: tooltip,
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        minimumSize: const Size(kIconButtonHighlight, kIconButtonHighlight),
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
      ),
      onPressed: onPressed,
    );
  }
}
