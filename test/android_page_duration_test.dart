import 'package:buddy/ui/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Flutter's Android transition, which Buddy's Android pages move with.
const _android = PredictiveBackPageTransitionsBuilder();

/// REG-315.6 A (owner, 2026-11-28): on Android a page opens and closes at
/// the speed of Flutter's Android transition (450 ms at Flutter 3.50), as
/// before `17f215e1`. The wrapper that keeps hidden tabs off Back passed on
/// the transition but not its length, so pages had moved in 300 ms since.
void main() {
  testWidgets('Android: a page a feature pushes opens and closes at the '
      "speed of Flutter's Android transition", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: AppTheme.light(),
          home: const Scaffold(body: Text('under')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('page')),
      );
      navigator.currentState!.push(route);
      await tester.pump();
      expect(route.transitionDuration, _android.transitionDuration);
      expect(
        route.reverseTransitionDuration,
        _android.reverseTransitionDuration,
      );
      expect(_android.transitionDuration, greaterThan(Durations.medium2));

      // Still opening just short of its length, open once it has passed.
      const margin = Duration(milliseconds: 50);
      await tester.pump(_android.transitionDuration - margin);
      expect(route.animation!.status, AnimationStatus.forward);
      await tester.pump(margin * 2);
      expect(route.animation!.status, AnimationStatus.completed);

      // Closing by a button or Back takes as long.
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(_android.reverseTransitionDuration - margin);
      expect(route.animation!.status, AnimationStatus.reverse);
      expect(find.text('page'), findsOneWidget);
      await tester.pump(margin * 2);
      expect(route.animation!.status, AnimationStatus.dismissed);
      await tester.pumpAndSettle();
      expect(find.text('page'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    testWidgets('Android, $name theme: a Settings page (a MaterialPage, as '
        'the router gives) moves at the same speed', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        var pages = <Page<void>>[
          const MaterialPage<void>(
            key: ValueKey('settings'),
            child: Scaffold(body: Text('Settings')),
          ),
        ];
        late StateSetter setPages;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme(),
            home: StatefulBuilder(
              builder: (context, setState) {
                setPages = setState;
                return Navigator(pages: pages, onDidRemovePage: (_) {});
              },
            ),
          ),
        );
        setPages(
          () => pages = [
            ...pages,
            const MaterialPage<void>(
              key: ValueKey('general'),
              child: Scaffold(body: Text('General')),
            ),
          ],
        );
        await tester.pump();
        final route = ModalRoute.of(tester.element(find.text('General')))!;
        expect(route, isA<PageRoute<void>>());
        expect(
          (route as TransitionRoute<void>).transitionDuration,
          _android.transitionDuration,
        );
        expect(
          route.reverseTransitionDuration,
          _android.reverseTransitionDuration,
        );
        await tester.pumpAndSettle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  test("Android's wrapper passes on the transition's own length and "
      'delegated transition', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final builder =
          theme.pageTransitionsTheme.builders[TargetPlatform.android]!;
      expect(builder.transitionDuration, _android.transitionDuration);
      expect(
        builder.reverseTransitionDuration,
        _android.reverseTransitionDuration,
      );
      expect(builder.delegatedTransition, _android.delegatedTransition);
    }
  });
}
