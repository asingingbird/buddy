import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// SET-28 (owner, 2026-11-10): Settings › Navigation bar starts with the tools
/// in your bar list that the bar has no room for (the shell shows them under
/// Tools), each with −, so every tool is in exactly one place on the page and
/// each tool on your bar can be taken off there.
///
/// Its own file: the bar's room depends on the font, so this file draws the
/// app's text in the fonts a phone does, Roboto and Noto Sans CJK SC, whose
/// Chinese characters are a full em wide (support/real_fonts.dart), and they
/// stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  /// The app (real router and shell) with Settings › Navigation bar pushed
  /// over it, in a [size] window under a 24 px status bar, at OS text [scale],
  /// in the OS language [locale]. The saved bar is Chat, Draw, Call, Translate
  /// and Settings: the first-launch bar before APP-19.1, which a saved bar
  /// keeps.
  Future<ProviderContainer> pumpEditor(
    WidgetTester tester, {
    required Size size,
    double scale = 1.0,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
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
    unawaited(container.read(routerProvider).push('/settings/navigation'));
    await tester.pumpAndSettle();
    return container;
  }

  Finder inEditor(Finder matching) => find.descendant(
    of: find.byType(NavigationSettingsScreen),
    matching: matching,
  );

  /// The preview's buttons, in order.
  List<String> barIds(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      inEditor(find.byType(NavRailButton)),
    ))
      b.item.id,
  ];

  /// The scrolling page of tool tiles beside or above the bar.
  Finder page() => find
      .descendant(
        of: inEditor(find.byType(ListView)),
        matching: find.byType(Scrollable),
      )
      .first;

  /// Every tool tile on the page, by id and badge, top to bottom. The page
  /// builds only the tiles near the screen, so this scrolls it through, then
  /// back to the top.
  Future<Map<(String, IconData?), ToolTile>> pageTiles(
    WidgetTester tester,
  ) async {
    final position = tester.state<ScrollableState>(page()).position;
    final seen = <(String, IconData?), ToolTile>{};
    for (var at = 0.0; ; at += position.viewportDimension / 2) {
      position.jumpTo(math.min(at, position.maxScrollExtent));
      await tester.pump();
      for (final t in tester.widgetList<ToolTile>(
        inEditor(find.byType(ToolTile)),
      )) {
        seen[(t.dest.id, t.badgeIcon)] = t;
      }
      if (at >= position.maxScrollExtent) break;
    }
    position.jumpTo(0);
    await tester.pump();
    return seen;
  }

  /// The tiles with [badge]: − for the tools listed first, which the bar has
  /// no room for; + for the tools off the bar.
  Future<List<String>> tileIds(WidgetTester tester, IconData badge) async => [
    for (final (id, b) in (await pageTiles(tester)).keys)
      if (b == badge) id,
  ];

  Future<ToolTile> gridTileOf(WidgetTester tester, String id) async =>
      (await pageTiles(tester))[(id, Icons.add)]!;

  Future<void> expectEveryToolOnce(WidgetTester tester) async {
    final bar = barIds(tester);
    final noRoom = await tileIds(tester, Icons.remove);
    final grid = await tileIds(tester, Icons.add);
    for (final d in navRegistry) {
      if (d.id == 'tools') continue;
      expect(
        [...bar, ...noRoom, ...grid].where((id) => id == d.id),
        hasLength(1),
        reason:
            '${d.id} on the bar $bar, listed first $noRoom, in the grid '
            '$grid',
      );
    }
  }

  /// The "−" that takes [id] off the bar, on its bar button or its tile.
  Finder minusOf(String id) {
    final onBar = inEditor(
      find.descendant(
        of: find.byKey(ValueKey('bar_$id')),
        matching: find.byIcon(Icons.remove),
      ),
    );
    if (onBar.evaluate().isNotEmpty) return onBar;
    return inEditor(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) =>
              w is ToolTile && w.dest.id == id && w.badgeIcon == Icons.remove,
        ),
        matching: find.byIcon(Icons.remove),
      ),
    );
  }

  /// Takes every tool on the bar off, the ones listed first before the
  /// others, each through its own "−", checking after each that every tool
  /// is in exactly one place.
  Future<void> takeEveryToolOff(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    List<String> removable() => [
      for (final id in container.read(navConfigProvider).visible)
        if (navDestinationOf(id)!.removable) id,
    ];
    while (removable().isNotEmpty) {
      final id = [
        ...await tileIds(tester, Icons.remove),
        ...removable(),
      ].firstWhere(removable().contains);
      final minus = minusOf(id);
      await tester.scrollUntilVisible(minus, 100, scrollable: page());
      expect(minus, findsOneWidget, reason: '$id has a −');
      await tester.tap(minus);
      await tester.pumpAndSettle();
      expect(container.read(navConfigProvider).visible, isNot(contains(id)));
      expect(
        await tileIds(tester, Icons.add),
        contains(id),
        reason: '$id joined the grid',
      );
      await expectEveryToolOnce(tester);
    }
    expect(container.read(navConfigProvider).visible, ['chat', 'settings']);
    expect(tester.takeException(), isNull);
  }

  testWidgets('SET-28: on a 390x844 phone in English, Translate, which the '
      'bar has no room for, is listed first with −; taking it off gives OCR, '
      'Weather, Scribe, Lookup and Convert their +, and every tool on the bar '
      'can be taken off', (tester) async {
    final container = await pumpEditor(tester, size: const Size(390, 844));

    expect(barIds(tester), ['chat', 'draw', 'call', 'tools', 'settings']);
    expect(await tileIds(tester, Icons.remove), ['translate']);
    await expectEveryToolOnce(tester);

    await tester.tap(minusOf('translate'));
    await tester.pumpAndSettle();

    expect(await tileIds(tester, Icons.remove), isEmpty);
    expect(barIds(tester), ['chat', 'draw', 'call', 'tools', 'settings']);
    // Scribe and Lookup are 'summarize' and 'dictionary'.
    for (final id in ['ocr', 'weather', 'summarize', 'dictionary', 'convert']) {
      final tile = await gridTileOf(tester, id);
      expect(tile.onBadgeTap, isNotNull, reason: '$id has +');
    }
    expect((await gridTileOf(tester, 'translate')).onBadgeTap, isNull);
    await expectEveryToolOnce(tester);

    await takeEveryToolOff(tester, container);
  });

  testWidgets('SET-28: on a 375x667 phone in Chinese, 翻译 is listed first with '
      '−, and every tool on the bar can be taken off', (tester) async {
    final container = await pumpEditor(
      tester,
      size: const Size(375, 667),
      locale: const Locale('zh'),
    );

    expect(barIds(tester), ['chat', 'draw', 'call', 'tools', 'settings']);
    expect(await tileIds(tester, Icons.remove), ['translate']);
    await expectEveryToolOnce(tester);

    await takeEveryToolOff(tester, container);
  });

  testWidgets('SET-28 beside the side rail: at OS text ×2 on a 640x360 phone '
      'on its side the preview is the shell\'s rail (APP-18), Draw, Call and '
      'Translate are listed first with −, and every tool on the bar can be '
      'taken off', (tester) async {
    final container = await pumpEditor(
      tester,
      size: const Size(640, 360),
      scale: 2,
    );

    expect(barIds(tester), ['chat', 'tools', 'settings']);
    expect(await tileIds(tester, Icons.remove), ['draw', 'call', 'translate']);
    await expectEveryToolOnce(tester);
    expect(tester.takeException(), isNull);

    await takeEveryToolOff(tester, container);
  });
}
