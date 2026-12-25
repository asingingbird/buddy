import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reorderable_grid/reorderable_grid.dart';

import 'support/l10n_host.dart';

/// The editor shows the REAL nav bar (left rail when wide, bottom bar when
/// narrow) plus a grid of ONLY the tools that are off the bar — a tool is never
/// in two places. Moving between them animates through an [Overlay].
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    Size size = const Size(1000, 1000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // Nav labels come from AppLocalizations, so the shared localized host
    // supplies the delegates and pins the locale the assertions expect.
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: l10nProviderHost(container, const NavigationSettingsScreen()),
      ),
    );
    // Let the async reconcile/load microtask settle.
    await tester.pumpAndSettle();
  }

  NavConfig cfg() => container.read(navConfigProvider);

  Iterable<String> barLabels(WidgetTester tester) => tester
      .widgetList<NavRailButton>(find.byType(NavRailButton))
      .map((b) => b.item.label);

  Iterable<String> gridLabels(WidgetTester tester) => tester
      .widgetList<ToolTile>(find.byType(ToolTile))
      .map((t) => t.dest.label);

  Finder btnOf(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  testWidgets('the bar uses the shared NavRailButton and does not navigate', (
    tester,
  ) async {
    await pumpScreen(tester);
    expect(find.byType(NavRailButton), findsWidgets);
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    )) {
      expect(b.item.onTap, isNull, reason: 'same render, no click action');
    }
  });

  testWidgets('a tool is in exactly one place: bar XOR grid', (tester) async {
    await pumpScreen(tester);
    final visible = cfg().visible;

    final onBar = barLabels(tester).toSet();
    final inGrid = gridLabels(tester).toSet();
    expect(
      onBar.intersection(inGrid),
      isEmpty,
      reason: 'no tool may appear both on the bar and in the grid',
    );

    // The grid holds exactly the off-bar tools (the hub id is never editable).
    final expectedOffBar = {
      for (final d in navRegistry)
        if (d.id != 'tools' && !visible.contains(d.id)) d.label,
    };
    expect(inGrid, expectedOffBar);
  });

  testWidgets('wide: the bar is a rail LEFT of the grid', (tester) async {
    await pumpScreen(tester, size: const Size(1000, 1000));
    final barX = tester.getCenter(find.byType(NavRailButton).first).dx;
    final gridX = tester.getCenter(find.byType(ToolTile).first).dx;
    expect(barX, lessThan(gridX), reason: 'rail sits left of the tools');
  });

  testWidgets('settings preview uses enlarged dynamic nav squares', (
    tester,
  ) async {
    await pumpScreen(tester, size: const Size(1000, 1000), textScale: 1.6);
    final buttons = tester
        .widgetList<NavRailButton>(find.byType(NavRailButton))
        .toList();
    expect(buttons, isNotEmpty);
    expect(buttons.first.size.width, greaterThan(56));
    // The side rail keeps squares, one size for every button (APP-17.3).
    expect(buttons.first.size.height, buttons.first.size.width);
    expect(buttons.map((button) => button.size).toSet(), hasLength(1));
  });

  testWidgets('narrow: the bar sits at the BOTTOM, below the grid', (
    tester,
  ) async {
    await pumpScreen(tester, size: const Size(500, 900));
    final barY = tester.getCenter(find.byType(NavRailButton).first).dy;
    final gridY = tester.getCenter(find.byType(ToolTile).first).dy;
    expect(barY, greaterThan(gridY), reason: 'bar sits below the tools');
  });

  testWidgets('narrow: the preview lays out the bar as the shell does', (
    tester,
  ) async {
    // APP-17.3: a bottom-bar button is as wide as the widest label the bar
    // shows, not every visible one (Draw and Call overflow here), and only as
    // tall as its icon and label.
    await pumpScreen(tester, size: const Size(360, 640));
    expect(barLabels(tester), ['Chat', 'Tools', 'Settings']);
    final box = tester.getSize(
      find.descendant(of: btnOf('chat'), matching: find.byType(InkWell)),
    );
    expect(box.height, 56);
  });

  testWidgets('+ is offered only for a tool the bar has room for', (
    tester,
  ) async {
    // APP-17.3: on the bottom bar a long name needs more room than a short
    // one, so each tool is checked with its own label. Here OCR still fits
    // beside Chat, Tools and Settings, but Translate would widen every button
    // and spill into Tools.
    await pumpScreen(tester, size: const Size(480, 800));
    final nav = container.read(navConfigProvider.notifier);
    for (final id in ['draw', 'call', 'translate']) {
      await nav.hide(id);
    }
    await tester.pumpAndSettle();
    ToolTile tile(String id) => tester.widget<ToolTile>(
      find.byWidgetPredicate((w) => w is ToolTile && w.dest.id == id),
    );

    expect(tile('ocr').onBadgeTap, isNotNull);
    expect(tile('translate').onBadgeTap, isNull);
  });

  testWidgets('wide: + is offered while the rail has room for one more', (
    tester,
  ) async {
    // APP-17.4: the wide editor's rail runs the full height beside an app bar
    // that sits over the tools only, so the add check must not take an app
    // bar's height off it. At 1000x900 the default bar's five buttons leave
    // room for a sixth.
    await pumpScreen(tester, size: const Size(1000, 900));
    expect(find.byType(NavRailButton), findsNWidgets(5));
    final ocr = find.byWidgetPredicate(
      (w) => w is ToolTile && w.dest.id == 'ocr',
    );
    expect(tester.widget<ToolTile>(ocr).onBadgeTap, isNotNull);

    await tester.tap(
      find.descendant(of: ocr, matching: find.byIcon(Icons.add)),
    );
    await tester.pumpAndSettle();

    expect(btnOf('ocr'), findsOneWidget, reason: 'OCR is on the rail');
    expect(find.byType(NavRailButton), findsNWidgets(6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide: + stays greyed when the rail has no room for one more', (
    tester,
  ) async {
    // APP-17.4's guard: from a window just tall enough for the default bar's
    // five buttons to one a pixel short of six, the rail offers no sixth,
    // and nothing overflows.
    await pumpScreen(tester, size: const Size(1000, 900));
    final slot =
        tester.getRect(btnOf('draw')).top - tester.getRect(btnOf('chat')).top;
    for (final rail in [5 * slot, 6 * slot - 1]) {
      final size = Size(1000, rail + AppSpacing.sm * 2);
      await pumpScreen(tester, size: size);
      expect(find.byType(NavRailButton), findsNWidgets(5), reason: '$size');
      for (final t in tester.widgetList<ToolTile>(find.byType(ToolTile))) {
        expect(t.onBadgeTap, isNull, reason: '${t.dest.id} offered at $size');
      }
      expect(tester.takeException(), isNull, reason: 'overflow at $size');
    }
  });

  testWidgets('+ moves a tool from the grid onto the bar', (tester) async {
    await pumpScreen(tester);
    final target = gridLabels(tester).first;

    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text(target),
          matching: find.byType(ToolTile),
        ),
        matching: find.byIcon(Icons.add),
      ),
    );
    await tester.pumpAndSettle();

    expect(barLabels(tester), contains(target));
    expect(
      gridLabels(tester),
      isNot(contains(target)),
      reason: 'it moved — it is not in both places',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('− takes a tool off the bar and it lands in the grid', (
    tester,
  ) async {
    await pumpScreen(tester);
    final removable = cfg().visible
        .map(navDestinationOf)
        .whereType<NavDestination>()
        .firstWhere((d) => d.removable);

    await tester.tap(find.byIcon(Icons.remove).first);
    await tester.pumpAndSettle();

    expect(cfg().visible, isNot(contains(removable.id)));
    expect(gridLabels(tester), contains(removable.label));
    expect(tester.takeException(), isNull);
  });

  testWidgets('pinned Chat/Settings have no − and are not draggable', (
    tester,
  ) async {
    await pumpScreen(tester);

    for (final id in ['chat', 'settings']) {
      final d = navDestinationOf(id)!;
      expect(d.pinned, isTrue, reason: '$id must stay a fixed anchor');
      expect(d.removable, isFalse);
      expect(btnOf(id), findsOneWidget);
      expect(
        find.descendant(of: btnOf(id), matching: find.byIcon(Icons.remove)),
        findsNothing,
      );
    }

    // Only the non-pinned tools live inside the reorderable area, so the pinned
    // anchors cannot be dragged or displaced. Reordering is owned by
    // ReorderableGrid (which animates the gap), not a hand-rolled Draggable.
    final reorderables = find.byType(ReorderableGrid);
    expect(reorderables, findsOneWidget);
    final inside = find.descendant(
      of: reorderables,
      matching: find.byType(NavRailButton),
    );
    final insideIds = tester
        .widgetList<NavRailButton>(inside)
        .map((b) => b.item.id)
        .toSet();
    expect(
      insideIds.contains('chat'),
      isFalse,
      reason: 'chat must sit outside the reorderable area',
    );
    expect(
      insideIds.contains('settings'),
      isFalse,
      reason: 'settings must sit outside the reorderable area',
    );
    final expectedMovable = cfg().visible
        .map(navDestinationOf)
        .whereType<NavDestination>()
        .where((d) => !d.pinned)
        .map((d) => d.id)
        .toSet();
    expect(insideIds, expectedMovable);
  });

  for (final size in const [Size(1000, 1000), Size(600, 1000)]) {
    testWidgets('drag proxy omits navigation slot padding at $size', (
      tester,
    ) async {
      await pumpScreen(tester, size: size);
      final beforeOrder = List.of(cfg().visible);
      final id = beforeOrder.firstWhere(
        (id) => navDestinationOf(id)?.pinned == false,
      );
      final button = btnOf(id);
      final paint = find
          .descendant(of: button, matching: find.byType(Material))
          .first;
      final restingPaint = tester.getRect(paint);
      final restingSlots = {
        for (final b in tester.widgetList<NavRailButton>(
          find.byType(NavRailButton),
        ))
          b.item.id: tester.getRect(btnOf(b.item.id)),
      };
      final start = tester.getCenter(button);
      final gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 30));
      await gesture.moveBy(const Offset(20, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final decoration = find.byWidgetPredicate(
        (w) =>
            w is Material &&
            w.elevation > 0 &&
            w.borderRadius == BorderRadius.circular(kNavButtonRadius),
      );
      expect(
        decoration,
        findsOneWidget,
        reason: 'the real drag must be active',
      );
      final liftedButton = find.descendant(
        of: decoration,
        matching: find.byType(NavRailButton),
      );
      final liftedPaint = find
          .descendant(of: liftedButton, matching: find.byType(Material))
          .first;
      expect(tester.getSize(decoration), restingPaint.size);
      expect(
        tester.getRect(liftedPaint),
        tester.getRect(decoration),
        reason: 'outer slot padding must not squeeze the lifted button',
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(cfg().visible, beforeOrder);
      for (final entry in restingSlots.entries) {
        expect(
          tester.getRect(btnOf(entry.key)),
          entry.value,
          reason: 'resting slot spacing must remain unchanged',
        );
      }
    });
  }

  testWidgets('dragging a bar button reorders the visible list', (
    tester,
  ) async {
    await pumpScreen(tester);
    final before = cfg().visible;
    final movable = before
        .map(navDestinationOf)
        .whereType<NavDestination>()
        .where((d) => !d.pinned)
        .toList();
    expect(
      movable.length,
      greaterThanOrEqualTo(2),
      reason: 'need two movable buttons to swap',
    );

    // The drag start listener is an IMMEDIATE multi-drag recogniser, so no
    // long-press hold is needed — but the drag must move in several steps for
    // the recogniser to engage and the target cell to be entered. Drag PAST the
    // neighbour's centre so the reorder actually commits.
    final start = tester.getCenter(btnOf(movable.first.id));
    final neighbour = tester.getCenter(btnOf(movable[1].id));
    final target = neighbour + (neighbour - start) * 0.4;
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 30));
    // Rects are captured BEFORE dragging: once it starts, the drag proxy
    // duplicates the button and the finders become ambiguous.
    const steps = 12;
    for (var i = 1; i <= steps; i++) {
      await gesture.moveTo(Offset.lerp(start, target, i / steps)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final after = cfg().visible;
    expect(
      after.indexOf(movable.first.id),
      greaterThan(before.indexOf(movable.first.id)),
      reason: 'the dragged tool moved later in the order',
    );
    // The anchors survive any reorder.
    expect(after.first, 'chat');
    expect(after.last, 'settings');
  });

  testWidgets('the flight leaves no overlay behind and throws nothing', (
    tester,
  ) async {
    await pumpScreen(tester);
    // The flying icon is an entry put into the root overlay, which an
    // Overlay widget count never sees: count the entries every overlay
    // draws.
    int overlayEntries() => find
        .byElementPredicate(
          (e) => e.widget.runtimeType.toString() == '_OverlayEntryWidget',
          skipOffstage: false,
        )
        .evaluate()
        .length;
    final overlaysBefore = find.byType(Overlay).evaluate().length;
    final entriesBefore = overlayEntries();
    expect(entriesBefore, greaterThan(0));

    // Drive the animation in both directions.
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.remove).first);
    await tester.pumpAndSettle();

    expect(find.byType(Overlay).evaluate().length, overlaysBefore);
    expect(overlayEntries(), entriesBefore);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid repeat taps do not stack flights or throw', (
    tester,
  ) async {
    await pumpScreen(tester);
    for (var i = 0; i < 3; i++) {
      final add = find.byIcon(Icons.add);
      if (add.evaluate().isEmpty) break;
      await tester.tap(add.first);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the remove badge has no tooltip', (tester) async {
    await pumpScreen(tester);
    final badge = find.byIcon(Icons.remove).first;
    expect(
      find.ancestor(of: badge, matching: find.byType(Tooltip)),
      findsNothing,
      reason: 'a hover label just obscures the button it sits on',
    );
  });

  testWidgets('wide: nothing overlaps the top of the rail', (tester) async {
    // Regression: a full-width AppBar put the back button directly above the
    // rail, covering the Chat button at its top. The bar affordance must live
    // over the tools area instead.
    await pumpScreen(tester, size: const Size(1100, 900));

    final chat = tester.getRect(btnOf('chat'));
    // Every back affordance must sit to the RIGHT of the rail.
    for (final icon in [Icons.arrow_back, Icons.adaptive.arrow_back]) {
      for (final e in find.byIcon(icon).evaluate()) {
        final r = tester.getRect(find.byWidget(e.widget));
        expect(
          r.left,
          greaterThan(chat.right),
          reason: '$icon overlaps the rail',
        );
      }
    }
    // And the Chat button is actually reachable at the rail's top.
    expect(chat.top, lessThan(200));
  });

  testWidgets('the flight icon swells to about twice normal, not tile-size', (
    tester,
  ) async {
    await pumpScreen(tester);

    // Sample the flying icon's size across the flight.
    final sizes = <double>[];
    await tester.tap(find.byIcon(Icons.add).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      final icons = tester.widgetList<Icon>(find.byType(Icon));
      for (final ic in icons) {
        if (ic.size != null) sizes.add(ic.size!);
      }
    }
    await tester.pumpAndSettle();

    final peak = sizes.reduce((a, b) => a > b ? a : b);
    // It must actually grow past the endpoints (the arc is the point) …
    expect(
      peak,
      greaterThan(30.0),
      reason: 'the icon should lift, not just slide',
    );
    // … but nowhere near filling the ~150px tile, which read as a pop.
    expect(
      peak,
      lessThan(80.0),
      reason: 'peak should be ~2x normal, not tile-size',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the arriving slot stays hidden until the icon lands', (
    tester,
  ) async {
    await pumpScreen(tester);
    final addedId = gridLabels(tester).first;
    final badgesBefore = find.byIcon(Icons.remove).evaluate().length;

    await tester.tap(find.byIcon(Icons.add).first);
    // Mid-flight the new bar slot already exists in the tree, but the WHOLE slot
    // — button AND its "−" badge — must still be invisible. Previously only the
    // button was faded, so the remove badge showed before the icon arrived.
    await tester.pump(const Duration(milliseconds: 120));

    final arriving = find.byWidgetPredicate(
      (w) => w is NavRailButton && w.item.label == addedId,
    );
    expect(arriving, findsOneWidget, reason: 'the slot is built during flight');

    // Walk up from the arriving button: some ancestor must be fully transparent,
    // which is what hides its badge too.
    final opacities = <double>[];
    arriving.evaluate().first.visitAncestorElements((a) {
      if (a.widget is Opacity) opacities.add((a.widget as Opacity).opacity);
      return true;
    });
    expect(
      opacities,
      contains(0.0),
      reason: 'the arriving slot (with its badge) must be hidden in flight',
    );

    await tester.pumpAndSettle();
    // Once landed the slot is visible and carries its badge.
    expect(
      find.byIcon(Icons.remove).evaluate().length,
      greaterThan(badgesBefore),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('removing holds the vacated slot open, then closes it in flight', (
    tester,
  ) async {
    await pumpScreen(tester);
    final removable = cfg().visible
        .map(navDestinationOf)
        .whereType<NavDestination>()
        .firstWhere((d) => d.removable);
    // Where the button AFTER the removed one sits before anything happens.
    final after = cfg().visible;
    final idx = after.indexOf(removable.id);
    final nextId = after.skip(idx + 1).firstWhere((id) => id != 'settings');
    final nextBefore = tester.getRect(btnOf(nextId));

    await tester.tap(find.byIcon(Icons.remove).first);
    // Just after the tap the slot is still held open, so the following button
    // has NOT jumped up yet — previously it snapped the instant "−" was pressed.
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      tester.getRect(btnOf(nextId)).top,
      nextBefore.top,
      reason: 'neighbours must not jump before the icon moves',
    );

    await tester.pumpAndSettle();
    // Once the flight is done the slot has collapsed and the neighbour moved up.
    expect(
      tester.getRect(btnOf(nextId)).top,
      lessThan(nextBefore.top),
      reason: 'the neighbour should end up higher',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('bar buttons sit flush — no gap before the Tools button', (
    tester,
  ) async {
    // Regression: the reorderable grid was `Expanded`, so on a narrow window it
    // stretched across the leftover width and opened a 140px gap between the
    // last tool and Tools, while the tools themselves sat flush.
    for (final size in const [
      Size(500, 900),
      Size(390, 844),
      Size(1100, 900),
    ]) {
      await pumpScreen(tester, size: size);
      final wide = size.width > 700;

      final rects = <String, Rect>{};
      for (final b in tester.widgetList<NavRailButton>(
        find.byType(NavRailButton),
      )) {
        rects[b.item.id] = tester.getRect(btnOf(b.item.id));
      }
      final ordered = rects.entries.toList()
        ..sort(
          (a, b) => wide
              ? a.value.top.compareTo(b.value.top)
              : a.value.left.compareTo(b.value.left),
        );

      for (var i = 1; i < ordered.length; i++) {
        // Settings is deliberately pushed to the far end by a Spacer on the
        // wide rail, mirroring the real bar — everything else is contiguous.
        if (ordered[i].key == 'settings' && wide) continue;
        final prev = ordered[i - 1].value;
        final cur = ordered[i].value;
        final gap = wide ? cur.top - prev.bottom : cur.left - prev.right;
        expect(
          gap.abs(),
          lessThan(1.0),
          reason:
              '${size.width}x${size.height}: gap of $gap before '
              '${ordered[i].key}',
        );
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('bar buttons never overlap, before or after a reorder', (
    tester,
  ) async {
    // Regression: the reorderable grid sat in a Flexible with shrinkWrap, so on a
    // short window it reported LESS height than it laid out and the Tools button
    // was painted on top of the last tool (translate 136-200 vs tools at 178).
    for (final size in const [
      Size(1000, 420),
      Size(1000, 1000),
      Size(900, 500),
    ]) {
      await pumpScreen(tester, size: size);

      void assertNoOverlap(String tag) {
        final rects = <String, Rect>{};
        for (final b in tester.widgetList<NavRailButton>(
          find.byType(NavRailButton),
        )) {
          rects[b.item.id] = tester.getRect(btnOf(b.item.id));
        }
        final ids = rects.keys.toList();
        for (var i = 0; i < ids.length; i++) {
          for (var j = i + 1; j < ids.length; j++) {
            final a = rects[ids[i]]!;
            final b = rects[ids[j]]!;
            expect(
              a.overlaps(b.deflate(0.5)),
              isFalse,
              reason:
                  '$tag @${size.width}x${size.height}: '
                  '${ids[i]} $a overlaps ${ids[j]} $b',
            );
          }
        }
      }

      assertNoOverlap('before');

      // Reorder, then check again — the grid's reported height must still match
      // what it lays out.
      final movable = cfg().visible
          .map(navDestinationOf)
          .whereType<NavDestination>()
          .where((d) => !d.pinned && btnOf(d.id).evaluate().isNotEmpty)
          .toList();
      if (movable.length >= 2) {
        final start = tester.getCenter(btnOf(movable.first.id));
        final nb = tester.getCenter(btnOf(movable[1].id));
        final target = nb + (nb - start) * 0.6;
        final g = await tester.startGesture(start);
        await tester.pump(const Duration(milliseconds: 30));
        for (var i = 1; i <= 12; i++) {
          await g.moveTo(Offset.lerp(start, target, i / 12)!);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await tester.pumpAndSettle();
        assertNoOverlap('after');
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('wide: app bar uses back arrow and centered title', (
    tester,
  ) async {
    const size = Size(1100, 900);
    await pumpScreen(tester, size: size);

    expect(find.byIcon(Icons.close), findsNothing);
    final backBtn = find.byType(TopBarBackButton);
    expect(backBtn, findsOneWidget);

    final title = find.text('Navigation bar');
    expect(title, findsOneWidget);

    // Title should be horizontally centered within the right pane (AppBar).
    final appBar = find.ancestor(of: title, matching: find.byType(AppBar));
    final appBarRect = tester.getRect(appBar);
    final titleRect = tester.getRect(title);

    // Check if the title is roughly in the center of the AppBar.
    expect((titleRect.center.dx - appBarRect.center.dx).abs(), lessThan(10.0));
  });

  testWidgets('narrow: app bar uses standard back arrow and centered title', (
    tester,
  ) async {
    const size = Size(500, 900);
    await pumpScreen(tester, size: size);

    expect(find.byIcon(Icons.close), findsNothing);

    final title = find.text('Navigation bar');
    expect(title, findsOneWidget);

    final appBar = find.ancestor(of: title, matching: find.byType(AppBar));
    final appBarRect = tester.getRect(appBar);
    final titleRect = tester.getRect(title);

    expect((titleRect.center.dx - appBarRect.center.dx).abs(), lessThan(10.0));
  });

  testWidgets('no overflow at any window size, including short+wide', (
    tester,
  ) async {
    // Regression: the rail planned its button count from the WINDOW height, but
    // it lives in a Scaffold body (shorter by the AppBar), so a short wide
    // window overflowed the rail Column — a real 43px overflow seen in the
    // runtime log, reproduced here at 1000x400 as 56px.
    for (final size in const [
      Size(1440, 900),
      Size(1000, 400), // short + wide: the case that overflowed
      Size(800, 300), // shorter still
      Size(700, 600),
      Size(500, 900), // narrow -> bottom bar
      Size(360, 640),
    ]) {
      await pumpScreen(tester, size: size);
      expect(
        tester.takeException(),
        isNull,
        reason: 'overflow at ${size.width}x${size.height}',
      );
    }
  });
}
