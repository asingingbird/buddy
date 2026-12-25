import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// On Android with gesture navigation the system takes the screen's edge for
/// Back. A quick Back swipe on Draw's or Call's own tab reached the History
/// drawer's edge drag before the system took it, so the drawer opened and
/// the Back then only closed it: the tab stayed (Android 16 emulator,
/// APP-19 line 4). Where the system has a back-gesture inset on the
/// drawer's side the drawer no longer opens by an edge drag; History opens
/// from its button.
/// iOS, desktop and 3-button navigation (no inset) keep the drag.
void main() {
  // The fonts a phone draws with (support/real_fonts.dart), so the 411 px
  // bar holds Chat, Draw and Call as on a phone (the test font's wide glyphs
  // leave room for three buttons only).
  setUpAll(loadRealFonts);

  Future<void> pumpApp(
    WidgetTester tester, {
    required double backGestureInset,
    Size size = const Size(411, 914),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.systemGestureInsets = FakeViewPadding(
      left: backGestureInset,
      right: backGestureInset,
      bottom: 24,
    );
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    await SettingsRepo(db).setString(
      'nav.bar.config',
      jsonEncode({
        'visible': ['chat', 'draw', 'call', 'translate', 'settings'],
        'hidden': <String>[],
      }),
    );
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
  }

  /// The bar's button for [id].
  Finder barButton(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  /// A quick swipe in from the left edge, as a Back gesture is.
  Future<bool> edgeSwipeOpensDrawer(WidgetTester tester) async {
    await tester.flingFrom(const Offset(2, 450), const Offset(300, 0), 2000);
    await tester.pumpAndSettle();
    final open = find.byType(Drawer).evaluate().isNotEmpty;
    if (open) {
      await tester.tapAt(const Offset(400, 450));
      await tester.pumpAndSettle();
    }
    return open;
  }

  for (final tab in ['Chat', 'Draw', 'Call']) {
    testWidgets('on Android with gesture navigation a quick edge swipe on '
        '$tab\'s tab leaves History closed; its button opens it', (
      tester,
    ) async {
      await pumpApp(tester, backGestureInset: 30);
      if (tab != 'Chat') {
        await tester.tap(barButton(tab.toLowerCase()));
        await tester.pumpAndSettle();
      }
      expect(await edgeSwipeOpensDrawer(tester), isFalse);
      await tester.tap(findTooltip('History').first);
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
    });
  }

  testWidgets('with 3-button navigation (no back-gesture inset) the edge '
      'drag still opens Draw\'s History', (tester) async {
    await pumpApp(tester, backGestureInset: 0);
    await tester.tap(barButton('draw'));
    await tester.pumpAndSettle();
    expect(await edgeSwipeOpensDrawer(tester), isTrue);
  });

  // Chat's tab: iOS's theme doesn't draw with Roboto, so its bar is narrower.
  testWidgets('on iOS the edge drag still opens Chat\'s History', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await pumpApp(tester, backGestureInset: 30);
      expect(await edgeSwipeOpensDrawer(tester), isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // A phone on its side (and a tablet) shows the side rail: the page's edge
  // is beside the rail, 76 px from the screen's edge and outside Android's
  // back-gesture zone, so the drawer keeps its edge drag there (owner,
  // 2026-11-11, APP-19.8), while a swipe from the screen's edge, over the
  // rail, is still the system's Back and opens nothing.
  for (final tab in ['Chat', 'Draw', 'Call']) {
    testWidgets('on Android with gesture navigation beside the side rail a '
        'drag from the page\'s edge opens $tab\'s History; a swipe from the '
        'screen\'s edge does not', (tester) async {
      await pumpApp(tester, backGestureInset: 30, size: const Size(844, 390));
      if (tab != 'Chat') {
        await tester.tap(barButton(tab.toLowerCase()));
        await tester.pumpAndSettle();
      }
      final divider = tester.getTopLeft(find.byType(VerticalDivider).first);
      expect(divider.dx, 76);
      expect(find.byType(Drawer), findsNothing);

      await tester.flingFrom(const Offset(2, 200), const Offset(300, 0), 2000);
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);

      await tester.dragFrom(const Offset(86, 200), const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
    });
  }
}
