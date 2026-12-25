import 'dart:ui' show SemanticsAction;

import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart'
    show DebugSemanticsDumpOrder, SemanticsData, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/semantics_stops.dart' show semanticsOwner;
import 'support/tooltip_finder.dart';

/// A library page's round New button (owner, 2026-11-21): a + whose ways to
/// make one pop out around it as small round buttons.
void main() {
  late List<String> ran;
  setUp(() => ran = []);

  List<SpeedDialAction> actions() => [
    for (final (icon, label) in [
      (Icons.file_open_outlined, 'Import'),
      (Icons.handyman_outlined, 'Workshop'),
      (Icons.edit_outlined, 'From scratch'),
    ])
      SpeedDialAction(
        icon: icon,
        label: label,
        onPressed: () => ran.add(label),
      ),
  ];

  /// A page with the button where Settings puts it, [size] wide and tall.
  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    TextDirection direction = TextDirection.ltr,
    bool disableAnimations = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (disableAnimations) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: direction,
          child: Scaffold(
            body: const Center(child: Text('page')),
            floatingActionButton: SpeedDialButton(
              tooltip: 'New agent',
              actions: actions(),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(findTooltip('New agent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Offset centreOf(WidgetTester tester, String label) =>
      tester.getCenter(findTooltip(label).last);

  testWidgets('closed, only the round +; open, its three ways sit on a '
      'quarter circle from straight up to the page side, 84 px out', (
    tester,
  ) async {
    await pump(tester);
    expect(findTooltip('Import'), findsNothing);
    final fab = tester.getRect(find.byType(FloatingActionButton));
    expect(fab.width, 56);
    expect(fab.height, 56);
    expect(
      tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .shape,
      const CircleBorder(),
    );

    await open(tester);
    final c = fab.center;
    final up = centreOf(tester, 'Import') - c;
    final diagonal = centreOf(tester, 'Workshop') - c;
    final side = centreOf(tester, 'From scratch') - c;
    expect(up.dx, moreOrLessEquals(0, epsilon: 0.5));
    expect(up.dy, moreOrLessEquals(-84, epsilon: 0.5));
    expect(diagonal.dx, moreOrLessEquals(-59.4, epsilon: 0.5));
    expect(diagonal.dy, moreOrLessEquals(-59.4, epsilon: 0.5));
    expect(side.dx, moreOrLessEquals(-84, epsilon: 0.5));
    expect(side.dy, moreOrLessEquals(0, epsilon: 0.5));
    for (final label in ['Import', 'Workshop', 'From scratch']) {
      final box = tester.getRect(
        find
            .ancestor(
              of: findTooltip(label).last,
              matching: find.byType(Material),
            )
            .first,
      );
      expect(box.width, greaterThanOrEqualTo(48), reason: label);
      expect(box.height, greaterThanOrEqualTo(48), reason: label);
    }
    // The + is now a × that closes them.
    expect(findTooltip('Close'), findsOneWidget);
  });

  testWidgets('right to left, they open towards the page on the other side', (
    tester,
  ) async {
    await pump(tester, direction: TextDirection.rtl);
    final c = tester.getCenter(find.byType(FloatingActionButton));
    await open(tester);
    expect((centreOf(tester, 'From scratch') - c).dx, moreOrLessEquals(84));
    expect(c.dx, lessThan(390 / 2), reason: 'the button on the left');
  });

  // The + sits at the page's corner, so a window resized while its ways are
  // open moves it: they move with it, once the page is laid out again.
  testWidgets('a window resized while they are open: the ways stay round '
      'the +', (tester) async {
    await pump(tester);
    await open(tester);
    final was = tester.getCenter(find.byType(FloatingActionButton).first);
    tester.view.physicalSize = const Size(700, 600);
    await tester.pump();
    await tester.pump();
    final c = tester.getCenter(find.byType(FloatingActionButton).first);
    expect((c - was).distance, greaterThan(100), reason: 'the + moved');
    expect(
      centreOf(tester, 'Import') - c,
      offsetMoreOrLessEquals(const Offset(0, -84), epsilon: 0.5),
    );
    expect(
      tester.getCenter(findTooltip('Close')),
      offsetMoreOrLessEquals(c, epsilon: 0.5),
    );
  });

  testWidgets('on a 320 px phone every way is on screen', (tester) async {
    await pump(tester, size: const Size(320, 568));
    await open(tester);
    for (final label in ['Import', 'Workshop', 'From scratch']) {
      final r = tester.getRect(findTooltip(label).last);
      expect(r.left, greaterThanOrEqualTo(0), reason: label);
      expect(r.top, greaterThanOrEqualTo(0), reason: label);
      expect(r.right, lessThanOrEqualTo(320), reason: label);
      expect(r.bottom, lessThanOrEqualTo(568), reason: label);
    }
  });

  testWidgets('choosing a way closes them at once and runs it', (tester) async {
    await pump(tester);
    await open(tester);
    await tester.tap(findTooltip('Workshop').last);
    await tester.pump();
    expect(ran, ['Workshop']);
    expect(findTooltip('Import'), findsNothing);
    expect(findTooltip('New agent'), findsOneWidget);
  });

  for (final (how, close) in <(String, Future<void> Function(WidgetTester))>[
    ('a tap on the page', (t) => t.tapAt(const Offset(40, 200))),
    ('the ×', (t) => t.tap(findTooltip('Close'))),
    ('Escape', (t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
    (
      'Back, which leaves the page where it is',
      (t) async => t.binding.handlePopRoute(),
    ),
  ]) {
    testWidgets('$how closes them, running nothing', (tester) async {
      await pump(tester);
      await open(tester);
      await close(tester);
      await tester.pumpAndSettle();
      expect(findTooltip('Import'), findsNothing);
      expect(find.text('page'), findsOneWidget);
      expect(ran, isEmpty);
    });
  }

  testWidgets('opened, the first way has the focus; Tab goes to the next', (
    tester,
  ) async {
    await pump(tester);
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(ran, ['Import']);

    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(ran, ['Import', 'Workshop']);
  });

  testWidgets('a screen reader hears one button, its name and whether it is '
      'open, and each way by name', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    SemanticsData button() =>
        tester.getSemantics(findTooltip('New agent')).getSemanticsData();
    expect(button().tooltip, 'New agent');
    expect(button().flagsCollection.isButton, isTrue);
    expect(button().flagsCollection.isExpanded.toBoolOrNull(), isFalse);
    expect(button().hasAction(SemanticsAction.tap), isTrue);
    await open(tester);
    expect(
      tester
          .getSemantics(findTooltip('Close'))
          .getSemanticsData()
          .flagsCollection
          .isButton,
      isTrue,
    );
    // The button under the dimmed page says it is open.
    expect(button().flagsCollection.isExpanded.toBoolOrNull(), isTrue);
    // Each way: a node named by its tooltip, a button with a tap, which a
    // screen reader reaches (nothing on the page blocks it).
    final root = semanticsOwner(tester).rootSemanticsNode!;
    List<SemanticsNode> all(SemanticsNode node) => [
      node,
      for (final child in node.debugListChildrenInOrder(
        DebugSemanticsDumpOrder.traversalOrder,
      ))
        ...all(child),
    ];
    for (final label in ['Import', 'Workshop', 'From scratch']) {
      final named = all(
        root,
      ).where((n) => n.getSemanticsData().tooltip == label).toList();
      expect(named, hasLength(1), reason: label);
      final button = all(named.single).where(
        (n) =>
            n.getSemanticsData().flagsCollection.isButton &&
            n.getSemanticsData().hasAction(SemanticsAction.tap),
      );
      expect(button, isNotEmpty, reason: label);
    }
    // Tapping the dimmed page is offered as Dismiss.
    expect(
      all(root).where((n) => n.getSemanticsData().label == 'Dismiss'),
      isNotEmpty,
    );
    semantics.dispose();
  });

  // XC-71 line 6: iOS's Reduce Motion is not in MediaQuery; the dial read
  // only Android's Remove animations, so on an iPhone its ways still flew.
  testWidgets('with iOS\'s Reduce Motion, they are in place at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pump(tester);
    final c = tester.getCenter(find.byType(FloatingActionButton));
    await tester.tap(findTooltip('New agent'));
    await tester.pump();
    await tester.pump();
    expect(
      (centreOf(tester, 'Import') - c).dy,
      moreOrLessEquals(-84, epsilon: 0.5),
    );
  });

  testWidgets('Reduce Motion turned on while the dial shows counts at its '
      'next open', (tester) async {
    await pump(tester);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final c = tester.getCenter(find.byType(FloatingActionButton));
    await tester.tap(findTooltip('New agent'));
    await tester.pump();
    await tester.pump();
    expect(
      (centreOf(tester, 'Import') - c).dy,
      moreOrLessEquals(-84, epsilon: 0.5),
    );
  });

  testWidgets('with animations off, they are in place at once', (tester) async {
    await pump(tester, disableAnimations: true);
    final c = tester.getCenter(find.byType(FloatingActionButton));
    await tester.tap(findTooltip('New agent'));
    await tester.pump();
    await tester.pump();
    expect(
      (centreOf(tester, 'Import') - c).dy,
      moreOrLessEquals(-84, epsilon: 0.5),
    );
  });

  // Flat, as Buddy's other round buttons (owner, 2026-11-22): no shadow on
  // the + or its ways, the + a plain accent circle.
  testWidgets('the + and its ways are flat: plain colours, no shadow', (
    tester,
  ) async {
    await pump(tester);
    await open(tester);
    final scheme = Theme.of(tester.element(find.text('page'))).colorScheme;
    for (final fab in tester.widgetList<FloatingActionButton>(
      find.byType(FloatingActionButton),
    )) {
      expect(fab.backgroundColor, scheme.primary);
      expect([
        fab.elevation,
        fab.focusElevation,
        fab.hoverElevation,
        fab.highlightElevation,
        fab.disabledElevation,
      ], everyElement(0));
    }
    for (final label in ['Import', 'Workshop', 'From scratch']) {
      final material = tester.widget<Material>(
        find
            .descendant(of: findTooltip(label), matching: find.byType(Material))
            .first,
      );
      expect(material.elevation, 0, reason: label);
      expect(material.color!.a, 1, reason: label);
    }
  });

  // Each way's tooltip (owner, 2026-11-22) sits on its side away from the +,
  // covering neither another way nor the ×.
  for (final direction in TextDirection.values) {
    testWidgets('a way\'s tooltip covers no other button ($direction)', (
      tester,
    ) async {
      await pump(tester, direction: direction);
      await open(tester);
      Rect rectOf(Finder f) => tester.getRect(f);
      final buttons = {
        for (final label in ['Import', 'Workshop', 'From scratch'])
          label: rectOf(
            find
                .descendant(
                  of: findTooltip(label),
                  matching: find.byType(Material),
                )
                .first,
          ),
        'close': rectOf(find.byType(FloatingActionButton).last),
      };
      for (final label in ['Import', 'Workshop', 'From scratch']) {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: buttons[label]!.center);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        final tip = rectOf(
          find
              .descendant(
                of: find.byType(Overlay).first,
                matching: find.text(label),
              )
              .last,
        );
        for (final MapEntry(key: other, value: rect) in buttons.entries) {
          expect(
            tip.overlaps(rect),
            other == label ? isFalse : isFalse,
            reason: '$label tooltip $tip over $other $rect',
          );
        }
        await mouse.removePointer();
        await tester.pump(const Duration(seconds: 1));
      }
    });
  }

  // The +'s own tooltip, its name and Close once open, sat 24 px from its
  // centre, over the circle's edge; "Import from a file" met the window's
  // edge (owner, 2026-11-24). Now neither covers the circle, a way's covers
  // no round button, and each keeps the +'s 16 px margin from the window's
  // edges, on a computer and a phone, both ways round. (Close beside the
  // way at 45°, and a narrow phone, depend on the words' widths: the test
  // font draws them twice as wide as Roboto; speed_dial_tooltips_test.dart
  // draws them real.)
  for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
    for (final direction in TextDirection.values) {
      for (final size in const [Size(390, 844), Size(1280, 800)]) {
        testWidgets('${platform.name}, ${direction.name}, '
            '${size.width.toInt()}×${size.height.toInt()}: the tooltips '
            'clear the circle and keep 16 px from the window\'s edges', (
          tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          await pump(tester, size: size, direction: direction);
          final window = (Offset.zero & size).deflate(16);
          void inside(Rect tip, String label) => expect(
            window.inflate(0.01).intersect(tip),
            tip,
            reason: '$label tooltip $tip inside $window',
          );

          final plus = tester.getRect(find.byType(FloatingActionButton));
          final named = await hoverTip(tester, plus.center, 'New agent');
          expect(named.overlaps(plus), isFalse, reason: '$named over $plus');
          expect(named.bottom, lessThanOrEqualTo(plus.top - 4 + 0.01));
          inside(named, 'New agent');

          await open(tester);
          final close = tester.getRect(find.byType(FloatingActionButton).last);
          final ways = {
            for (final label in ['Import', 'Workshop', 'From scratch'])
              label: tester.getRect(
                find
                    .descendant(
                      of: findTooltip(label),
                      matching: find.byType(Material),
                    )
                    .first,
              ),
          };
          final tip = await hoverTip(tester, close.center, 'Close');
          // Between the × and the way straight up, as far from either.
          final below = close.top - tip.bottom;
          final above = tip.top - ways['Import']!.bottom;
          expect(below, greaterThanOrEqualTo(2 - 0.01), reason: '$tip');
          expect(above, moreOrLessEquals(below, epsilon: 0.01));
          inside(tip, 'Close');
          for (final MapEntry(key: label, value: way) in ways.entries) {
            final tip = await hoverTip(tester, way.center, label);
            for (final (other, rect) in [
              ...ways.entries.map((e) => (e.key, e.value)),
              ('×', close),
            ]) {
              expect(
                tip.overlaps(rect),
                isFalse,
                reason: '$label tooltip $tip over $other $rect',
              );
            }
            inside(tip, label);
          }
          debugDefaultTargetPlatformOverride = null;
        });
      }
    }
  }

  // A larger text makes the tooltip taller: it may then reach the way above,
  // but never the circle it names.
  testWidgets('with large text, the +\'s tooltip still clears its circle', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pump(tester);
    final plus = tester.getRect(find.byType(FloatingActionButton));
    final named = await hoverTip(tester, plus.center, 'New agent');
    expect(named.bottom, lessThanOrEqualTo(plus.top - 4 + 0.01));
    await open(tester);
    final close = tester.getRect(find.byType(FloatingActionButton).last);
    final tip = await hoverTip(tester, close.center, 'Close');
    expect(tip.bottom, lessThanOrEqualTo(close.top - 2 + 0.01));
  });
}

/// The box of the tooltip [label] shows while a mouse is over [at].
Future<Rect> hoverTip(WidgetTester tester, Offset at, String label) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: at);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  final text = find
      .descendant(of: find.byType(Overlay).first, matching: find.text(label))
      .last;
  final box = tester.getRect(
    find.ancestor(of: text, matching: find.byType(DecoratedBox)).first,
  );
  await mouse.removePointer();
  await tester.pump(const Duration(seconds: 1));
  return box;
}
