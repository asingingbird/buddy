import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reorderable_grid/reorderable_grid.dart';

import '../../app/nav_bar_capacity.dart';
import '../../app/nav_rail_button.dart';
import '../../app/nav_registry.dart';
import '../../app/shell.dart' show kShellCompactBreakpoint;
import '../../l10n/app_localizations.dart';
import '../../services/nav/nav_config_provider.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/reorderable_grid_items.dart';
import '../../ui/widgets/reorderable_item_spacing.dart';
import '../../ui/widgets/top_bar.dart';
import '../tools/tool_tile.dart';
import '../tools/tools_hub_screen.dart' show ToolsHubScreen;

/// Edits WHICH destinations sit in the nav bar and in WHAT ORDER.
///
/// The screen is a live picture of the bar itself: the real nav bar renders in
/// its real position (left rail on a wide window, bottom bar on a narrow one,
/// same breakpoint as [Shell]) using the SAME [NavRailButton] the shell uses, so
/// the two can never drift. It just doesn't navigate on tap.
///
/// A tool is in exactly ONE place — on the bar, in the list that heads the page
/// of tools in the bar list the bar has no room for (the shell shows them under
/// Tools), or in the grid of off-bar tools.
/// Moving between them animates: the icon flies from source to destination,
/// shrinking on the way onto the bar and growing on the way back to the grid.
class NavigationSettingsScreen extends ConsumerStatefulWidget {
  const NavigationSettingsScreen({super.key});

  @override
  ConsumerState<NavigationSettingsScreen> createState() =>
      _NavigationSettingsScreenState();
}

class _NavigationSettingsScreenState
    extends ConsumerState<NavigationSettingsScreen>
    with SingleTickerProviderStateMixin {
  /// Keys on the bar slots, the tiles of tools the bar has no room for and the
  /// grid tiles, so a flight can measure the exact source and destination
  /// rects.
  final _barKeys = <String, GlobalKey>{};
  final _noRoomKeys = <String, GlobalKey>{};
  final _gridKeys = <String, GlobalKey>{};
  final _toolsIconKey = GlobalKey();

  /// Built in [initState], NOT via `late final`: a lazily-created controller
  /// would be constructed BY `dispose()` on a screen where no flight ever ran,
  /// and creating a ticker during teardown throws "Looking up a deactivated
  /// widget's ancestor".
  late final AnimationController _flight;

  @override
  void initState() {
    super.initState();
    _flight = AnimationController(
      duration: const Duration(milliseconds: 340),
      vsync: this,
    );
  }

  OverlayEntry? _entry;

  /// The icon sizes the flight interpolates BETWEEN — matching the real widgets
  /// at each end (`ToolTile` draws 30px, `NavRailButton` 24px). Deliberately not
  /// the box sizes: scaling to a ~150px tile made the icon balloon and snap.
  static const double _gridIconSize = 30;
  static const double _barIconSize = 24;

  /// How far the flying icon swells past its endpoints at the midpoint of the
  /// flight, peaking at roughly TWICE the normal grid icon (30 → ~60). The
  /// earlier version scaled to the whole ~150px tile, which looked like a pop
  /// rather than a lift.
  static const double _flightPeakBump = _gridIconSize;

  /// The id currently in flight — hidden at both ends so the icon is never drawn
  /// twice, and never leaves a gap.
  String? _flying;

  /// Set while a flight is settling, to swallow rapid repeat taps rather than
  /// stacking overlays.
  bool _busy = false;

  /// A tool removed from the bar whose SLOT is still held open, so the buttons
  /// after it don't jump up the instant "−" is pressed. Cleared partway through
  /// the flight, at which point the placeholder collapses and the neighbours
  /// glide into place.
  String? _vacating;
  int _vacatingIndex = -1;

  GlobalKey _barKey(String id) => _barKeys.putIfAbsent(id, GlobalKey.new);
  GlobalKey _noRoomKey(String id) => _noRoomKeys.putIfAbsent(id, GlobalKey.new);
  GlobalKey _gridKey(String id) => _gridKeys.putIfAbsent(id, GlobalKey.new);

  /// The bar's current order, used to remember WHERE a removed button sat so its
  /// slot can be held open for the first half of the flight.
  List<String> _barOrder() => ref.read(navConfigProvider).visible;

  @override
  void dispose() {
    // Order matters: drop the overlay before the controller it listens to.
    _removeEntry();
    _flight.dispose();
    super.dispose();
  }

  void _removeEntry() {
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
  }

  static Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// Flies [dest]'s icon between the grid and the bar, then commits the config
  /// change so the item lands in its real place.
  ///
  /// [toBar] adds (grid → bar, shrinking as it goes); otherwise it removes
  /// (bar → grid, growing). The flight is cosmetic: if either rect can't be
  /// measured the change is still applied, just without the animation.
  Future<void> _move(NavDestination dest, {required bool toBar}) async {
    if (_busy) return; // swallow rapid repeat taps rather than stacking flights
    _busy = true;
    try {
      await _fly(dest, toBar: toBar);
    } finally {
      // Whatever happened (a failed save puts the stored bar back), the next
      // + and − must work and no tile or slot may stay hidden.
      _flight.removeListener(_releaseVacatedSlot);
      _removeEntry();
      _vacating = null;
      _vacatingIndex = -1;
      _flying = null;
      if (mounted) setState(() {});
      _busy = false;
    }
  }

  Future<void> _fly(NavDestination dest, {required bool toBar}) async {
    final ctrl = ref.read(navConfigProvider.notifier);
    final overlay = Overlay.of(context, rootOverlay: true);

    // A removal flies from the tool's bar button, or from its tile in the list
    // of tools the bar has no room for.
    final fromBar = toBar ? null : _rectOf(_barKey(dest.id));
    final from = toBar
        ? _rectOf(_gridKey(dest.id))
        : fromBar ?? _rectOf(_noRoomKey(dest.id));
    // The destination doesn't exist yet, so predict it: an add lands on its bar
    // slot — or on the Tools icon when the bar is already full — and a removal
    // lands where the grid will place it.
    final to = toBar
        ? (_rectOf(_barKey(dest.id)) ?? _rectOf(_toolsIconKey))
        : _rectOf(_gridKey(dest.id));

    if (from == null) {
      // Nothing to fly from (first build / off-screen): just commit.
      toBar ? await ctrl.show(dest.id) : await ctrl.hide(dest.id);
      return;
    }

    // Commit FIRST so the destination slot exists and can be measured, but keep
    // the icon hidden at both ends for the duration of the flight.
    //
    // For a REMOVAL from the bar, also hold the vacated bar slot open:
    // committing alone made every following button jump up the instant "−" was
    // pressed, before the icon had gone anywhere. The placeholder collapses
    // partway through the flight so the neighbours slide up WHILE the icon
    // travels. A tool the bar has no room for has no slot to hold.
    if (fromBar != null) {
      _vacatingIndex = _barOrder().indexOf(dest.id);
      _vacating = dest.id;
    }
    setState(() => _flying = dest.id);
    toBar ? await ctrl.show(dest.id) : await ctrl.hide(dest.id);
    if (!mounted) return;
    // Let the committed layout settle so the real destination rect is available.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final landing =
        (toBar
            ? (_rectOf(_barKey(dest.id)) ?? _rectOf(_toolsIconKey))
            : _rectOf(_gridKey(dest.id))) ??
        to;
    if (landing == null) return;

    _removeEntry();
    _entry = OverlayEntry(
      builder: (context) => AnimatedBuilder(
        animation: _flight,
        builder: (context, _) {
          final t = Curves.easeInOutCubic.transform(_flight.value);
          final rect = Rect.lerp(from, landing, t)!;
          // The icon arcs through a peak on the way: it grows past its endpoints
          // mid-flight, then settles. Scaling to the BOX (a ~150px grid tile)
          // made that peak enormous, so the peak is an explicit modest bump.
          final fromSize = toBar ? _gridIconSize : _barIconSize;
          final toSize = toBar ? _barIconSize : _gridIconSize;
          // sin² rather than sin: both are 0 at the ends and 1 at the midpoint,
          // but sin's slope at t=1 is -π, so the icon was still shrinking hard
          // at the instant it landed — it read as being tossed into place.
          // Squaring flattens the curve at both ends, so it eases in and SETTLES.
          final s = math.sin(t * math.pi);
          final arc = s * s;
          final size =
              fromSize + (toSize - fromSize) * t + _flightPeakBump * arc;
          return Positioned(
            left: rect.left,
            top: rect.top,
            width: rect.width,
            height: rect.height,
            child: IgnorePointer(
              child: Center(
                child: Icon(
                  dest.activeIcon,
                  size: size,
                  color: context.appAccent,
                ),
              ),
            ),
          );
        },
      ),
    );
    overlay.insert(_entry!);

    // Release the held-open slot a third of the way in, so the neighbours glide
    // up while the icon is still travelling rather than snapping on click.
    if (_vacating != null) {
      _flight.addListener(_releaseVacatedSlot);
    }
    await _flight.forward(from: 0);
  }

  void _releaseVacatedSlot() {
    if (_vacating == null || _flight.value < 0.33) return;
    _flight.removeListener(_releaseVacatedSlot);
    if (mounted) {
      setState(() {
        _vacating = null;
        _vacatingIndex = -1;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cfg = ref.watch(navConfigProvider);
    final media = MediaQuery.of(context);
    // The SAME breakpoint the shell uses, so the editor always mirrors the bar
    // the user actually has.
    final wide = media.size.width > kShellCompactBreakpoint;
    // Every destination's label, measured once: the bar preview lays itself
    // out with them, and each off-bar tool's add check needs its own.
    final labelSize = navLabelSizesOf(context, [
      for (final d in navRegistry) d.id,
    ]);

    // Off-bar tools: everything real that isn't on the bar. The hub id is
    // excluded — it's surfaced automatically as the overflow entry, never edited.
    final offBar = [
      for (final d in navRegistry)
        if (d.id != 'tools' && !cfg.visible.contains(d.id)) d,
    ];

    final bar = _EditorBar(
      wide: wide,
      // While a removal is in flight the vacated id is re-inserted at its old
      // position, so the slot stays open (as an empty placeholder) until the
      // flight is a third done — then the neighbours animate up.
      visible: _vacating == null
          ? cfg.visible
          : (() {
              final v = [...cfg.visible];
              final at = _vacatingIndex.clamp(0, v.length);
              v.insert(at, _vacating!);
              return v;
            })(),
      placeholderId: _vacating,
      // Anything off the bar means the Tools entry is present, exactly as the
      // shell decides it.
      hasOverflowEntry: offBar.isNotEmpty,
      flyingId: _flying,
      barKey: _barKey,
      toolsIconKey: _toolsIconKey,
      onRemove: (d) => _move(d, toBar: false),
      onReorder: (order) =>
          ref.read(navConfigProvider.notifier).setVisibleOrder(order),
      labelSize: labelSize,
    );

    // The height _EditorBar gives its rail: on a wide window the rail runs the
    // full height inside the SafeArea, beside an app bar over the tools only.
    // The bottom bar is planned by width alone.
    final railHeight =
        media.size.height -
        media.padding.top -
        media.padding.bottom -
        AppSpacing.sm * 2;

    // The tools in the bar list that the bar has no room for: the shell shows
    // them under Tools, so the page starts with them, each with "−" (owner,
    // 2026-11-10, SET-28). Planned as the preview's bar, from the saved list.
    final noRoom = [
      for (final id in layoutNavBar(
        wide: wide,
        width: media.size.width,
        railHeight: railHeight,
        visible: cfg.visible,
        hasHiddenOverflow: offBar.isNotEmpty,
        labelSize: labelSize,
      ).slots.overflowing)
        ?navDestinationOf(id),
    ];

    // Which off-bar tools would actually fit. Not "is the bar full?": the Tools
    // entry takes a slot itself, so adding the LAST hidden tool removes that
    // entry and frees its slot — a bar that looks full can still take one more.
    // And on the bottom bar a button is as wide as the widest label it shows,
    // so each tool is checked with its own label. See canAddOneMoreTool.
    final addable = {
      for (final d in offBar)
        if (canAddOneMoreTool(
          candidate: d.id,
          visible: cfg.visible,
          hiddenCount: offBar.length,
          wide: wide,
          width: media.size.width,
          railHeight: railHeight,
          labelSize: labelSize,
        ))
          d.id,
    };

    final grid = _OffBarGrid(
      noRoom: noRoom,
      tools: offBar,
      flyingId: _flying,
      noRoomKey: _noRoomKey,
      tileKey: _gridKey,
      addable: addable,
      nothingToRemove: !cfg.visible.any(
        (id) => navDestinationOf(id)?.removable ?? false,
      ),
      onRemove: (d) => _move(d, toBar: false),
      onAdd: (d) => _move(d, toBar: true),
    );

    // On a wide window the rail must run the FULL height, exactly as the shell's
    // does — so the app bar (and its back button) belongs over the TOOLS AREA
    // only. A full-width app bar would sit above the rail and cover the Chat
    // button at its top.
    if (wide) {
      return Scaffold(
        backgroundColor: context.appCanvas,
        body: SafeArea(
          child: Row(
            children: [
              bar,
              VerticalDivider(
                thickness: 1,
                width: 1,
                color: context.appHairline,
              ),
              // The tools side owns the title + back affordance, placed at the
              // END so it never overlaps the rail.
              Expanded(
                child: Scaffold(
                  backgroundColor: context.appCanvas,
                  appBar: AppBar(
                    backgroundColor: context.appCanvas,
                    centerTitle: true,
                    leading: const TopBarBackButton(),
                    leadingWidth: topBarLeadingWidth(1),
                    title: Text(l10n.settingsNavBar),
                  ),
                  body: grid,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.settingsNavBar),
      ),
      backgroundColor: context.appCanvas,
      // Narrow: the bar sits at the bottom, as the shell renders it, so the
      // app bar above the grid doesn't collide with it. The tools keep clear
      // of a side system bar or cutout, as the top bar; the bar keeps its
      // own, as the real bar (XC-53).
      body: Column(
        children: [
          Expanded(child: SafeArea(top: false, bottom: false, child: grid)),
          bar,
        ],
      ),
    );
  }
}

/// The real nav bar, rendered where the shell renders it, with a "−" badge on
/// each removable button. Not interactive as navigation — only the badge and the
/// drag act.
class _EditorBar extends StatelessWidget {
  const _EditorBar({
    required this.wide,
    required this.visible,
    required this.hasOverflowEntry,
    required this.flyingId,
    required this.barKey,
    required this.toolsIconKey,
    required this.onRemove,
    required this.onReorder,
    required this.labelSize,
    this.placeholderId,
  });

  final bool wide;
  final List<String> visible;
  final bool hasOverflowEntry;
  final String? flyingId;

  /// A slot held open for a button that has already been removed, so its
  /// neighbours don't jump before the flight animates them up. Rendered as an
  /// empty space of one slot.
  final String? placeholderId;
  final GlobalKey Function(String id) barKey;
  final GlobalKey toolsIconKey;
  final ValueChanged<NavDestination> onRemove;
  final ValueChanged<List<String>> onReorder;

  /// Every destination's label size, for [layoutNavBar].
  final Size Function(String id) labelSize;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // The SAME layout the shell uses (nav_bar_capacity.dart), so the
        // editor's bar always shows exactly what the real bar would show, at
        // the same button size.
        //
        // Measure the space THIS bar actually gets rather than the whole window:
        // on a wide window, the full height inside the editor's SafeArea, which
        // the "+" check measures too. Planning from the window height when an
        // app bar spanned it put more buttons on the rail than fit and
        // overflowed the Column on short windows (reproduced: 56px at
        // 1000x400).
        final media = MediaQuery.of(context);
        final railUsableHeight =
            (constraints.hasBoundedHeight
                ? constraints.maxHeight
                : media.size.height -
                      media.padding.top -
                      media.padding.bottom) -
            AppSpacing.sm * 2;
        final layout = layoutNavBar(
          wide: wide,
          width: media.size.width,
          railHeight: railUsableHeight,
          visible: visible,
          hasHiddenOverflow: hasOverflowEntry,
          labelSize: labelSize,
        );
        final metrics = layout.metrics;
        final buttonSize = layout.buttonSize;
        // One button's footprint along the bar, the same figure the layout
        // uses, so a reorder grid cell is exactly one slot.
        final slotExtent = layout.slotExtent;
        final hasSettings = visible.contains('settings');
        final slots = layout.slots;
        final shown = slots.shown;

        // Only the non-pinned tools take part in reordering. Chat is a fixed
        // first anchor and Settings a fixed last one, so they sit OUTSIDE the
        // reorderable area — that way nothing can be dropped before/after them
        // and they can't be dragged themselves.
        final movable = [
          for (final id in shown)
            if (!_isPinned(id)) id,
        ];
        final leading = [
          for (final id in shown)
            if (_isPinned(id)) id,
        ];

        Widget slotFor(String id, {required int index}) {
          final d = navDestinationOf(id);
          if (d == null) return const SizedBox.shrink();
          // A held-open slot for an already-removed button: occupy exactly one
          // slot but draw nothing, so the neighbours stay put until the flight
          // releases it and they animate up.
          if (id == placeholderId) {
            return SizedBox(
              key: const ValueKey('bar_placeholder'),
              width: slotExtent,
              height: slotExtent,
            );
          }
          return _BarSlot(
            key: ValueKey('bar_$id'),
            slotKey: barKey(id),
            dest: d,
            hidden: flyingId == id,
            onRemove: d.removable ? () => onRemove(d) : null,
            size: buttonSize,
          );
        }

        /// Elevated rounded feedback while dragging — the same treatment the
        /// weather country cards and the speaker pills use.
        Widget proxy(
          Widget child,
          int index,
          Animation<double> animation,
        ) => ReorderableItemSpacing.withoutSpacing(
          child: AnimatedBuilder(
            animation: animation,
            builder: (context, _) {
              final t = Curves.easeInOut.transform(animation.value);
              // Match the button's own selected look — its accent-tinted rounded
              // box, at the bar's button size — so dragging highlights exactly
              // what tapping does, instead of an unrelated bordered box.
              return Center(
                child: Material(
                  color: context.appAccent.withValues(alpha: 0.12 * t),
                  elevation: 6 * t,
                  borderRadius: BorderRadius.circular(kNavButtonRadius),
                  child: SizedBox.fromSize(size: buttonSize, child: child),
                ),
              );
            },
            child: child,
          ),
        );

        void reorder(int oldIndex, int newIndex) {
          if (oldIndex == newIndex) return;
          final next = [...movable];
          final moved = next.removeAt(oldIndex);
          next.insert(newIndex, moved);
          // Rebuild the full visible order: pinned anchors keep their places,
          // the movable ids take their new relative order.
          final order = [
            for (final id in visible)
              if (_isPinned(id)) id,
          ];
          // chat first, then the reordered tools, then settings last — matching
          // what _reconcile enforces anyway.
          final result = <String>[
            if (order.contains('chat')) 'chat',
            ...next,
            for (final id in visible)
              if (!_isPinned(id) && !next.contains(id)) id,
            if (order.contains('settings')) 'settings',
          ];
          onReorder(result);
        }

        // A reorderable grid (not a hand-rolled Draggable/DragTarget pair): it
        // opens a gap and animates the neighbours as you drag, then settles.
        // The hand-rolled version only swapped on release, so the dragged icon
        // just covered its neighbour until the mouse came up. ReorderableGrid,
        // not ReorderableGridView: the view's screen-reader moves passed
        // `index + 2` and the item count to this final-index [reorder], so
        // "Move right/down" jumped two places and "Move to the end" threw.
        //
        // Built as a function of the slot size because the narrow bar divides its
        // full width evenly, so a cell there is wider than the 64px rail slot.
        Widget reorderableOf(double extent) => ReorderableGrid(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          scrollDirection: wide ? Axis.vertical : Axis.horizontal,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            // A single line either way: a column in the rail, a row in the bar.
            crossAxisCount: 1,
            mainAxisExtent: extent,
          ),
          proxyDecorator: proxy,
          onReorder: reorder,
          itemCount: movable.length,
          // The whole button is the drag handle — wrapping in a
          // ReorderableGridDragStartListener is what actually starts the drag
          // (the grid does not attach a recogniser to plain children). One
          // screen-reader stop per slot, as before: the button's name, its
          // "−" and the moves.
          itemBuilder: (context, i) => ReorderableGridDragStartListener(
            key: ValueKey('drag_${movable[i]}'),
            index: i,
            child: MergeSemantics(
              child: Semantics(
                customSemanticsActions: movable[i] == placeholderId
                    ? null
                    : reorderableGridMoveActions(
                        context,
                        index: i,
                        count: movable.length,
                        onReorder: reorder,
                        horizontal: !wide,
                      ),
                child: slotFor(movable[i], index: i),
              ),
            ),
          ),
        );

        final tail = <Widget>[
          if (slots.needsOverflow)
            if (navDestinationOf('tools') case final t?)
              _BarSlot(
                key: const ValueKey('bar_tools'),
                slotKey: toolsIconKey,
                dest: t,
                hidden: false,
                onRemove: null,
                size: buttonSize,
              ),
        ];
        final settingsButtons = [
          if (hasSettings)
            if (navDestinationOf('settings') case final s?)
              _BarSlot(
                key: const ValueKey('bar_settings'),
                slotKey: barKey(s.id),
                dest: s,
                hidden: false,
                onRemove: null,
                size: buttonSize,
              ),
        ];

        if (wide) {
          return Container(
            width: metrics.wideBarWidth,
            color: context.appSurface,
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Column(
              children: [
                for (final id in leading)
                  if (id != 'settings') slotFor(id, index: -1),
                // Give the grid EXACTLY the height of the slots it holds. A
                // `Flexible` + `shrinkWrap` grid reported a smaller height than
                // it actually laid out when vertical space was tight, so the
                // Tools button was drawn on top of the last tool.
                SizedBox(
                  height: movable.length * slotExtent,
                  child: reorderableOf(slotExtent),
                ),
                ...tail,
                const Spacer(),
                ...settingsButtons,
              ],
            ),
          );
        }
        return Container(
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
                height: metrics.narrowBarHeight,
                child: LayoutBuilder(
                  builder: (context, box) {
                    // The real bottom bar divides its full width EVENLY between
                    // every button (each is Expanded). Reproduce that exact slot
                    // width and give it to the reorderable grid too — mixing
                    // Expanded buttons with fixed 64px grid cells made the tools
                    // narrower than Chat/Tools/Settings.
                    final count =
                        leading.where((id) => id != 'settings').length +
                        movable.length +
                        tail.length +
                        settingsButtons.length;
                    final slot = count == 0 ? slotExtent : box.maxWidth / count;
                    return Row(
                      children: [
                        for (final id in leading)
                          if (id != 'settings')
                            SizedBox(
                              width: slot,
                              child: slotFor(id, index: -1),
                            ),
                        SizedBox(
                          width: movable.length * slot,
                          child: reorderableOf(slot),
                        ),
                        for (final w in tail) SizedBox(width: slot, child: w),
                        for (final w in settingsButtons)
                          SizedBox(width: slot, child: w),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static bool _isPinned(String id) => navDestinationOf(id)?.pinned ?? false;
}

/// One button on the editor's bar: the real [NavRailButton] render plus a "−"
/// badge when the destination may be removed.
///
/// Dragging is NOT handled here — the enclosing [ReorderableGrid] owns it,
/// so the neighbours animate out of the way instead of being covered until
/// release.
class _BarSlot extends StatelessWidget {
  const _BarSlot({
    super.key,
    required this.slotKey,
    required this.dest,
    required this.hidden,
    required this.onRemove,
    required this.size,
  });

  final GlobalKey slotKey;
  final NavDestination dest;

  /// True while this icon is mid-flight, so it isn't drawn twice.
  final bool hidden;
  final VoidCallback? onRemove;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Same render as the live bar; `onTap: null` makes it non-navigating.
    final button = NavRailButton(
      size: size,
      item: NavItem(
        id: dest.id,
        icon: dest.icon,
        activeIcon: dest.activeIcon,
        label: navLabelOf(l10n, dest),
        selected: false,
      ),
    );

    Widget slot = button;

    if (onRemove != null) {
      // The badge's centre sits as far right of the icon's as on the rail,
      // where it is inset from the corner of a slot the rail's width
      // (the square plus the rail's cross padding each side), at every bar
      // width: from the corner of a bottom-bar slot, a share of the bar's
      // width, it drifted away from its icon on a wide bar (owner,
      // 2026-11-11, SET-33.10). Its height above the icon stays the inset.
      final square = math.max(size.width, size.height);
      final offset =
          square / 2 + kNavBarCrossPadding - AppSpacing.xs - _Badge.size / 2;
      slot = LayoutBuilder(
        builder: (context, box) => Stack(
          clipBehavior: Clip.none,
          children: [
            button,
            Positioned(
              top: math.max(
                0,
                AppSpacing.xs + (_Badge.size - _Badge.target) / 2,
              ),
              left: (box.maxWidth / 2 + offset - _Badge.target / 2).clamp(
                0,
                box.maxWidth - _Badge.target,
              ),
              child: Semantics(
                label: l10n.navigationRemoveTool(navLabelOf(l10n, dest)),
                button: true,
                onTap: onRemove,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: onRemove,
                  child: const SizedBox.square(dimension: _Badge.target),
                ),
              ),
            ),
            Positioned(
              top: AppSpacing.xs,
              left: box.maxWidth / 2 + offset - _Badge.size / 2,
              child: ExcludeSemantics(
                child: _Badge(icon: AppIcons.navTakeOffBar, onTap: onRemove!),
              ),
            ),
          ],
        ),
      );
    }

    // Hide the WHOLE slot — button AND its "−" badge — while this icon is in
    // flight. Fading only the button left the badge sitting on an empty slot, so
    // the remove affordance appeared before the icon had arrived.
    return KeyedSubtree(
      key: slotKey,
      child: Opacity(opacity: hidden ? 0 : 1, child: slot),
    );
  }
}

/// The page beside or above the bar: the tools in the bar list that the bar has
/// no room for, each with a "−" badge that takes it off the bar, then the tools
/// that are NOT on the bar, each with a "+" badge that moves it onto the bar.
/// Both are the same rounded-square tiles the Tools hub uses.
class _OffBarGrid extends StatelessWidget {
  const _OffBarGrid({
    required this.noRoom,
    required this.tools,
    required this.addable,
    required this.nothingToRemove,
    required this.flyingId,
    required this.noRoomKey,
    required this.tileKey,
    required this.onRemove,
    required this.onAdd,
  });

  /// The tools in the bar list that the bar has no room for, which the shell
  /// shows under Tools.
  final List<NavDestination> noRoom;

  /// The tools that are not in the bar list.
  final List<NavDestination> tools;
  final String? flyingId;
  final GlobalKey Function(String id) noRoomKey;
  final GlobalKey Function(String id) tileKey;

  /// The ids of the tools the bar has room for. Any other tool's "+" is greyed
  /// rather than silently adding a tool that would land in the Tools overflow;
  /// a long name can need room a short one doesn't, more so at large text.
  final Set<String> addable;

  /// The bar holds only what can't be taken off (Chat, Tools and Settings),
  /// so "remove a tool" would point at nothing: with no + offered, the
  /// heading and a greyed +'s message say the bar has room only for those at
  /// this text size (owner, 2026-11-11, SET-33.14).
  final bool nothingToRemove;
  final ValueChanged<NavDestination> onRemove;
  final ValueChanged<NavDestination> onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hintStyle = AppTypography.micro(
      context,
    ).copyWith(color: context.appSecondaryText);
    return LayoutBuilder(
      builder: (context, constraints) {
        // One tile size for both lists, so a tool keeps its size when it moves.
        final m = ToolsHubScreen.gridMetricsFor(
          constraints.maxWidth,
          pad: AppSpacing.lg,
          minimumTileEdge: ToolTile.minimumEdgeFor(
            context,
            [...noRoom, ...tools].map((d) => navLabelOf(l10n, d)),
          ),
        );
        Widget tile(NavDestination d, GlobalKey key, Widget child) => SizedBox(
          width: m.tileEdge,
          height: m.tileEdge,
          child: KeyedSubtree(
            key: key,
            child: Opacity(opacity: flyingId == d.id ? 0 : 1, child: child),
          ),
        );
        Widget tiles(List<Widget> children) => Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.md,
          children: children,
        );
        return ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (noRoom.isNotEmpty) ...[
              Text(l10n.navSettingsNoRoomHint, style: hintStyle),
              const SizedBox(height: AppSpacing.md),
              tiles([
                for (final d in noRoom)
                  tile(
                    d,
                    noRoomKey(d.id),
                    Semantics(
                      label: l10n.navigationRemoveTool(navLabelOf(l10n, d)),
                      button: true,
                      child: ToolTile(
                        dest: d,
                        badgeIcon: AppIcons.navTakeOffBar,
                        onBadgeTap: () => onRemove(d),
                      ),
                    ),
                  ),
              ]),
              if (tools.isNotEmpty) const SizedBox(height: AppSpacing.lg),
            ],
            // "Every tool is on the bar." would contradict the list above.
            if (tools.isNotEmpty || noRoom.isEmpty) ...[
              Text(
                tools.isEmpty
                    ? l10n.navSettingsAllOnBar
                    : (addable.isEmpty
                          ? (nothingToRemove
                                ? l10n.navSettingsBarOnlyFixed
                                : l10n.navSettingsBarFull)
                          : l10n.navSettingsHiddenHint),
                style: hintStyle,
              ),
              const SizedBox(height: AppSpacing.md),
              tiles([
                for (final d in tools)
                  tile(
                    d,
                    tileKey(d.id),
                    Semantics(
                      label: l10n.navigationAddTool(navLabelOf(l10n, d)),
                      button: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: !addable.contains(d.id)
                            ? () {
                                Report.info(
                                  'navigation',
                                  nothingToRemove
                                      ? l10n.navSettingsNoRoomAtTextSize(
                                          navLabelOf(l10n, d),
                                        )
                                      : l10n.navSettingsNoRoomFor(
                                          navLabelOf(l10n, d),
                                        ),
                                  context: context,
                                  warning: true,
                                );
                              }
                            : null,
                        child: ToolTile(
                          dest: d,
                          badgeIcon: Icons.add,
                          // Greyed (null tap) when the bar has no room for it,
                          // so the "+" never silently adds a tool that would
                          // overflow.
                          onBadgeTap: addable.contains(d.id)
                              ? () => onAdd(d)
                              : null,
                        ),
                      ),
                    ),
                  ),
              ]),
            ],
          ],
        );
      },
    );
  }
}

/// A small circular affordance on a bar button. Sized for a comfortable tap
/// without covering the icon it sits on. Deliberately has NO tooltip — the "−"
/// is self-evident and a hover label just obscures the button it sits on.
class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  /// The badge's diameter.
  static const double size = 22;
  static const double target = 32;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appSurface,
      shape: CircleBorder(side: BorderSide(color: context.appHairline)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox.square(
          dimension: size,
          child: Icon(icon, size: 16, color: context.appAccent),
        ),
      ),
    );
  }
}
