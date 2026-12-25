import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderAbstractViewport,
        RenderBoxContainerDefaultsMixin,
        RenderProxyBox,
        ScrollCacheExtent,
        ScrollDirection;
import 'package:flutter/semantics.dart' show FocusSemanticEvent;
import 'package:flutter/services.dart' show KeyUpEvent;
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import '../../core/text_cut.dart';
import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_picker_sheet.dart';
import 'reaching_target.dart';
import 'text_search.dart';
import 'top_bar.dart';

/// Shared floating affordance for returning to the end of a content list.
class ScrollToBottomButton extends StatelessWidget {
  const ScrollToBottomButton({super.key, required this.onPressed, this.label});
  final VoidCallback onPressed;

  /// Its tooltip and spoken name; by default a conversation's "Scroll to
  /// latest message".
  final String? label;

  @override
  Widget build(BuildContext context) {
    final name =
        label ?? AppLocalizations.of(context).conversationScrollToBottom;
    // The label names the button; the tooltip read too, VoiceOver would say
    // the name twice (XC-70 line 15).
    return Tooltip(
      message: name,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: name,
        child: Material(
          elevation: 1,
          shape: const CircleBorder(),
          color: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Icon(
                AppIcons.scrollToBottom,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A vertical list that auto-follows the bottom while content grows (like a
/// chat/draw transcript), offers an Outline of selected "landmark" items to
/// jump between, and a search through the items' text. Shared by Chat, Draw
/// and Call so the scroll/outline/search behavior is identical and defined
/// once.
///
/// Auto-follow behavior (the exact contract):
///  - A list first built with items already in it opens ARMED at their end.
///  - While ARMED, the view stays pinned to the bottom as the model's reply
///    streams in (the last item's bubble grows).
///  - When the user SCROLLS UP during streaming (mouse wheel, touch, trackpad,
///    or keys — any input), auto-follow DISARMS and the view stays where the
///    user put it; the stream no longer yanks it down.
///  - If the user then scrolls DOWN to the bottom while the reply is still
///    streaming (wheel, touch, keys or the scrollbar's track), auto-follow
///    RE-ARMS and resumes following subsequent tokens.
///  - A move toward the end the list didn't make while it follows (an
///    approval card bringing its buttons into view) leaves it following.
///  - Send, or Retry/Continue of the last item, re-arms auto-follow (via
///    [FollowingListController.armAutoFollow]); the scroll-to-bottom button does
///    too.
///
/// Implementation: a normal chronological [ListView]. Bottom is
/// `maxScrollExtent`; while armed we pin there after streamed content grows.
/// Once direct user input disarms following, a normal list preserves its current
/// pixel offset while the last bubble grows below it. We intentionally do NOT
/// use `reverse: true`: reversing the scroll axis also reverses desktop wheel
/// semantics, so a normal wheel-up gesture can move toward the newest content.
/// (This also replaced a ScrollablePositionedList whose center/anchor layout
/// re-pinned the growing last item regardless of any follow flag.)
///
/// A [footer] (the message box of Chat and the Workshop) sits below the list
/// while the list keeps at least [footerRoom] for the items. On a window too
/// short for that the items and the footer scroll together as one page with
/// the footer at its end, so the bottom the list follows, and returns to,
/// shows the footer; the rule OCR's result follows (owner, 2026-11-08,
/// CHAT-31.4 and TR-27.4). While a field of the footer has the focus, a
/// keyboard that opens, or the footer joining the page, shows the footer's
/// foot. So does a footer that changes height (the message box's + menu or
/// recording row, its field's lines) while the page shows its foot or
/// follows its end, or while it has the focus and is in view, and a footer
/// whose growth moves it into the page; a reader who scrolled away from it
/// stays where they are. A list not following its end shows Scroll to latest
/// message when that end moves below the window without a scroll (REG-235).
/// A [header] sits above the list and its search bar while the list keeps
/// that room with it there too, and on a window too short for that opens
/// the same page, above the items, and scrolls away with it; the search
/// bar then stays above the page (owner, 2026-11-09, AGT-31.11: the
/// Workshop's header rows and Conversation/Changes row).
/// [threeConversationLines] is that room, and [EmptyConversationPage] places
/// a conversation not started yet the same way.
/// With [latestWords] the end the list follows, and returns to, is the list's
/// end or, on a window too short for their last line and what comes after
/// it, where that line shows at the window's top (CALL-34: Call's short
/// transcript); what comes after is a scroll down, and there counts as the
/// end too.
class FollowingListView<T> extends StatefulWidget {
  const FollowingListView({
    super.key,
    required this.items,
    required this.idOf,
    required this.itemBuilder,
    required this.controller,
    this.outlineOf,
    this.searchCountOf,
    this.controlsTheme,
    this.conversationId,
    this.searchTextOf,
    this.searchSourceOf,
    this.rowVersionOf,
    this.header,
    this.headerFoot = 0,
    this.footer,
    this.footerRoom = 0,
    this.latestWords,
    this.closeInSearchBar = false,
    this.leadingMarginOf,
  });

  final List<T> items;

  /// Changing conversations closes search and re-arms following.
  final Object? conversationId;

  /// Query-independent searchable text, cached by [idOf] and [searchSourceOf].
  final SearchText Function(T item)? searchTextOf;
  final String Function(T item)? searchSourceOf;

  /// Stable id for an item (used for flash tracking + outline jumps).
  final String Function(T item) idOf;

  /// Builds a row. [flash] is true briefly after an Outline jump.
  final Widget Function(BuildContext context, T item, bool flash) itemBuilder;

  /// Inputs captured by the row builder beyond the item itself.
  final Object? Function(T item)? rowVersionOf;

  /// Controller exposing imperative hooks (outline, scroll-to-bottom, re-arm).
  final FollowingListController controller;

  /// When non-null, returns the Outline label for an item, or null to exclude
  /// it. Enables the Outline button + sheet.
  final String? Function(T item)? outlineOf;

  /// When non-null, counts the matches of a search in an item: every one its
  /// row marks under [SearchHighlight], so the count and the marks agree
  /// ([plainSearchCount] for text shown with [searchMarkedSpan],
  /// `markdownSearchCount` for an `AppMarkdown`). Enables
  /// [FollowingListController.toggleSearch] and the search bar.
  final int Function(T item, String query)? searchCountOf;

  /// Theme for the list's own controls, the search bar and Scroll to latest
  /// message, for a screen painted in a palette of its own rather than the app
  /// theme (Call).
  final ThemeData? controlsTheme;

  /// Shown after the items: below the list, or at the end of the one page
  /// the items and it make on a window too short for [footerRoom].
  final Widget? footer;

  /// Shown before the items, with a [footer]: above the list and its search
  /// bar, or at the start of the one page the items and the footer make on a
  /// window too short for [footerRoom] with it above them.
  final Widget? header;

  /// How far the [header]'s box reaches below what it shows (the room of a
  /// target under its outline, as the Workshop's tabs' 48 px target 4 px
  /// past their 40 px outline). The gaps under the header are measured from
  /// what shows, by the layer rule (DESIGN.md §4): the search bar 8 px
  /// below it and the first item 16 px, so this much of them is taken off.
  final double headerFoot;

  /// The height, padding aside, the list keeps for the items between a
  /// [header] that stays above it and a [footer] that stays below it.
  final double footerRoom;

  /// The latest words in the list, keyed, and the height of their lines:
  /// following goes no further down than shows their last line whole.
  final ({GlobalKey key, double line})? latestWords;

  /// The search bar has its own Close button: for a screen whose toolbar,
  /// and the Search button in it, is folded away while Search is open.
  final bool closeInSearchBar;

  /// The top margin [item]'s row draws nothing in before what it shows (a
  /// prompt bubble's 8 px, a reply's 16): taken off the list's top padding
  /// for the first item, so what the first row draws, not its box, is
  /// 16 px under the top bar, Search or the header (the layer rule; owner,
  /// 2026-11-25, REG-312.6 A). The gaps between rows are unchanged. Null
  /// takes nothing off.
  final double Function(T item)? leadingMarginOf;

  @override
  State<FollowingListView<T>> createState() => _FollowingListViewState<T>();
}

/// Imperative handle for [FollowingListView] — lets the host (e.g. an AppBar
/// action, or a send handler) open the outline or the search, or re-arm
/// auto-follow.
class FollowingListController {
  _FollowingListHooks? _attached;
  _FollowingListHooks? get _hooks => _attached;
  set _hooks(_FollowingListHooks? hooks) {
    _attached = hooks;
    _syncSearchable();
  }

  bool _syncPending = false;

  /// Sets [searchable] after the frame: the list attaches and detaches while
  /// it is built or torn down, when the Search button may not rebuild.
  void _syncSearchable() {
    if (_syncPending) return;
    _syncPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncPending = false;
      if (!_disposed) searchable.value = _attached?.canSearch() ?? false;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Whether a [FollowingListView] that searches is built for this
  /// controller: Search opens only in one, so its button is disabled while
  /// none is (an empty Chat, Draw or Workshop, Call with its topics above the
  /// list; owner, 2026-11-25, XC-70.17 A).
  final ValueNotifier<bool> searchable = ValueNotifier(false);

  /// Whether there is at least one outline landmark to show.
  bool get hasOutline => _hooks?.hasOutline() ?? false;

  /// Re-arm auto-follow on Send, or Retry/Continue of the last item.
  void armAutoFollow() => _hooks?.armAutoFollow();

  /// Open the Outline bottom sheet.
  void showOutline() => _hooks?.showOutline();

  /// Whether the search bar is open, for the Search button to show it.
  final ValueNotifier<bool> searchOpen = ValueNotifier(false);

  /// Open the search bar, or close it and clear its marks.
  void toggleSearch() => _hooks?.toggleSearch();

  /// The search bar's height as last laid out; 0 while it is closed.
  final ValueNotifier<double> searchBarHeight = ValueNotifier(0);

  /// Whether the search bar is open above a page [height] tall (the room
  /// between the screen's header and its foot) and leaves the items under it
  /// less than one [line] and a margin. A screen folds its header rows while
  /// this holds, the model row first, the toolbar only if that still isn't
  /// enough, so a match found can be read (coordinator, 2026-11-11: Draw's
  /// and Chat's bar left a phone on its side 0-13 px).
  bool searchLeavesNoLine(double height, double line) {
    final bar = searchBarHeight.value;
    return bar > 0 && height - bar < line + AppSpacing.md;
  }

  /// Whether the items and the footer, with the header, scroll as one page;
  /// set a frame after the list moves them.
  final ValueNotifier<bool> onePage = ValueNotifier(false);

  /// Whether, in a window [height] tall below the toolbar, the list's header,
  /// [FollowingListView.footerRoom] and footer, at the heights they were last
  /// laid out at, leave too little room, so they scroll as one page: for
  /// another part of the screen that follows the list's rule at its own
  /// height (the Workshop's Changes tab), rebuilt as [onePage] changes. False
  /// until the list has been laid out.
  bool scrollsAsOnePage(double height) =>
      _hooks?.scrollsAsOnePage(height) ?? false;

  bool _disposed = false;

  /// Frees the notifiers. The screen that owns the controller calls it from
  /// its own dispose; a list torn down in the same frame then skips its
  /// after-the-frame reset.
  void dispose() {
    _disposed = true;
    searchOpen.dispose();
    searchBarHeight.dispose();
    onePage.dispose();
    searchable.dispose();
  }
}

/// The app-bar button that opens and closes a [FollowingListView]'s search,
/// in the accent color while the search bar is open. Sized like the Outline
/// button it sits beside. Dimmed while there is nothing to search, and
/// disabled, looking the same, while no list is built for it to open in
/// (owner, 2026-11-25, XC-70.17 A).
class FollowingListSearchButton extends StatelessWidget {
  const FollowingListSearchButton({
    super.key,
    required this.controller,
    this.enabled = true,
    this.color,
    this.activeColor,
  });

  final FollowingListController controller;

  /// False while there is nothing to search: the button shows dimmed.
  final bool enabled;

  /// The icon's colors, for an app bar in a palette of its own (Call).
  final Color? color;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller.searchOpen,
      controller.searchable,
    ]),
    builder: (context, _) {
      final open = controller.searchOpen.value;
      final searchable = controller.searchable.value;
      final Color? iconColor;
      if (open) {
        iconColor = activeColor ?? context.appAccent;
      } else if (!enabled || !searchable) {
        iconColor = (color ?? Theme.of(context).colorScheme.onSurfaceVariant)
            .withValues(alpha: 0.4);
      } else {
        iconColor = color;
      }
      // One node: the icon button's own node carries the name, so a bare
      // toggled annotation above it would be a second, nameless stop.
      return MergeSemantics(
        child: Semantics(
          toggled: open,
          child: TopBarIconButton(
            tooltip: AppLocalizations.of(context).commonSearch,
            icon: Icon(AppIcons.search, color: iconColor),
            onPressed: searchable ? controller.toggleSearch : null,
          ),
        ),
      );
    },
  );
}

/// Non-generic hook surface the state registers with the controller, so the
/// controller need not carry the item type parameter.
class _FollowingListHooks {
  _FollowingListHooks({
    required this.hasOutline,
    required this.armAutoFollow,
    required this.showOutline,
    required this.canSearch,
    required this.toggleSearch,
    required this.scrollsAsOnePage,
  });
  final bool Function() hasOutline;
  final void Function() armAutoFollow;
  final void Function() showOutline;

  /// Whether [toggleSearch] opens a search: the list counts matches.
  final bool Function() canSearch;
  final void Function() toggleSearch;
  final bool Function(double height) scrollsAsOnePage;
}

/// Observe explicit moves at the position boundary: ensureVisible calls the
/// position directly, even while one of our driven animations is running.
/// Layout corrections do not use jumpTo/animateTo and remain distinct.
class _FollowingScrollController extends SimpleAutoScrollController {
  _FollowingScrollController({
    required this.ownMove,
    required this.externalMove,
  }) : super(
         suggestedRowHeight: 180,
         beginGetter: (r) => r.top,
         endGetter: (r) => r.bottom,
       );
  final bool Function() ownMove;
  final void Function(double offset, {required bool reader}) externalMove;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _FollowingScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    beforeMove: (offset, {required reader}) {
      if (!ownMove()) {
        externalMove(offset, reader: reader);
      }
    },
  );
}

class _FollowingScrollPosition extends ScrollPositionWithSingleContext {
  _FollowingScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    required this.beforeMove,
  });
  final void Function(double offset, {required bool reader}) beforeMove;

  /// Set while [moveTo] runs: the keys (ScrollAction) and a click on the
  /// scrollbar's track move the list through it, the reader's own moves;
  /// ensureVisible (a focus or a card's reveal) calls jumpTo or animateTo.
  bool _reader = false;

  @override
  Future<void> moveTo(
    double to, {
    Duration? duration,
    Curve? curve,
    bool? clamp = true,
  }) {
    _reader = true;
    try {
      return super.moveTo(to, duration: duration, curve: curve, clamp: clamp);
    } finally {
      _reader = false;
    }
  }

  @override
  void jumpTo(double value) {
    beforeMove(value, reader: _reader);
    super.jumpTo(value);
  }

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    beforeMove(to, reader: _reader);
    return super.animateTo(to, duration: duration, curve: curve);
  }
}

class _FollowingListViewState<T> extends State<FollowingListView<T>> {
  // A rough message-row estimate lets scroll_to_index forecast a distant
  // Outline target in one jump; exact positioning is corrected after layout.
  late final AutoScrollController _ctl = _FollowingScrollController(
    ownMove: () => _ownScrolls > 0,
    externalMove: _externalMove,
  );

  /// Whether the view is pinned to (auto-following) the bottom.
  bool _autoFollow = true;

  /// Coalesces rapid token rebuilds into one smooth follow animation at a time.
  /// Repeated `jumpTo(maxScrollExtent)` calls made streaming look jittery and
  /// feel like the list was fighting back.
  bool _followScheduled = false;
  bool _followAnimating = false;
  bool _followAgain = false;
  int _ownScrolls = 0;

  void _jumpPixels(double offset) {
    _ownScrolls++;
    try {
      _ctl.jumpTo(offset);
    } finally {
      _ownScrolls--;
    }
  }

  Future<void> _animatePixels(
    double offset, {
    required Duration duration,
    required Curve curve,
  }) {
    _ownScrolls++;
    try {
      return _ctl.animateTo(offset, duration: duration, curve: curve);
    } finally {
      _ownScrolls--;
    }
  }

  void _externalMove(double offset, {required bool reader}) {
    if (!_ctl.hasClients) return;
    final end = _end;
    if ((offset - end).abs() <= _bottomThreshold) {
      // The keys or the scrollbar's track taking the reader back to the end
      // resume following, as the wheel and a drag do (CHAT-48 line 1). A
      // focus reveal back to the composer does not re-arm it (REG-235).
      if (reader) {
        _autoFollow = true;
        _readerBelowWords = false;
        _matchRevealed = false;
      }
      return;
    }
    // While following, a move toward the end (an approval card bringing its
    // answers into view) is not the reader leaving it (REG-295).
    if (_autoFollow && offset >= _ctl.offset && offset <= end) return;
    _disarmAutoFollow();
    _readerBelowWords = offset > end;
    _matchRevealed = false;
  }

  /// Below this many pixels from offset 0 (the bottom) counts as "at bottom".
  /// A small threshold (not == 0) tolerates sub-pixel churn during streaming.
  static const _bottomThreshold = 24.0;

  final _showScrollToBottom = ValueNotifier<bool>(false);

  /// The button, its bottom margin and two lines of this list's text, at
  /// the current app and OS text sizes (AGT-38.18 A, owner, 2026-11-12).
  double _latestRoom = 0;

  final _latestViewportKey = GlobalKey();
  double _latestInset = 0;
  bool _latestInsetScheduled = false;

  /// Only the part of the system inset that actually overlaps the list:
  /// a composer, Call's controls or the shell's bar may already keep it clear.
  void _measureLatestInset() {
    if (_latestInsetScheduled) return;
    _latestInsetScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _latestInsetScheduled = false;
      if (!mounted) return;
      final box = _latestViewportKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final view = View.of(context);
      final ratio = view.devicePixelRatio;
      final visibleFoot =
          (view.physicalSize.height -
              max(view.viewPadding.bottom, view.viewInsets.bottom)) /
          ratio;
      final foot = box.localToGlobal(Offset(0, box.size.height)).dy;
      final inset = (foot - visibleFoot).clamp(0.0, box.size.height);
      if ((_latestInset - inset).abs() < 0.01) return;
      setState(() => _latestInset = inset);
      if (!_autoFollow) _refreshLatest();
    });
  }

  /// Clears the flash a moment after a jump; cancelled with the list, so a
  /// jump just before it closes leaves nothing running.
  Timer? _flashTimer;
  String? _flashId;

  /// The search: what is typed; how many matches each item holds, by item
  /// object, so an unchanged item is not counted again as the list changes
  /// around it; how many matches come before each item, so [_starts.last] is
  /// the count through the whole list; and which match is current.
  final _query = TextEditingController();
  Map<T, int> _counts = HashMap.identity();
  List<int> _starts = const [0];
  int _current = 0;
  int _revealGeneration = 0;

  /// Whether the current match was brought into view and the reader has
  /// not scrolled since: a list that then grows shows it again.
  bool _matchRevealed = false;
  bool _searchOpen = false;
  final _searchTexts = SearchTextCache();
  final Map<T, (bool, Object?, Widget)> _rows = HashMap.identity();

  /// True only while processing an input/scroll notification that Flutter has
  /// identified as user-driven. Layout-driven maxScrollExtent changes also call
  /// the controller listener, but leave this false, so they can never re-arm.
  bool _handlingUserScroll = false;

  /// With [FollowingListView.latestWords]: whether the reader's own scroll
  /// left the list below the latest words, among what comes after them,
  /// where following leaves it (CALL-34). Following and Scroll to latest
  /// message, which take the list to the words, clear it.
  bool _readerBelowWords = false;

  /// The list's height at its last metrics notification, to tell when the
  /// window resized it.
  double? _viewportDimension;

  /// With a [FollowingListView.footer]: whether it scrolls with the items,
  /// and what decides it, the height the header, the list and the footer
  /// share below the search bar and the footer's own, from the last layout.
  /// The footer is keyed so that moving between the two keeps its state (a
  /// focused, half-typed message box).
  bool _footerScrolls = false;
  double _pageHeight = 0;
  double? _footerHeight;
  bool _recheckScheduled = false;
  final _footerKey = GlobalKey();

  /// With a [FollowingListView.header] too: whether it was built into the
  /// scroll, which it joins and leaves with the footer (a frame later when
  /// the window's height moves the footer), and its height when last laid
  /// out; keyed as the footer is.
  bool _headerScrolls = false;
  double? _headerHeight;
  final _headerKey = GlobalKey();

  /// Has the focus while a field of the footer does (its message box), and
  /// the keyboard's height at the last layout: a keyboard that opens for it,
  /// or the footer joining the page while it has the focus, shows the
  /// footer's foot, so the field being typed in stays above the keyboard.
  final _footerFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  double _keyboard = 0;

  /// Whether the footer grew out of the room below the list, so that, once
  /// it is in the page, the page shows its foot, as it showed below the list.
  bool _footerGrewIn = false;
  bool _footerFootScheduled = false;

  /// The scroll notification the header's or the footer's own scrollables
  /// last sent (a text field's lines, the model bar), which the list's
  /// following ignores.
  Notification? _partNotification;

  @override
  void initState() {
    super.initState();
    widget.controller._hooks = _ownHooks;
    _ctl.addListener(_onScroll);
    // A list built while its controller already shows the bar (the same
    // screen rebuilt) takes the bar up with it; the button and bar agree.
    _searchOpen = widget.controller.searchOpen.value;
    // Built with items already in it, the list opens at their end, as it
    // follows items added later (CALL-32.4); with latest words the follow
    // corrects it once their row is laid out.
    if (widget.items.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _autoFollow && _ctl.hasClients) {
          _jumpPixels(_end);
          if (widget.latestWords != null) _scheduleFollow();
        }
      });
    }
  }

  /// What this list hands its controller. A list built anew under another
  /// parent (the Workshop's Split or Unified view, a window resized across
  /// 900 px) hands over its own before the old one is disposed, so a list
  /// lets go of its controller only while the controller still holds these
  /// (AGT-55).
  late final _ownHooks = _FollowingListHooks(
    hasOutline: () => _outlineItems.isNotEmpty,
    armAutoFollow: _armAutoFollow,
    showOutline: _showOutline,
    canSearch: () => _canSearch,
    toggleSearch: _toggleSearch,
    scrollsAsOnePage: _scrollsAsOnePage,
  );

  /// Whether [controller] still reaches this list.
  bool _holds(FollowingListController controller) =>
      identical(controller._hooks, _ownHooks);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rows.clear();
    _latestRoom =
        40 +
        AppSpacing.md +
        2 *
            threeConversationLines(
              context,
              Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14,
            ) /
            3;
    // A text-size change can cross the room rule without changing the
    // viewport's dimensions, so metrics alone cannot refresh the button.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_autoFollow) _refreshLatest();
    });
  }

  @override
  void didUpdateWidget(covariant FollowingListView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _rows.clear();
      _closeSearch(notifyAfterFrame: true);
      _searchTexts.retain(const []);
      _autoFollow = true;
      _readerBelowWords = false;
    }
    if (!identical(oldWidget.items, widget.items)) {
      final retained = HashSet<T>.identity()..addAll(widget.items);
      _rows.removeWhere((item, _) => !retained.contains(item));
    }
    if (oldWidget.controller != widget.controller) {
      if (_holds(oldWidget.controller)) oldWidget.controller._hooks = null;
      widget.controller._hooks = _ownHooks;
    } else if ((oldWidget.searchCountOf != null ||
            oldWidget.searchTextOf != null) !=
        _canSearch) {
      widget.controller._syncSearchable();
    }
    // Streaming within one conversation holds the current match when it can.
    if (!identical(oldWidget.items, widget.items) && _query.text.isNotEmpty) {
      _revealGeneration++;
      final item = _starts.last == 0 ? -1 : _itemOf(_current);
      final id = item < 0 ? null : oldWidget.idOf(oldWidget.items[item]);
      final number = item < 0 ? 0 : _current - _starts[item];
      _count(reuse: true);
      final keep = widget.items.indexWhere((t) => widget.idOf(t) == id);
      final held = keep < 0 ? 0 : _starts[keep + 1] - _starts[keep];
      _current = held > 0
          ? _starts[keep] + min(number, held - 1)
          : max(_starts.last - 1, 0);
    }
    // While armed, keep the bottom in view as content changes. In a reverse
    // list a growing bottom item already extends upward without moving offset 0,
    // so this is only needed to smooth over layout jitter / when a new item is
    // appended; it never fights a user who scrolled up because we bail unless
    // _autoFollow (which the user's scroll-up cleared).
    if (_autoFollow) {
      _scheduleFollow();
    }
  }

  @override
  void dispose() {
    _ctl.removeListener(_onScroll);
    _ctl.dispose();
    _footerFocus.dispose();
    _showScrollToBottom.dispose();
    _query.dispose();
    _flashTimer?.cancel();
    final controller = widget.controller;
    // A list built in this one's place already holds the controller, and
    // the bar, the page and the button are its own.
    final held = _holds(controller);
    if (held) controller._hooks = null;
    // The bar goes with the list (a new chat shows its empty state instead),
    // so the Search button must stop showing it open. After the frame: the
    // button may not rebuild while the tree is being torn down.
    if (held &&
        (controller.searchOpen.value ||
            controller.onePage.value ||
            controller.searchBarHeight.value > 0)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (controller._disposed) return;
        controller.searchOpen.value = false;
        controller.onePage.value = false;
        controller.searchBarHeight.value = 0;
      });
    }
    super.dispose();
  }

  /// Whether this list counts matches, so Search opens in it.
  bool get _canSearch =>
      widget.searchCountOf != null || widget.searchTextOf != null;

  void _toggleSearch() {
    if (!_canSearch) return;
    if (_searchOpen) {
      _closeSearch();
    } else {
      setState(() {
        _searchOpen = true;
        widget.controller.searchOpen.value = true;
      });
    }
  }

  void _closeSearch({bool notifyAfterFrame = false}) {
    _revealGeneration++;
    _query.clear();
    _searchBarHeight = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_searchOpen) widget.controller.searchBarHeight.value = 0;
    });
    setState(() {
      _searchOpen = false;
      if (notifyAfterFrame) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.controller.searchOpen.value = _searchOpen;
        });
      } else {
        widget.controller.searchOpen.value = false;
      }
      _counts = HashMap.identity();
      _starts = const [0];
      _current = 0;
    });
  }

  /// The search bar's height as last reported to the controller.
  double _searchBarHeight = 0;

  /// Tells the controller, after the frame, the height the bar was laid out
  /// at, for a screen whose header folds while it is open.
  void _searchBarLaidOut(double height) {
    if (height == _searchBarHeight) return;
    _searchBarHeight = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchOpen) {
        widget.controller.searchBarHeight.value = _searchBarHeight;
      }
    });
  }

  /// Counts the matches in every item; when [reuse] (the same text, the list
  /// changed), an item already counted keeps its count.
  void _count({required bool reuse}) {
    final of = widget.searchCountOf;
    final query = _query.text;
    final items = widget.items;
    final counts = HashMap<T, int>.identity();
    final starts = List<int>.filled(items.length + 1, 0);
    final textOf = widget.searchTextOf;
    final sourceOf = widget.searchSourceOf;
    _searchTexts.retain(items.map(widget.idOf));
    if ((of != null || textOf != null) && query.isNotEmpty) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final n = textOf != null && sourceOf != null
            ? _searchTexts
                  .text(widget.idOf(item), sourceOf(item), (_) => textOf(item))
                  .count(query)
            : counts[item] ??
                  (reuse ? _counts[item] : null) ??
                  of!(item, query);
        counts[item] = n;
        starts[i + 1] = starts[i] + n;
      }
    }
    _counts = counts;
    _starts = starts;
  }

  /// The item holding match [match], counted through the whole list.
  int _itemOf(int match) {
    var lo = 0;
    var hi = _starts.length - 2;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_starts[mid] <= match) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Counts the matches of new text and makes the last current: a
  /// conversation is read from its end.
  void _search(String _) {
    _revealGeneration++;
    setState(() {
      _count(reuse: false);
      _current = max(_starts.last - 1, 0);
    });
    if (_starts.last > 0) _revealCurrent();
  }

  /// Moves [by] matches on, wrapping round at either end.
  void _stepSearch(int by) {
    final total = _starts.last;
    if (total == 0) return;
    setState(() => _current = (_current + by) % total);
    _revealCurrent();
  }

  /// Brings the current match into view once it is laid out: straight to it
  /// when its row is built, else to its row first and then to it.
  void _revealCurrent() {
    _autoFollow = false; // "read back" — don't get yanked by new output
    _matchRevealed = true;
    final generation = ++_revealGeneration;
    final item = _itemOf(_current);
    bool active() => mounted && generation == _revealGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!active() || _showCurrentMatch()) return;
      // scrollToIndex queues uncancellable internal animations. Search instead
      // locates lazy rows one frame at a time, checking its generation each time.
      while (active() && _ctl.hasClients) {
        final tag = _ctl.tagMap[item];
        final tagContext = tag?.context;
        if (tagContext != null && !tagContext.mounted) return;
        final target = tagContext?.findRenderObject();
        if (target != null) {
          final viewport = RenderAbstractViewport.of(target);
          final offset = viewport.getOffsetToReveal(target, 0).offset;
          _jumpPixels(offset.clamp(0, _ctl.position.maxScrollExtent));
          break;
        }
        final indexes = _ctl.tagMap.keys;
        if (indexes.isEmpty) return;
        final nearest = indexes.reduce(
          (a, b) => (a - item).abs() < (b - item).abs() ? a : b,
        );
        final distance = (item - nearest) * (_ctl.suggestedRowHeight ?? 180);
        final step = distance.abs() < _ctl.position.viewportDimension
            ? _ctl.position.viewportDimension * distance.sign
            : distance;
        final offset = (_ctl.offset + step)
            .clamp(0, _ctl.position.maxScrollExtent)
            .toDouble();
        if (offset == _ctl.offset) return;
        _jumpPixels(offset);
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!active()) return;
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (active()) _showCurrentMatch();
        })
        ..ensureVisualUpdate();
    });
  }

  /// Scrolls the current match into view with a quarter of the list's height
  /// above and below it, so it is read with the text around it.
  bool _showCurrentMatch() {
    final root = context.findRenderObject();
    if (root == null || !_ctl.hasClients) return false;
    _ownScrolls++;
    try {
      return revealCurrentMatch(
        root,
        margin: EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: _ctl.position.viewportDimension / 4,
        ),
        duration: Duration.zero,
        curve: Curves.easeOut,
      );
    } finally {
      _ownScrolls--;
    }
  }

  /// Where following takes the list, and Scroll to latest message returns
  /// it: the list's end, or with [FollowingListView.latestWords] no further
  /// than puts their last line at the window's top. Where their foot meets
  /// the window's foot when even that line is taller than the window.
  double get _end {
    final position = _ctl.position;
    final end = position.maxScrollExtent;
    final words = widget.latestWords;
    final target = words?.key.currentContext?.findRenderObject();
    if (words == null || target is! RenderBox || !target.hasSize) return end;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return end;
    final foot = viewport.getOffsetToReveal(target, 1).offset;
    final above = max(0.0, position.viewportDimension - words.line);
    return (foot + above).clamp(position.minScrollExtent, end);
  }

  /// At [_end], or below it among what comes after the latest words.
  bool get _atBottom {
    if (!_ctl.hasClients) return true;
    final end = _end;
    final below = end - _ctl.offset;
    return below <= _bottomThreshold &&
        below >= end - _ctl.position.maxScrollExtent - _bottomThreshold;
  }

  /// Whether the header, scrolling with the items, reaches down to where the
  /// Scroll to latest message button floats (its margin and its 40 px): the
  /// button then stays away, so it never covers the header's controls.
  bool get _headerAtFoot =>
      _headerScrolls &&
      _ctl.hasClients &&
      (_headerHeight ?? 0) - _ctl.offset >
          _ctl.position.viewportDimension - AppSpacing.md - _latestInset - 40;

  /// In a strip too short for two lines above the button and its margin,
  /// the button would cover the conversation. Ordinary scrolling still
  /// reaches its end; a taller strip brings the button back.
  bool get _stripTooShort =>
      _ctl.hasClients &&
      _ctl.position.viewportDimension < _latestRoom + _latestInset;

  /// Offset changes update the affordance and, only while inside a known
  /// user-driven scroll notification, re-arm when the user reaches the bottom.
  /// Content/layout growth can change maxScrollExtent too, but it is not handled
  /// under [_handlingUserScroll], so it cannot accidentally re-arm.
  void _onScroll() {
    if (!_ctl.hasClients) return;
    _refreshLatest();
    if (_handlingUserScroll) {
      _noteReaderPlace();
      _matchRevealed = false;
    }
    if (_handlingUserScroll && _atBottom) _autoFollow = true;
  }

  /// After the reader's own scroll: whether it left the list below the
  /// latest words.
  void _noteReaderPlace() {
    _readerBelowWords = widget.latestWords != null && _ctl.offset > _end + 0.5;
  }

  /// The window changed the list's height from [old] to [now] (a phone
  /// turned, a split screen left). Called after the layout.
  void _viewportResized(double old, double now) {
    // Following with latest words, the list is taken to them again: where it
    // was, at the list's end in a taller window, is below them in a shorter
    // one, which only a reader who scrolled there keeps (CALL-34, K1).
    if (widget.latestWords != null &&
        _autoFollow &&
        !_readerBelowWords &&
        _ctl.hasClients) {
      final end = _end;
      if ((_ctl.offset - end).abs() > 0.5) _jumpPixels(end);
    }
    // A match found while the keyboard left the list under a line (a phone
    // on its side) sat above the list's top, under the search bar, once the
    // keyboard closed; it is shown again in the taller list, unless the
    // reader has scrolled since or is typing in the footer, which the list
    // keeps in view (DRAW-28 line 3).
    if (now > old &&
        _matchRevealed &&
        _searchOpen &&
        _starts.last > 0 &&
        !_footerFocus.hasFocus) {
      _showCurrentMatch();
    }
  }

  /// Shows Scroll to latest message while the end of the list is below the
  /// window, unless it would cover the header or a short conversation strip.
  void _refreshLatest() {
    _showScrollToBottom.value = !_atBottom && !_headerAtFoot && !_stripTooShort;
  }

  void _scheduleFollow() {
    if (!_autoFollow) return;
    if (_followAnimating) {
      // Table/code-block layout often grows in larger bursts while an animation
      // is still running. Remember that growth and chase the new extent once,
      // instead of dropping the update (which caused visible stop/start jumps).
      _followAgain = true;
      return;
    }
    if (_followScheduled) return;
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (mounted) _followToBottom();
    });
  }

  Future<void> _followToBottom() async {
    if (!_ctl.hasClients || !_autoFollow || _followAnimating) return;
    final bottom = _end;
    final offset = _ctl.offset;
    // Already there, or below it among what comes after the latest words
    // where a reader who scrolled down stays. A place below them the reader
    // didn't scroll to is left behind: the turns changed under the list (a
    // shorter call opened over a longer one, Redo, the tips giving way to
    // the learner's turn, a wider window), which leaves it at their old
    // end (CALL-34's rule).
    if (offset >= bottom - 0.5 &&
        offset <=
            (_readerBelowWords ? _ctl.position.maxScrollExtent : bottom) +
                0.5) {
      return;
    }
    _readerBelowWords = false;
    final distance = (bottom - offset).abs();
    // A markdown table/code block lays out in one burst, so maxScrollExtent can
    // jump by a whole element's height in a single frame. Animating that large
    // delta produces a long visible sweep (and overshoot when the table then
    // reflows its columns). Snap instantly for big jumps; only ease small
    // token-sized growth so ordinary streaming still looks smooth.
    if (distance > _followSnapThreshold) {
      _jumpPixels(bottom);
      final again = _followAgain;
      _followAgain = false;
      if (mounted && _autoFollow && (again || !_atBottom)) _scheduleFollow();
      return;
    }
    _followAnimating = true;
    try {
      // A new extent that arrives during this animation is picked up by the
      // post-completion schedule below.
      await _animatePixels(
        bottom,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    } finally {
      _followAnimating = false;
    }
    final again = _followAgain;
    _followAgain = false;
    if (mounted && _autoFollow && (again || !_atBottom)) _scheduleFollow();
  }

  /// Growth beyond this (a table/code block appearing) is snapped instantly
  /// instead of animated, to avoid a long sweep + overshoot. Token-sized growth
  /// stays under it and eases smoothly.
  static const _followSnapThreshold = 220.0;

  /// Ground-truth user input boundary. Called before the resulting scroll
  /// offset/layout notifications, so already-queued post-frame pins observe
  /// `_autoFollow == false` and cannot yank the viewport back down.
  void _disarmAutoFollow() {
    // Cancel any in-flight DrivenScrollActivity at its current pixel before
    // disarming. Otherwise an already-started follow animation keeps moving
    // after the user's wheel/drag and visibly fights their input.
    if (_ctl.hasClients && _followAnimating) {
      _jumpPixels(_ctl.offset);
    }
    _autoFollow = false;
    _followScheduled = false;
    _followAnimating = false;
    _followAgain = false;
  }

  /// Marks the current notification as user-driven, applies [action], then
  /// evaluates whether that input landed at the bottom (which re-arms follow).
  void _handleUserScroll(VoidCallback action) {
    _handlingUserScroll = true;
    action();
    if (_ctl.hasClients) {
      _noteReaderPlace();
      final atBottom = _atBottom;
      _showScrollToBottom.value =
          !atBottom && !_headerAtFoot && !_stripTooShort;
      if (atBottom) _autoFollow = true;
    }
    _handlingUserScroll = false;
  }

  void _armAutoFollow() {
    _autoFollow = true;
    _showScrollToBottom.value = false;
    _scheduleFollow();
  }

  /// Scroll to latest message, pressed. The button goes at once, and a
  /// screen reader's focus on it with it, which TalkBack then put on the
  /// first node at the top of the view; as the list arrives the focus goes
  /// to the latest message instead (to [FollowingListView.latestWords] when
  /// there are any), unless the reader took the list elsewhere on the way
  /// (XC-50 line 11).
  void _scrollToBottom() {
    if (!_ctl.hasClients) return;
    _autoFollow = true;
    _readerBelowWords = false;
    _showScrollToBottom.value = false;
    unawaited(
      _animatePixels(
        _end,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      ).then((_) => _focusLatest()),
    );
  }

  /// Sends a screen reader's focus to the latest message, after this
  /// frame's semantics are sent, so the event names a node it has.
  void _focusLatest() {
    if (!mounted || !_autoFollow) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !_autoFollow || widget.items.isEmpty) return;
        final target =
            widget.latestWords?.key.currentContext?.findRenderObject() ??
            _ctl.tagMap[widget.items.length - 1]?.context.findRenderObject();
        if (target == null || !target.attached) return;
        target.sendSemanticsEvent(const FocusSemanticEvent());
      })
      ..ensureVisualUpdate();
  }

  Future<void> _jumpTo(int index, String id) async {
    _autoFollow = false; // "read back" — don't get yanked by new output
    // AutoScrollController can locate a lazily-built/off-screen row by index;
    // ensureVisible on a GlobalKey only worked for already-built visible rows,
    // which broke Outline after moving from ScrollablePositionedList.
    // Give scroll_to_index an approximate row height so it can jump close to a
    // distant target in one move instead of visibly walking through every item.
    await _ctl.scrollToIndex(
      index,
      // Outline is navigation, not reading motion: jump quickly to a distant
      // prompt rather than slowly traversing the entire transcript.
      duration: const Duration(milliseconds: 10),
      preferPosition: AutoScrollPosition.begin,
    );
    if (!mounted) return;
    setState(() => _flashId = id);
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _flashId = null);
    });
  }

  List<(int index, T item, String label)> get _outlineItems {
    final of = widget.outlineOf;
    if (of == null) return const [];
    final out = <(int, T, String)>[];
    for (var i = 0; i < widget.items.length; i++) {
      final item = widget.items[i];
      final label = of(item);
      if (label != null) out.add((i, item, label));
    }
    return out;
  }

  void _showOutline() {
    final prompts = _outlineItems;
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppPickerHeader(
            title: AppLocalizations.of(context).chatOutline,
            detail: AppLocalizations.of(
              context,
            ).chatOutlineCount(prompts.length),
          ),
          Expanded(
            child: prompts.isEmpty
                ? Center(
                    child: Text(
                      AppLocalizations.of(context).chatOutlineEmpty,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(
                      top: AppSpacing.sm,
                      bottom: AppSpacing.lg,
                    ),
                    itemCount: prompts.length,
                    itemBuilder: (context, i) {
                      final (index, item, raw) = prompts[i];
                      var label = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
                      if (label.isEmpty) {
                        label = AppLocalizations.of(
                          context,
                        ).chatOutlinePromptEmpty;
                      }
                      if (label.length > 70) {
                        label = '${prefixKeepingPairs(label, 69).trim()}…';
                      }
                      return ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 12,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: AppTypography.scaled(context, 0.85),
                            ),
                          ),
                        ),
                        // 13/14 of the body text, following Text size: a
                        // dense tile sets 13 px over the theme (owner,
                        // 2026-11-30, SET-57.1 A).
                        title: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTypography.scaled(context, 13 / 14),
                          ),
                        ),
                        onTap: () {
                          Navigator.of(context).pop();
                          _jumpTo(index, widget.idOf(item));
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// Clear of a system bar or cutout at the side of a phone on its side, as
  /// the top bar; the footer's own [SafeArea] and the rail's side, taken off
  /// by the shell, then don't add it again (XC-46).
  /// [child] clear of a side system bar or cutout; the search bar's
  /// buttons' targets reach into the gaps above and below it, over the page
  /// ([ReachScope]).
  Widget _clearOfSides(Widget child) =>
      SafeArea(top: false, bottom: false, child: ReachScope(child: child));

  @override
  Widget build(BuildContext context) {
    final footer = widget.footer;
    if (footer == null) {
      return _clearOfSides(
        Column(
          children: [
            if (_searchOpen) _searchBar(),
            // Keyed so the list keeps its scroll and rows as the bar comes and
            // goes above it.
            Expanded(
              key: const ValueKey('following-list'),
              child: _list(context),
            ),
          ],
        ),
      );
    }
    final header = widget.header;
    // The header goes where the heights of the last layout put the footer.
    _headerScrolls = header != null && _scrollsAsOnePage(_pageHeight);
    return _clearOfSides(
      CustomMultiChildLayout(
        delegate: _BarsAbove(),
        children: [
          if (header != null && !_headerScrolls)
            LayoutId(
              id: _Slot.header,
              child: _part(header, _headerKey, _headerLaidOut),
            ),
          if (_searchOpen) LayoutId(id: _Slot.search, child: _searchBar()),
          LayoutId(
            id: _Slot.list,
            // Keyed as without a footer.
            child: KeyedSubtree(
              key: const ValueKey('following-list'),
              child: LayoutBuilder(
                // The list's own context, as without a footer: what the rows
                // depend on (the theme, the language) clears [_rows].
                builder: (_, constraints) =>
                    _withFooter(context, footer, constraints.maxHeight),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The list and [footer] in [height]: the footer below the list while that
  /// leaves the items [FollowingListView.footerRoom], else at the end of the
  /// list's scroll, with the header, if any, at its start. The footer's
  /// height is the one it was last laid out at, so a footer that grows or
  /// shrinks across the line moves a frame later; in between the list only
  /// gets less room, and nothing overflows. The header follows the footer,
  /// a frame later when [height] alone moves the footer.
  Widget _withFooter(BuildContext context, Widget footer, double height) {
    final header = widget.header;
    // A header above the list has just been laid out and has its share.
    _pageHeight =
        height + (header != null && !_headerScrolls ? _headerHeight ?? 0 : 0);
    final scrolled = _footerScrolls;
    _footerScrolls = _scrollsAsOnePage(_pageHeight);
    if (header != null && _headerScrolls != _footerScrolls) _recheck();
    final onePage = widget.controller.onePage;
    if (onePage.value != _footerScrolls) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) onePage.value = _footerScrolls;
      });
    }
    // The body leaves the keyboard out; the view has it.
    final keyboard = View.of(context).viewInsets.bottom;
    if (_footerScrolls &&
        ((_footerFocus.hasFocus && (!scrolled || keyboard > _keyboard)) ||
            (!scrolled && _footerGrewIn))) {
      _showFooterFoot();
    }
    _footerGrewIn = false;
    _keyboard = keyboard;
    final measured = _part(
      Focus(focusNode: _footerFocus, child: footer),
      _footerKey,
      _footerLaidOut,
    );
    return CustomMultiChildLayout(
      delegate: _FooterBelow(),
      children: [
        LayoutId(
          id: _Slot.list,
          child: _list(
            context,
            scrollingHeader: header != null && _headerScrolls
                ? _part(header, _headerKey, _headerLaidOut)
                : null,
            scrollingFooter: _footerScrolls ? measured : null,
          ),
        ),
        if (!_footerScrolls) LayoutId(id: _Slot.footer, child: measured),
      ],
    );
  }

  /// The header or the footer ([part]): keyed by [key], so it keeps its
  /// state as it moves into the scroll and out, telling [onLayout] its
  /// height, and with its own scrolling kept from the list's following.
  Widget _part(Widget part, GlobalKey key, ValueChanged<double> onLayout) =>
      NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _partNotification = notification;
          return false;
        },
        child: _SizeReport(
          onLayout: onLayout,
          child: KeyedSubtree(key: key, child: part),
        ),
      );

  /// Whether the items keep [FollowingListView.footerRoom] with the header
  /// above them and a footer [footerHeight] tall below them, in the page's
  /// height or in [height].
  bool _footerFits(double footerHeight, [double? height]) =>
      (height ?? _pageHeight) -
          (widget.header == null ? 0 : _headerHeight ?? 0) -
          footerHeight >=
      widget.footerRoom + 2 * AppSpacing.md;

  bool _scrollsAsOnePage(double height) {
    final footer = _footerHeight;
    return footer != null && !_footerFits(footer, height);
  }

  /// Keeps the footer's height, or the header's; when it puts them on the
  /// other side of [FollowingListView.footerRoom], the next frame moves them.
  /// A footer in the page that changes height while the page shows it keeps
  /// its foot shown.
  void _footerLaidOut(double height) {
    final before = _footerHeight;
    _footerHeight = height;
    if (_footerFits(height) == _footerScrolls) {
      if (!_footerScrolls && before != null && height > before) {
        _footerGrewIn = true;
      }
      _recheck();
    } else if (_footerScrolls &&
        before != null &&
        height != before &&
        _showsFooter(before)) {
      _showFooterFoot();
    }
  }

  /// Whether the page, as last laid out, follows its end or is at it, or has
  /// in view some of a footer [height] tall that has the focus; not while
  /// the user's own scrolling (a drag, a fling, an Outline jump) moves it.
  bool _showsFooter(double height) {
    if (!_ctl.hasClients) return false;
    final position = _ctl.position;
    if (!position.hasContentDimensions || !position.hasPixels) return false;
    if (_autoFollow) return true;
    if (position.isScrollingNotifier.value) return false;
    final below = position.maxScrollExtent - position.pixels;
    return below <= _bottomThreshold ||
        (_footerFocus.hasFocus && below < height);
  }

  /// After this frame, takes the one page to its end, where the footer's
  /// foot shows: once, however many rules ask for it in the frame.
  void _showFooterFoot() {
    if (_footerFootScheduled) return;
    _footerFootScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _footerFootScheduled = false;
      if (!mounted || !_footerScrolls || !_ctl.hasClients) return;
      final end = _ctl.position.maxScrollExtent;
      if ((end - _ctl.offset).abs() > 0.5) _jumpPixels(end);
    });
  }

  void _headerLaidOut(double height) {
    _headerHeight = height;
    final footer = _footerHeight;
    if (footer != null && _footerFits(footer) == _footerScrolls) _recheck();
  }

  void _recheck() {
    if (_recheckScheduled) return;
    _recheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recheckScheduled = false;
      if (!mounted) return;
      setState(() {});
      // The footer joining or leaving the scroll moves its bottom.
      if (_autoFollow) _scheduleFollow();
    });
  }

  /// The items' scroll view, and the Scroll to latest message button over it;
  /// [scrollingHeader] is the scroll's first part and [scrollingFooter] its
  /// last.
  Widget _list(
    BuildContext context, {
    Widget? scrollingHeader,
    Widget? scrollingFooter,
  }) {
    _measureLatestInset();
    final items = widget.items;
    final query = _searchOpen ? _query.text : '';
    final currentItem = _starts.last == 0 ? -1 : _itemOf(_current);
    final rows = [
      for (var i = 0; i < items.length; i++)
        AutoScrollTag(
          key: ValueKey(widget.idOf(items[i])),
          controller: _ctl,
          index: i,
          // Always in the tree, marking nothing until there is a search, so
          // opening one keeps every row's state.
          child: SearchHighlight(
            query: query,
            current: i == currentItem ? _current - _starts[i] : -1,
            child: _row(context, items[i]),
          ),
        ),
    ];
    // The first item 16 px below the toolbar or the search bar, or below
    // what the header shows where the header is just above the items (the
    // layer rule, DESIGN.md §4).
    final underHeader =
        widget.footer != null &&
        widget.header != null &&
        (scrollingHeader != null || !_searchOpen);
    // What the first row draws, not its own top margin (REG-312.6 A).
    final leading = items.isEmpty
        ? 0.0
        : widget.leadingMarginOf?.call(items.first) ?? 0.0;
    final padding = EdgeInsets.fromLTRB(
      AppSpacing.md,
      max(
        0.0,
        (underHeader ? AppSpacing.md - widget.headerFoot : AppSpacing.md) -
            leading,
      ),
      AppSpacing.md,
      AppSpacing.md,
    );
    // Lay out rows well before they reach the viewport. The list still lays
    // out children LAZILY (only viewport + cacheExtent); off-screen rows are
    // built but NOT measured, so maxScrollExtent stays ESTIMATED and corrects
    // as tall/late-sizing rows (tables, code, math, dividers) scroll in —
    // jerking the scrollbar thumb (pos/size = offset/maxExtent). A generous
    // cacheExtent measures rows far ahead so maxScrollExtent is effectively
    // exact and the thumb doesn't resize mid-scroll. 32000px (~many screens)
    // balances smoothness against the memory/up-front-layout cost of eagerly
    // measuring a very long transcript.
    final cacheExtent = ScrollCacheExtent.pixels(32000);
    return Stack(
      key: _latestViewportKey,
      children: [
        Listener(
          // Desktop mouse wheel / trackpad wheel events do not reliably expose
          // a non-idle userScrollDirection. Disarm at the raw input boundary.
          onPointerSignal: (event) {
            if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
              // Negative dy = wheel up (away from bottom) → disarm. Positive
              // dy = wheel down; let the list move, then the controller/listener
              // re-arms once it reaches the bottom.
              if (event.scrollDelta.dy < 0) _disarmAutoFollow();
              _handlingUserScroll = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (_ctl.hasClients) _noteReaderPlace();
                if (_ctl.hasClients && _atBottom) _autoFollow = true;
                _handlingUserScroll = false;
              });
            }
          },
          // Every notification, for the list's metrics as well as its
          // scrolling.
          child: NotificationListener<Notification>(
            onNotification: (notification) {
              // The list's end can move without a scroll (a reply growing
              // while it is read back, the window's height changing); while
              // following, the follow takes the list there instead.
              if (notification is ScrollMetricsNotification) {
                if (notification.depth == 0) {
                  final old = _viewportDimension;
                  final now = notification.metrics.viewportDimension;
                  _viewportDimension = now;
                  _measureLatestInset();
                  if (old != null && old != now) _viewportResized(old, now);
                  if (!_autoFollow) _refreshLatest();
                }
                return false;
              }
              if (notification is! ScrollNotification) return false;
              // The header's or the footer's own scrolling (the model bar,
              // the text field's lines) is not the user moving through the
              // items.
              if (identical(notification, _partNotification)) return false;
              // Touch/trackpad drag on mobile/desktop.
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _handleUserScroll(_disarmAutoFollow);
              } else if (notification is ScrollUpdateNotification &&
                  notification.dragDetails != null) {
                _handleUserScroll(_disarmAutoFollow);
              } else if (notification is UserScrollNotification &&
                  notification.direction != ScrollDirection.idle) {
                // Keyboard, scrollbar and platform-specific user scrolling.
                _handlingUserScroll = true;
                if (!_atBottom) _disarmAutoFollow();
              } else if (notification is UserScrollNotification &&
                  notification.direction == ScrollDirection.idle) {
                // The user-driven scroll settled: reaching bottom resumes
                // following; otherwise remain disarmed at the user's position.
                if (_ctl.hasClients) _noteReaderPlace();
                if (_ctl.hasClients && _atBottom) _autoFollow = true;
                _handlingUserScroll = false;
              }
              return false;
            },
            child: widget.footer == null
                ? ListView(
                    controller: _ctl,
                    padding: padding,
                    scrollCacheExtent: cacheExtent,
                    children: rows,
                  )
                // The same list as slivers, so the header and the footer can
                // join it and leave it again without the rows or the scroll
                // being rebuilt; keyed, as they come and go around the rows.
                : CustomScrollView(
                    controller: _ctl,
                    scrollCacheExtent: cacheExtent,
                    semanticChildCount: rows.length,
                    slivers: [
                      if (scrollingHeader != null)
                        SliverToBoxAdapter(
                          key: const ValueKey(_Slot.header),
                          child: scrollingHeader,
                        ),
                      SliverPadding(
                        key: const ValueKey(_Slot.list),
                        padding: padding,
                        sliver: SliverList.list(children: rows),
                      ),
                      if (scrollingFooter != null)
                        // At the page's foot, below a conversation too short
                        // to fill it.
                        SliverLayoutBuilder(
                          key: const ValueKey(_Slot.footer),
                          builder: (context, constraints) => SliverToBoxAdapter(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: max(
                                  0.0,
                                  constraints.viewportMainAxisExtent -
                                      constraints.precedingScrollExtent,
                                ),
                              ),
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: scrollingFooter,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: _showScrollToBottom,
          builder: (context, show, _) => show
              ? Positioned(
                  bottom: AppSpacing.md + _latestInset,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: _themed(
                      ScrollToBottomButton(onPressed: _scrollToBottom),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, T item) {
    final flash = _flashId == widget.idOf(item);
    final version = widget.rowVersionOf?.call(item);
    final cached = _rows[item];
    if (cached != null && cached.$1 == flash && cached.$2 == version) {
      return cached.$3;
    }
    final row = widget.itemBuilder(context, item, flash);
    _rows[item] = (flash, version, row);
    return row;
  }

  Widget _searchBar() {
    // 8 px below the toolbar, or below what a header above it shows (the
    // layer rule, DESIGN.md §4); the items keep their 16 px under it.
    final headerAbove =
        widget.footer != null && widget.header != null && !_headerScrolls;
    final above = headerAbove
        ? max(0.0, AppSpacing.sm - widget.headerFoot)
        : AppSpacing.sm;
    final bar = Padding(
      padding: EdgeInsets.fromLTRB(AppSpacing.md, above, AppSpacing.sm, 0),
      child: FindBar(
        controller: _query,
        total: _starts.last,
        current: _current,
        onChanged: _search,
        onStep: _stepSearch,
        onClose: _closeSearch,
        showClose: widget.closeInSearchBar,
        // Its buttons' targets reach up no further than the gap: past it is
        // the top bar, or a header's own targets below its outline.
        reach: EdgeInsets.fromLTRB(
          double.infinity,
          above,
          double.infinity,
          double.infinity,
        ),
      ),
    );
    return _SizeReport(onLayout: _searchBarLaidOut, child: _themed(bar));
  }

  /// [child] in [FollowingListView.controlsTheme], if there is one.
  Widget _themed(Widget child) {
    final theme = widget.controlsTheme;
    return theme == null ? child : Theme(data: theme, child: child);
  }
}

enum _Slot { header, search, list, footer }

/// The header and the search bar at their own heights, one below the other
/// at the top and centred as in a column, and the list in what they leave.
class _BarsAbove extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    var top = 0.0;
    for (final slot in const [_Slot.header, _Slot.search]) {
      if (!hasChild(slot)) continue;
      final bar = layoutChild(slot, BoxConstraints(maxWidth: size.width));
      positionChild(slot, Offset((size.width - bar.width) / 2, top));
      top += bar.height;
    }
    layoutChild(
      _Slot.list,
      BoxConstraints.tightFor(
        width: size.width,
        height: max(0.0, size.height - top),
      ),
    );
    positionChild(_Slot.list, Offset(0, min(top, size.height)));
  }

  @override
  bool shouldRelayout(_BarsAbove oldDelegate) => false;
}

/// The footer at its own height at the bottom, centred as in a column, and the
/// list above it in what is left.
class _FooterBelow extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    var footer = Size.zero;
    if (hasChild(_Slot.footer)) {
      footer = layoutChild(_Slot.footer, BoxConstraints(maxWidth: size.width));
      positionChild(
        _Slot.footer,
        Offset((size.width - footer.width) / 2, size.height - footer.height),
      );
    }
    layoutChild(
      _Slot.list,
      BoxConstraints.tightFor(
        width: size.width,
        height: max(0.0, size.height - footer.height),
      ),
    );
    positionChild(_Slot.list, Offset.zero);
  }

  @override
  bool shouldRelayout(_FooterBelow oldDelegate) => false;
}

/// Tells [onLayout] its child's height each time it is laid out.
class _SizeReport extends SingleChildRenderObjectWidget {
  const _SizeReport({required this.onLayout, super.child});

  final ValueChanged<double> onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReport(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReport renderObject,
  ) => renderObject.onLayout = onLayout;
}

class _RenderSizeReport extends RenderProxyBox {
  _RenderSizeReport(this.onLayout);

  ValueChanged<double> onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout(size.height);
  }
}

/// Three lines of a conversation's text at [fontSize]: the room, padding
/// aside, a conversation keeps above its message box before the two scroll as
/// one page ([FollowingListView.footerRoom], [EmptyConversationPage]; owner,
/// 2026-11-08, CHAT-31.4: the rule OCR's result follows, TR-27.4).
double threeConversationLines(BuildContext context, double fontSize) {
  final line = TextPainter(
    text: TextSpan(
      text: 'M',
      style: Theme.of(
        context,
      ).textTheme.bodyMedium?.copyWith(fontSize: fontSize),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final height = line.height;
  line.dispose();
  return 3 * height;
}

/// A conversation not started yet above [footer], placed as
/// [FollowingListView] places its items: in what the footer, and the
/// [header] when given, leave while that is at least [room] and the list's
/// padding (and not [onePage]), else as one page with the header at its top
/// and the footer at its foot, which shows first.
class EmptyConversationPage extends StatefulWidget {
  const EmptyConversationPage({
    super.key,
    required this.footer,
    required this.room,
    required this.placeholder,
    this.header,
    this.onePage = false,
    this.opensAtTop = false,
  });

  final Widget footer;

  /// At the page's top, as [FollowingListView.header]; part of the page that
  /// scrolls, which with room is the window's height and doesn't.
  final Widget? header;

  /// As [FollowingListView.footerRoom]: the height, padding aside, kept for
  /// what stands in for the conversation.
  final double room;

  /// What stands in for the conversation. Given null it fills its box;
  /// otherwise it is part of a page that scrolls: at least that tall, and as
  /// tall as it needs.
  final Widget Function(double? minHeight) placeholder;

  /// One page whatever the room: while Chat's or Draw's model row folds for
  /// the setup, whose Providers & models button then shows whole at the
  /// page's foot above the box, where the room the fold frees would put the
  /// setup in its own box, top first, the button below the box's foot
  /// (REG-247.22).
  final bool onePage;

  /// With a [header] in a page too short for it, the page opens at its top,
  /// the header whole below the toolbar, instead of at the footer: when it is
  /// built and when the window turns (its width changes; a keyboard, which
  /// only changes the height, does not), unless the footer has the focus. So
  /// that nothing is typed into a box out of view, the page shows the
  /// footer's foot as the footer takes the focus (a tap on the box), as a key
  /// is typed in it and as a keyboard opens for it (the Workshop's new
  /// session, its options bar; owner, 2026-11-15).
  final bool opensAtTop;

  @override
  State<EmptyConversationPage> createState() => _EmptyConversationPageState();
}

class _EmptyConversationPageState extends State<EmptyConversationPage> {
  final _scroll = ScrollController();
  final _footerFocus = FocusNode(canRequestFocus: false, skipTraversal: true);

  /// The window's width at the last build, and whether the page is still to
  /// be taken to its top: when it is first built and when the window turns
  /// (its width changes; a keyboard, which only changes the height, not).
  double? _width;
  bool _topWanted = false;

  /// The page's height at its last layout, to tell a keyboard opening.
  double? _viewport;

  /// Whether the footer had the focus at its last change.
  bool _footerHadFocus = false;

  @override
  void initState() {
    super.initState();
    _footerFocus.addListener(_footerFocusChanged);
  }

  @override
  void didUpdateWidget(EmptyConversationPage old) {
    super.didUpdateWidget(old);
    // Whether it opens at its top changed with what it stands for (the
    // Workshop's start state loading a saved session, or New session from a
    // saved empty one, UNC-333): it goes where a page built so opens, its top
    // (unless the footer has the focus) or its foot.
    if (old.opensAtTop == widget.opensAtTop) return;
    final top = widget.opensAtTop;
    _topWanted = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (top && (widget.header == null || _footerFocus.hasFocus)) return;
      final position = _scroll.position;
      final to = top ? position.maxScrollExtent : position.minScrollExtent;
      if ((_scroll.offset - to).abs() > 0.5) _scroll.jumpTo(to);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _footerFocus.dispose();
    super.dispose();
  }

  void _footerFocusChanged() {
    final has = _footerFocus.hasFocus;
    if (has && !_footerHadFocus) _showFooter();
    _footerHadFocus = has;
  }

  KeyEventResult _footerKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyUpEvent && (event.character?.isNotEmpty ?? false)) {
      _showFooter();
    }
    return KeyEventResult.ignored;
  }

  /// With [EmptyConversationPage.opensAtTop], after this frame, the page at
  /// its foot (the start of this reversed scroll), the footer whole in view,
  /// so that nothing is typed into a box out of view.
  void _showFooter() {
    if (!widget.opensAtTop) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final foot = _scroll.position.minScrollExtent;
        if ((_scroll.offset - foot).abs() > 0.5) _scroll.jumpTo(foot);
      })
      ..ensureVisualUpdate();
  }

  /// The page was laid out: a keyboard that opened for the footer shows the
  /// footer; when [_topWanted], the page is taken to its top (the end of this
  /// reversed scroll).
  bool _laidOut(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final old = _viewport;
    final now = notification.metrics.viewportDimension;
    _viewport = now;
    if (old != null && now < old && _footerFocus.hasFocus) _showFooter();
    if (!_topWanted) return false;
    _topWanted = false;
    if (widget.header == null || _footerFocus.hasFocus) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final top = _scroll.position.maxScrollExtent;
      if ((_scroll.offset - top).abs() > 0.5) _scroll.jumpTo(top);
    });
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final widget = this.widget;
    if (widget.opensAtTop) {
      final width = MediaQuery.sizeOf(context).width;
      if (_width != width) _topWanted = true;
      _width = width;
    }
    // The room the conversation's list keeps, with its padding.
    final least = widget.room + 2 * AppSpacing.md;
    final header = widget.header;
    final onePage = widget.onePage;
    final placeholder = widget.placeholder;
    // Clear of a side system bar or cutout, as the conversation's list is
    // (`_clearOfSides`), so what stands in for it centres under the title and
    // the message box; the footer's own SafeArea doesn't add it again (XC-46).
    return SafeArea(
      top: false,
      bottom: false,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _laidOut,
        child: CustomScrollView(
          controller: _scroll,
          // From the foot up, so what is above knows the footer's height.
          reverse: true,
          slivers: [
            SliverToBoxAdapter(
              child: Focus(
                focusNode: _footerFocus,
                onKeyEvent: _footerKeyEvent,
                child: widget.footer,
              ),
            ),
            SliverLayoutBuilder(
              builder: (context, constraints) {
                final left =
                    constraints.viewportMainAxisExtent -
                    constraints.precedingScrollExtent;
                return SliverToBoxAdapter(
                  child: header != null
                      ? _HeaderAbove(
                          height: left,
                          least: onePage ? double.infinity : least,
                          header: header,
                          body: LayoutBuilder(
                            builder: (_, constraints) => placeholder(
                              constraints.hasBoundedHeight ? null : least,
                            ),
                          ),
                        )
                      : !onePage && left >= least
                      ? SizedBox(height: left, child: placeholder(null))
                      : placeholder(least),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// [header] at its own height and the body below it, which fills what
/// [height] leaves while that is at least [least], else is as tall as it
/// needs: a body with a bounded height fills it.
class _HeaderAbove extends MultiChildRenderObjectWidget {
  _HeaderAbove({
    required this.height,
    required this.least,
    required Widget header,
    required Widget body,
  }) : super(children: [header, body]);

  final double height;
  final double least;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeaderAbove(height, least);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeaderAbove renderObject,
  ) => renderObject
    ..height = height
    ..least = least;
}

class _HeaderAboveData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeaderAbove extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeaderAboveData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeaderAboveData> {
  _RenderHeaderAbove(this._height, this._least);

  double _height;
  set height(double value) {
    if (value == _height) return;
    _height = value;
    markNeedsLayout();
  }

  double _least;
  set least(double value) {
    if (value == _least) return;
    _least = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeaderAboveData) {
      child.parentData = _HeaderAboveData();
    }
  }

  @override
  void performLayout() {
    final header = firstChild!;
    final body = childAfter(header)!;
    final width = constraints.maxWidth;
    header.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
    final left = _height - header.size.height;
    body.layout(
      left >= _least
          ? BoxConstraints.tightFor(width: width, height: left)
          : BoxConstraints.tightFor(width: width),
      parentUsesSize: true,
    );
    (body.parentData! as _HeaderAboveData).offset = Offset(
      0,
      header.size.height,
    );
    size = constraints.constrain(
      Size(width, header.size.height + body.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
