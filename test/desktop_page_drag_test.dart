import 'dart:ui' show PointerDeviceKind;

import 'package:buddy/ui/theme.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoFullscreenDialogTransition,
        CupertinoPageTransition,
        CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A page a feature pushes itself (Saved words, Share, an agent's editor, the
/// picture viewer, Licences), as they push it: a `MaterialPageRoute` under the
/// app's theme.
Future<NavigatorState> _pump(WidgetTester tester) async {
  final navigator = GlobalKey<NavigatorState>();
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      theme: AppTheme.light(),
      home: const Scaffold(body: Text('under')),
    ),
  );
  return navigator.currentState!;
}

/// APP-32.4 B (owner, 2026-11-27): on a computer the pages a feature pushes
/// keep the platform's transition (a slide on macOS, a zoom on Linux and
/// Windows), but on a Mac a mouse drag from such a page's left edge no
/// longer pulls it away and closes it: content drags never act as an
/// edge-back gesture on desktop (CHK-72 step 4).
void main() {
  testWidgets('macOS: a pushed page still slides in', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final navigator = await _pump(tester);
      navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('page'))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(CupertinoPageTransition), findsWidgets);
      final left = tester.getTopLeft(find.text('page')).dx;
      expect(left, greaterThan(0), reason: 'still sliding in at 100 ms');
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('page')).dx, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final (name, end) in [('short', 0.3), ('long', 0.8)]) {
    testWidgets('macOS: a $name mouse drag from the left edge leaves the '
        'page open and in place', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final navigator = await _pump(tester);
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Center(child: Text('page'))),
          ),
        );
        await tester.pumpAndSettle();
        final centre = tester.getCenter(find.text('page')).dx;

        final drag = await tester.startGesture(
          const Offset(4, 400),
          kind: PointerDeviceKind.mouse,
        );
        double? moved;
        for (var x = 20.0; x <= 1280 * end; x += 20) {
          await drag.moveTo(Offset(x, 400));
          await tester.pump(const Duration(milliseconds: 16));
          moved ??= tester.getCenter(find.text('page')).dx - centre;
        }
        final during = tester.getCenter(find.text('page')).dx - centre;
        await drag.up();
        await tester.pumpAndSettle();

        expect(moved, 0, reason: 'the page does not follow the drag');
        expect(during, 0, reason: 'the page does not follow the drag');
        expect(find.text('page'), findsOneWidget);
        expect(navigator.canPop(), isTrue);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('macOS: a full-screen dialog still rises from the bottom', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final navigator = await _pump(tester);
      navigator.push<void>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const Scaffold(body: Text('dialog')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(CupertinoFullscreenDialogTransition), findsOneWidget);
      expect(tester.getTopLeft(find.text('dialog')).dy, greaterThan(0));
      await tester.pumpAndSettle();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('the other platforms keep their transitions', () {
    final builders = AppTheme.light().pageTransitionsTheme.builders;
    expect(
      builders[TargetPlatform.iOS],
      isA<CupertinoPageTransitionsBuilder>(),
    );
    expect(builders[TargetPlatform.linux], isA<ZoomPageTransitionsBuilder>());
    expect(builders[TargetPlatform.windows], isA<ZoomPageTransitionsBuilder>());
    expect(
      builders[TargetPlatform.android].runtimeType.toString(),
      '_VisiblePredictiveBackTransitionsBuilder',
    );
  });

  testWidgets('iOS keeps the back swipe on a pushed page', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final navigator = await _pump(tester);
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Center(child: Text('page'))),
        ),
      );
      await tester.pumpAndSettle();
      final drag = await tester.startGesture(const Offset(4, 400));
      for (var x = 20.0; x <= 1000; x += 20) {
        await drag.moveTo(Offset(x, 400));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.text('page'), findsNothing);
      expect(find.text('under'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
