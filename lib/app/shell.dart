import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/nav/nav_config_provider.dart';
import '../services/notification/notification_service.dart';
import '../ui/app_icons.dart';
import '../ui/tokens.dart';
import 'nav_bar_capacity.dart';
import 'nav_rail_button.dart';
import 'nav_registry.dart';
import 'privacy_notice.dart';

/// Layout breakpoint: at or below this width the shell uses the bottom nav bar;
/// above it, a side rail.
const double kShellCompactBreakpoint = 600;

/// The narrow bottom nav bar's height at the default text size, without the
/// bottom safe-area inset. The shell lays the bar out at
/// [NavBarMetrics.narrowBarHeight], which grows with larger text, and a
/// bottom sheet reads the bar's height from [bottomNavBarHeightOf].
const double kShellBottomNavHeight = 76;

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  StatefulNavigationShell get navigationShell => widget.navigationShell;
  bool _branchHandlesBack = false;

  /// The tool page open over the Tools hub, remembered while another tab is
  /// shown: the hidden Tools branch keeps that page.
  String? _hubToolId;

  /// The page over the hub continued as its tool's tab (pinned, a link, or
  /// that tool's bar button), so the tab is its one copy: the hidden Tools
  /// branch is closed and reopens on the hub.
  bool _hubPageMoved = false;

  /// Tools taken off the bar whose tab is closed once hidden, so no old copy
  /// comes back when the tool is opened again.
  final _closedTabs = <String>{};

  /// The tools the bar shows as buttons of their own, as last laid out.
  List<String> _barToolIds = const [];

  /// The user's bar ([NavConfig.visible]) as last built. Pinning and unpinning
  /// change it; a turned phone or a resized window only changes how many of
  /// its tools fit.
  List<String> _pinnedIds = const [];

  /// The branch shown at the last build.
  String? _shownId;

  /// Buddy ▸ Settings… and ⌘, in the macOS app menu (AppDelegate.swift).
  static const _menuChannel = MethodChannel('app/menu');

  /// The shell that answers [_menuChannel]. A restart's new shell sets its own
  /// before the old one is disposed.
  static _AppShellState? _menuShell;

  /// The menu's Settings… presses the bar's Settings button, and only while
  /// that button can be pressed: a page or dialog over the shell stays where
  /// it is, as switching branches would drop it without asking (an editor's
  /// unsaved changes, a running backup).
  Future<void> _onMenu(MethodCall call) async {
    if (call.method != 'openSettings' || !mounted) return;
    if (ModalRoute.isCurrentOf(context) != true) return;
    _goStable(navIndexOf('settings'));
  }

  void _goStable(int stableIndex) {
    final id = navIdOfIndex(stableIndex);
    // The bar button of the tool whose page is open over the hub continues
    // that page as its tab, as a link does.
    if (id != null && id == _hubToolId && !_hubPageMoved) {
      _continueAsTab(id);
      return;
    }
    navigationShell.goBranch(
      stableIndex,
      // Re-tapping the already-selected branch resets it to its root. Tools
      // also reopens on the hub once its page continued as its tool's tab.
      initialLocation:
          stableIndex == navigationShell.currentIndex ||
          (id == 'tools' && _hubPageMoved),
    );
  }

  /// The page open over the hub continues as [id]'s tab.
  void _continueAsTab(String id) {
    setState(() {
      _hubToolId = null;
      _hubPageMoved = true;
    });
    navigationShell.goBranch(navIndexOf(id));
  }

  /// A tool page open over the hub whose tool was pinned, or that a link
  /// opened while the tool is on the bar, continues as that tool's tab. A bar
  /// that only gained room (a turned phone, a wider window) leaves it a page.
  void _moveHubToolToTab(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final shell = widget.navigationShell;
      if (navIdOfIndex(shell.currentIndex) != 'tools' ||
          _hubToolId != id ||
          _hubPageMoved ||
          !_barToolIds.contains(id) ||
          // A page pushed over the whole shell stays where the user is.
          shell.shellRouteContext.routeMatchList.matches.last
              is! ShellRouteMatch) {
        return;
      }
      _continueAsTab(id);
    });
  }

  /// Follows the Tools page and the bar through this build, and returns the
  /// branches to close while hidden.
  Set<int> _trackBranches({
    required String? currentId,
    required List<String> pinned,
    required List<String> shownTools,
  }) {
    final pinsChanged = !listEquals(pinned, _pinnedIds);
    if (pinsChanged) {
      for (final id in _pinnedIds) {
        if (!pinned.contains(id)) _closedTabs.add(id);
      }
    }
    if (currentId != _shownId) {
      // Shown again after it was hidden: a closed branch has started afresh.
      if (currentId == 'tools') _hubPageMoved = false;
      _closedTabs.remove(currentId);
    }
    if (currentId == 'tools' && !_hubPageMoved) {
      final id = _hubToolIdIn(
        navigationShell.shellRouteContext.routeMatchList.matches,
      );
      final opened = id != _hubToolId;
      _hubToolId = id;
      if (id != null &&
          shownTools.contains(id) &&
          (opened || (pinsChanged && !_barToolIds.contains(id)))) {
        _moveHubToolToTab(id);
      }
    } else if (_hubToolId case final id? when currentId != 'tools') {
      // Pinned while another tab is shown, or that tool's tab is shown now.
      if (currentId == id ||
          (pinsChanged &&
              shownTools.contains(id) &&
              !_barToolIds.contains(id))) {
        _hubToolId = null;
        _hubPageMoved = true;
      }
    }
    _pinnedIds = pinned;
    _barToolIds = shownTools;
    _shownId = currentId;
    return {
      for (final id in _closedTabs) navIndexOf(id),
      // The page over the hub is its tool's one copy.
      if (_hubToolId case final id?) navIndexOf(id),
      if (_hubPageMoved) navIndexOf('tools'),
    }..remove(navigationShell.currentIndex);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showPrivacyNoticeIfNeeded(context, ref);
    });
    _menuShell = this;
    _menuChannel.setMethodCallHandler(_onMenu);
  }

  @override
  void dispose() {
    if (identical(_menuShell, this)) {
      _menuShell = null;
      _menuChannel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    final navConfig = ref.watch(navConfigProvider);
    final media = MediaQuery.of(context);
    final width = media.size.width;
    final wide = width > kShellCompactBreakpoint;
    final currentId = navIdOfIndex(navigationShell.currentIndex);
    final savedNotices = ref.watch(
      notificationServiceProvider.select((notices) => notices.length),
    );

    // Split the user's visible list into the buttons that fit + the overflow.
    // Settings is pinned to the bar and must NEVER be pushed into overflow, so
    // it's reserved out of the cut and always appended last.
    //
    // Both layouts fit as many buttons as the available space allows (no fixed
    // cap). The WIDE side rail (a full-height vertical column) shows the most
    // squares that fit its height, each sized for the widest label among them.
    // On the NARROW bottom bar (a horizontal row) a button is as wide as the
    // widest label among the buttons the bar then shows, so the bar shows the
    // most buttons that still fit the width at that size. A taller window /
    // wider screen shows more icons; the rest spill into the Tools overflow
    // entry. This math is shared with the Navigation settings editor
    // (nav_bar_capacity.dart) so its bar preview can never drift from what
    // actually renders here.
    //
    // Wide rail: full window height minus the top+bottom safe-area insets
    // (status bar/notch, home indicator) and the column's vertical padding
    // (AppSpacing.sm top + bottom). Not the keyboard: the rail is planned on
    // the window without it and sits under it, as the bottom bar does, so a
    // keyboard never squeezes its squares below their labels.
    final railUsableHeight =
        media.size.height -
        media.padding.top -
        _railBottomInset(media) -
        AppSpacing.sm * 2;
    final visible = navConfig.visible;
    final hasSettings = visible.contains('settings');
    final layout = layoutNavBar(
      wide: wide,
      width: width,
      railHeight: railUsableHeight,
      visible: visible,
      // While the Tools page or a page opened from it shows, the bar keeps
      // Tools, lit, even when every tool fits (owner, 2026-11-10, REG-237.1).
      hasHiddenOverflow: navConfig.hidden.isNotEmpty || currentId == 'tools',
      labelSize: navLabelSizesOf(context, [...visible, 'tools']),
    );
    final slots = layout.slots;
    final needsOverflow = slots.needsOverflow;
    final shownTools = slots.shown;
    final closedBranches = _trackBranches(
      currentId: currentId,
      pinned: visible,
      shownTools: shownTools,
    );

    // The Tools entry lights up when the current branch is neither one of the
    // shown tool buttons nor Settings (i.e. a hidden/overflowed tool or the hub
    // itself is active) — Oracle #1: never mishighlight an off-bar branch.
    final onShownTool = currentId != null && shownTools.contains(currentId);
    final onSettings = currentId == 'settings';
    final toolsActive = !onShownTool && !onSettings;

    final items = <NavItem>[
      for (final id in shownTools)
        if (navDestinationOf(id) case final d?)
          NavItem(
            id: id,
            icon: d.icon,
            activeIcon: d.activeIcon,
            label: navLabelOf(l10n, d),
            selected: id == currentId,
            onTap: () => _goStable(navIndexOf(id)),
          ),
      if (needsOverflow)
        NavItem(
          id: 'tools',
          icon: AppIcons.navTools,
          activeIcon: AppIcons.navToolsSelected,
          label: l10n.navTools,
          selected: toolsActive,
          onTap: () {
            // If the Tools branch itself is the current branch, re-tap resets;
            // otherwise switch to it. The hub lists every tool.
            _goStable(navIndexOf('tools'));
          },
        ),
      if (hasSettings)
        if (navDestinationOf('settings') case final d?)
          NavItem(
            id: 'settings',
            icon: d.icon,
            activeIcon: d.activeIcon,
            label: navLabelOf(l10n, d),
            selected: currentId == 'settings',
            onTap: () => _goStable(navIndexOf('settings')),
            // While any notice is saved, on every tab, the Settings button
            // shows the app's dot and is heard as "Settings, 3 alerts"; the
            // list leaves out a notice whose Undo window is open (owner,
            // 2026-11-14, SET-37 B).
            alerts: savedNotices == 0
                ? null
                : l10n.settingsNotificationsCount(savedNotices),
          ),
    ];

    // The hub pushes an off-bar tool in its own branch and switches to the tab
    // of a tool on the bar. Expose the shell + the bar's tools to it.
    return NotificationListener<NavigationNotification>(
      onNotification: (notification) {
        if (_branchHandlesBack != notification.canHandlePop) {
          setState(() => _branchHandlesBack = notification.canHandlePop);
        }
        return false;
      },
      child: PopScope<Object?>(
        // Register the visible branch's Back ownership with the root route,
        // so its own notification cannot erase it after a dialog/page closes.
        canPop: !_branchHandlesBack,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final navigator = navigationShell
              .route
              .branches[navigationShell.currentIndex]
              .navigatorKey
              .currentState;
          navigator?.maybePop();
        },
        child: _ShellScope(
          navigationShell: navigationShell,
          barToolIds: shownTools,
          closedBranches: closedBranches,
          child: wide
              ? _WideScaffold(items: items, layout: layout)
              : _NarrowScaffold(items: items, layout: layout),
        ),
      ),
    );
  }
}

/// The hub tool whose page is open over the Tools hub in [matches], if any.
String? _hubToolIdIn(List<RouteMatchBase> matches) {
  for (final match in matches.reversed) {
    final id = match is ShellRouteMatch
        ? _hubToolIdIn(match.matches)
        : hubToolIdOf(match.matchedLocation);
    if (id != null) return id;
  }
  return null;
}

/// Exposes the [StatefulNavigationShell] + the tools on the bar to descendants
/// (the Tools hub), so a tile can push its tool or switch to its tab, and the
/// branches [ShellBranchStack] closes while they are hidden.
class _ShellScope extends InheritedWidget {
  const _ShellScope({
    required this.navigationShell,
    required this.barToolIds,
    required this.closedBranches,
    required super.child,
  });

  final StatefulNavigationShell navigationShell;
  final List<String> barToolIds;
  final Set<int> closedBranches;

  static _ShellScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ShellScope>();

  @override
  bool updateShouldNotify(_ShellScope old) =>
      !identical(navigationShell, old.navigationShell) ||
      !listEquals(barToolIds, old.barToolIds) ||
      !setEquals(closedBranches, old.closedBranches);
}

/// Read the shell + the tools shown as bar buttons (used by the Tools hub).
({StatefulNavigationShell shell, List<String> barToolIds})? shellNavOf(
  BuildContext context,
) {
  final scope = _ShellScope.of(context);
  if (scope == null) return null;
  return (shell: scope.navigationShell, barToolIds: scope.barToolIds);
}

/// Only a branch's root route owns the tab fallback: Back at a tab root other
/// than Chat returns to Chat. Pages above it (a tool opened from Tools, which
/// pops back to the hub) and local history (drawers and pickers) get the
/// first chance to handle Back.
class ShellBranchBackScope extends StatelessWidget {
  const ShellBranchBackScope({
    super.key,
    required this.id,
    required this.child,
  });

  final String id;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final hasLocalHistory = route?.willHandlePopInternally ?? false;
    return PopScope<Object?>(
      canPop: !hasLocalHistory && id == 'chat',
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // A history entry may arrive before the PopScope rebuilds. Removing
        // it directly cannot pop the root or bypass a pushed editor's guard.
        if (route?.willHandlePopInternally ?? false) {
          Navigator.of(context).pop();
          return;
        }
        final shell = shellNavOf(context)?.shell;
        if (shell == null || navIdOfIndex(shell.currentIndex) != id) return;
        shell.goBranch(navIndexOf('chat'));
      },
      child: ShellPageOverlay(child: child),
    );
  }
}

/// A tool page's own [Overlay], over the whole page, under a system bar at
/// either side too: the page itself is told the window's padding and keeps
/// clear of the bar as before, its background (dimmed with it under a drawer
/// or sheet) filling the strip under the bar, while what floats over the
/// page in this overlay (an options dropdown, a tooltip, a dropdown's list)
/// is told there are no side bars. An [OverlayPortal]'s child takes its
/// padding from its overlay, not from where its button sits, so this is
/// where a dropdown stops pulling its rows and its scrollbar in from a bar it
/// isn't beside (owner, 2026-11-15, CHAT-37 line 1, CHAT-37.1 A). The
/// overlay itself ends where a side bar starts, so what it holds is still
/// kept clear of the bar, which covers it, and centres on the page you can
/// see. Beside the side rail the bar can only be at the far side (the shell
/// takes out the rail's); beside the bottom bar (a window narrower than
/// 600 px on a phone on its side) it may be at either side (owner,
/// 2026-11-16, CHAT-38 line 2, CHAT-38.2 A). With no side bar both are told
/// the same.
class ShellPageOverlay extends StatefulWidget {
  const ShellPageOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<ShellPageOverlay> createState() => _ShellPageOverlayState();
}

class _ShellPageOverlayState extends State<ShellPageOverlay> {
  late MediaQueryData _media;

  /// The side bars the overlay ends at; the page runs on under them.
  EdgeInsets _bars = EdgeInsets.zero;

  /// The page, laid out under the bars too.
  final _pageKey = GlobalKey();

  late final OverlayEntry _page = OverlayEntry(
    opaque: true,
    maintainState: true,
    builder: (_) => MediaQuery(
      data: _media,
      child: LayoutBuilder(
        builder: (context, box) => OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: box.maxWidth + _bars.horizontal,
          maxWidth: box.maxWidth + _bars.horizontal,
          child: Transform.translate(
            offset: Offset(-_bars.left, 0),
            child: KeyedSubtree(key: _pageKey, child: widget.child),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _page
      ..remove()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _media = MediaQuery.of(context);
    _page.markNeedsBuild();
    // Beside the rail the shell has already taken out the rail's side.
    _bars = EdgeInsets.only(
      left: _media.padding.left,
      right: _media.padding.right,
    );
    // The overlay ends where the bars start, so nothing it holds is drawn
    // under them; the page reaches on under them, unclipped, and still gets
    // the touches there (a drawer's scrim, a scroll; owner's check,
    // 2026-11-15).
    return _StripTouches(
      bars: _bars,
      page: _pageKey,
      child: Padding(
        padding: _bars,
        child: MediaQuery(
          data: _media.removePadding(removeLeft: true, removeRight: true),
          child: Overlay(clipBehavior: Clip.none, initialEntries: [_page]),
        ),
      ),
    );
  }
}

/// Sends a touch in a strip under a side bar, outside the inset overlay, to
/// the page, which runs on under the bar. Nothing the overlay holds is drawn
/// there, but what lies over the whole page (a picker's tap-outside layer)
/// takes the strip's touches first, as it did when the overlay ran on under
/// the bar (REG-267 line 14).
class _StripTouches extends SingleChildRenderObjectWidget {
  const _StripTouches({
    required this.bars,
    required this.page,
    required super.child,
  });

  final EdgeInsets bars;
  final GlobalKey page;

  @override
  _RenderStripTouches createRenderObject(BuildContext context) =>
      _RenderStripTouches(bars, page);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStripTouches renderObject,
  ) {
    renderObject
      ..bars = bars
      ..page = page;
  }
}

class _RenderStripTouches extends RenderProxyBox {
  _RenderStripTouches(this.bars, this.page);

  EdgeInsets bars;
  GlobalKey page;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final target = page.currentContext?.findRenderObject();
    final left = position.dx < bars.left;
    if ((left || position.dx >= size.width - bars.right) &&
        size.contains(position) &&
        target is RenderBox &&
        target.attached &&
        target.hasSize) {
      final barrier = _barrierBeside(position.dy, target, left: left);
      final hit = result.addWithPaintTransform(
        transform: (barrier ?? target).getTransformTo(this),
        position: position,
        hitTest: (result, position) {
          if (barrier == null) {
            return target.hitTest(result, position: position);
          }
          result.add(BoxHitTestEntry(barrier, position));
          return true;
        },
      );
      if (hit) result.add(BoxHitTestEntry(this, position));
      return hit;
    }
    return super.hitTest(result, position: position);
  }

  /// What the overlay holds in front at its edge beside a touch at [dy] in
  /// the strip ([left] or right), when it isn't [page]'s and is as large as
  /// the overlay: a layer over the whole page.
  RenderBox? _barrierBeside(double dy, RenderBox page, {required bool left}) {
    final overlay = bars.deflateSize(size);
    final edge = BoxHitTestResult();
    if (overlay.width < 1 ||
        !super.hitTest(
          edge,
          position: Offset(left ? bars.left : size.width - bars.right - 1, dy),
        )) {
      return null;
    }
    final front = edge.path.first.target;
    if (front is! RenderBox ||
        !front.hasSize ||
        (front.size.width - overlay.width).abs() > 0.5 ||
        (front.size.height - overlay.height).abs() > 0.5) {
      return null;
    }
    for (RenderObject? o = front; o != null && o != this; o = o.parent) {
      if (o == page) return null;
    }
    return front;
  }
}

/// A retained navigator may not emit a fresh navigation notification when it
/// becomes visible again. Replay its cached status, and stop hidden branches
/// from overwriting the engine's Back advertisement.
class BranchNavigationReporter extends StatefulWidget {
  const BranchNavigationReporter({
    super.key,
    required this.active,
    required this.child,
  });
  final bool active;
  final Widget child;

  @override
  State<BranchNavigationReporter> createState() =>
      _BranchNavigationReporterState();
}

class _BranchNavigationReporterState extends State<BranchNavigationReporter> {
  bool _canHandlePop = false;

  @override
  void didUpdateWidget(BranchNavigationReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) {
          NavigationNotification(canHandlePop: _canHandlePop).dispatch(context);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<NavigationNotification>(
        onNotification: (notification) {
          _canHandlePop = notification.canHandlePop;
          return !widget.active;
        },
        child: widget.child,
      );
}

/// The branch navigators, the current one shown. A hidden branch keeps its
/// pages, so a tab comes back as it was left, unless the shell closed it: the
/// tab of a tool taken off the bar or whose page is open over Tools, and the
/// Tools branch once its page continued as its tool's tab. A closed branch
/// starts afresh when it is shown again.
class ShellBranchStack extends StatelessWidget {
  const ShellBranchStack({
    super.key,
    required this.shell,
    required this.children,
  });

  final StatefulNavigationShell shell;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final closed = _ShellScope.of(context)?.closedBranches ?? const <int>{};
    final current = shell.currentIndex;
    return IndexedStack(
      index: current,
      children: [
        for (var i = 0; i < children.length; i++)
          if (i != current && closed.contains(i))
            const SizedBox.shrink()
          else
            BranchNavigationReporter(
              active: i == current,
              child: TickerMode(
                enabled: i == current,
                child: Offstage(offstage: i != current, child: children[i]),
              ),
            ),
      ],
    );
  }
}

/// The rail's bottom safe-area inset: the home indicator or gesture bar,
/// also while a keyboard covers it (when Flutter takes it out of
/// `padding`), so the rail is as it is without the keyboard.
double _railBottomInset(MediaQueryData media) =>
    math.max(media.padding.bottom, media.viewPadding.bottom);

class _WideScaffold extends StatelessWidget {
  const _WideScaffold({required this.items, required this.layout});
  final List<NavItem> items;
  final NavBarLayout layout;

  @override
  Widget build(BuildContext context) {
    final shell = _ShellScope.of(context)!.navigationShell;
    // Settings pins to the BOTTOM of the rail; everything else sits at the top
    // in order, with a flexible gap between.
    //
    // Partitioned by the stable [NavItem.id], never by the rendered label: the
    // label is localized, so comparing it to 'Settings' silently failed in every
    // non-English locale and let Settings stack with the top group.
    final top = [
      for (final it in items)
        if (it.id != 'settings') it,
    ];
    final settings = [
      for (final it in items)
        if (it.id == 'settings') it,
    ];
    final media = MediaQuery.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Scaffold(
      backgroundColor: context.appCanvas,
      // The rail keeps the window's height and sits under a keyboard, as the
      // bottom bar does; only the page beside it gives way to the keyboard,
      // as the Scaffold's own resize would.
      resizeToAvoidBottomInset: false,
      body: Row(
        children: [
          // The rail's grey runs the window's height, under the status and
          // gesture bars and across a side cutout, as the bottom bar's does;
          // only its buttons keep to the safe area (REG-247.15).
          ColoredBox(
            color: context.appSurface,
            child: SafeArea(
              right: false,
              minimum: EdgeInsets.only(bottom: _railBottomInset(media)),
              child: Container(
                width: layout.metrics.wideBarWidth,
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: IntrinsicHeight(
                          child: Column(
                            children: [
                              for (final it in top)
                                NavRailButton(
                                  item: it,
                                  size: layout.buttonSize,
                                ),
                              const Spacer(),
                              for (final it in settings)
                                NavRailButton(
                                  item: it,
                                  size: layout.buttonSize,
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          VerticalDivider(thickness: 1, width: 1, color: context.appHairline),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
              child: MediaQuery(
                data: media
                    .removePadding(removeLeft: true)
                    .removeViewInsets(removeBottom: true)
                    // The page's start edge is beside the rail, away from
                    // the screen's edge and its back-gesture zone: History's
                    // edge drag opens the drawer there, while a swipe from
                    // the screen's edge, over the rail, still goes back
                    // (owner, 2026-11-11, APP-19.8).
                    .copyWith(
                      systemGestureInsets: media.systemGestureInsets.copyWith(
                        left: rtl ? null : 0,
                        right: rtl ? 0 : null,
                      ),
                    ),
                child: shell,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Marks the subtree that is rendered ABOVE the shell's bottom nav bar.
///
/// Only [_NarrowScaffold] installs this, and only around its body — so it is
/// present on a branch screen that sits above the bar, and ABSENT on anything
/// pushed over the shell (every settings sub-screen), where the bar is covered.
///
/// Modal sheets use it to decide whether the bar is really on screen: assuming
/// it always is made every sheet shorter than asked for on those screens.
class BottomNavBarScope extends InheritedWidget {
  const BottomNavBarScope({
    required this.height,
    required super.child,
    super.key,
  });

  final double height;

  @override
  bool updateShouldNotify(BottomNavBarScope oldWidget) =>
      oldWidget.height != height;
}

/// Height the shell's bottom nav bar occupies at [context], or 0 when no bar is
/// on screen (a wide layout's side rail, or a pushed sub-screen).
double bottomNavBarHeightOf(BuildContext context) {
  final scope = context.dependOnInheritedWidgetOfExactType<BottomNavBarScope>();
  if (scope == null) return 0;
  return scope.height + MediaQuery.of(context).viewPadding.bottom;
}

class _NarrowScaffold extends StatelessWidget {
  const _NarrowScaffold({required this.items, required this.layout});
  final List<NavItem> items;
  final NavBarLayout layout;

  @override
  Widget build(BuildContext context) {
    final shell = _ShellScope.of(context)!.navigationShell;
    return Scaffold(
      backgroundColor: context.appCanvas,
      // Scoped to the BODY only: a screen pushed over the shell is not a
      // descendant, so it correctly reports no bar.
      body: BottomNavBarScope(
        height: layout.metrics.narrowBarHeight,
        child: shell,
      ),
      bottomNavigationBar: Container(
        color: context.appSurface,
        child: SafeArea(
          top: false,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: context.appHairline, width: 1),
              ),
            ),
            child: SizedBox(
              height: layout.metrics.narrowBarHeight,
              child: Row(
                children: [
                  for (final it in items)
                    Expanded(
                      child: NavRailButton(item: it, size: layout.buttonSize),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
