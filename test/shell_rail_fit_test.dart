import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// APP-18 (owner, 2026-11-10): the side rail shows the most buttons that fit,
/// each square as large as the widest label among them, as the bottom bar has
/// since APP-17.3, so a phone on its side at the largest text keeps Chat.
///
/// Its own file: the rail's figures depend on the font, so this file draws
/// the app's text in the fonts a phone does, Roboto and Noto Sans CJK SC,
/// whose Chinese characters are a full em wide (support/real_fonts.dart), and
/// they stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  /// The app (real router and shell) on Chat, in a [size] window under a
  /// 24 px status bar, at OS text [scale], in the OS language [locale]. The
  /// saved bar is Chat, Draw, Call, Translate and Settings: the first-launch
  /// bar before APP-19.1, which a saved bar keeps.
  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    double scale = 1.0,
    Locale locale = const Locale('en'),
    double bottomInset = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: 24, bottom: bottomInset);
    tester.view.viewPadding = FakeViewPadding(top: 24, bottom: bottomInset);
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
  }

  Finder button(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  /// The rail's buttons, top to bottom.
  List<String> railIds(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    ))
      b.item.id,
  ];

  /// The one highlight box every rail button has; fails unless they share it.
  Size square(WidgetTester tester) {
    final boxes = {
      for (final id in railIds(tester))
        tester.getSize(
          find.descendant(of: button(id), matching: find.byType(InkWell)),
        ),
    };
    expect(boxes, hasLength(1), reason: 'one box for every button: $boxes');
    expect(boxes.single.width, boxes.single.height, reason: 'a square');
    return boxes.single;
  }

  for (final scenario in const [
    (Size(844, 390), 2.35, 21.0),
    (Size(844, 390), 3.12, 21.0),
    (Size(640, 360), 3.12, 0.0),
  ]) {
    testWidgets('APP-19.3: ${scenario.$1} at OS text ×${scenario.$2} keeps '
        'three equal rail squares and shrinks only an over-wide label; '
        'the editor preview matches', (tester) async {
      await pumpApp(
        tester,
        size: scenario.$1,
        scale: scenario.$2,
        bottomInset: scenario.$3,
      );
      expect(railIds(tester), ['chat', 'tools', 'settings']);
      final box = square(tester);
      expect(
        box.width,
        moreOrLessEquals((scenario.$1.height - 24 - scenario.$3 - 16) / 3 - 8),
      );
      void labelsFit(Finder scope) {
        for (final label in ['Chat', 'Tools', 'Settings']) {
          final text = find.descendant(of: scope, matching: find.text(label));
          final fitted = find.ancestor(
            of: text,
            matching: find.byType(FittedBox),
          );
          final natural = tester.getSize(text);
          final drawn = tester.getSize(fitted.first);
          expect(
            drawn.width,
            moreOrLessEquals(natural.width.clamp(0, box.width)),
          );
          expect(
            drawn.height,
            moreOrLessEquals(
              natural.height * (box.width / natural.width).clamp(0, 1),
            ),
          );
          expect(tester.widget<Text>(text).textScaler, isNull);
          if (label != 'Settings') expect(drawn, natural);
          if (label == 'Settings') expect(drawn.width, lessThan(natural.width));
        }
      }

      labelsFit(find.byType(NavRailButton));
      unawaited(
        GoRouter.of(
          tester.element(button('settings')),
        ).push('/settings/navigation'),
      );
      await tester.pumpAndSettle();
      final preview = find.descendant(
        of: find.byType(NavigationSettingsScreen),
        matching: find.byType(NavRailButton),
      );
      expect(tester.widgetList<NavRailButton>(preview).map((b) => b.item.id), [
        'chat',
        'tools',
        'settings',
      ]);
      for (final b in tester.widgetList<NavRailButton>(preview)) {
        expect(b.size, box);
      }
      labelsFit(preview);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(640, 360), Size(844, 390)]) {
    testWidgets('APP-18: at OS text ×2 a ${size.width.toInt()}x'
        '${size.height.toInt()} phone on its side keeps Chat on the rail, lit, '
        'in squares as large as "Settings" needs', (tester) async {
      await pumpApp(tester, size: size, scale: 2);

      // Sizing every square for "Translate", which the rail doesn't show,
      // left room for Tools and Settings only.
      expect(railIds(tester), ['chat', 'tools', 'settings']);
      expect(
        tester.widget<NavRailButton>(button('chat')).item.selected,
        isTrue,
      );
      expect(square(tester).width, moreOrLessEquals(96.8, epsilon: 0.5));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('APP-18: at OS text ×1 a 640x360 rail gains Call, in 56 px '
      'squares', (tester) async {
    await pumpApp(tester, size: const Size(640, 360));

    // Squares sized for "Translate" (59 px) held Chat, Draw, Tools and
    // Settings.
    expect(railIds(tester), ['chat', 'draw', 'call', 'tools', 'settings']);
    expect(square(tester).width, 56);
  });

  testWidgets('APP-18: at OS text ×1.3 a 640x360 rail gains Draw', (
    tester,
  ) async {
    await pumpApp(tester, size: const Size(640, 360), scale: 1.3);

    expect(railIds(tester), ['chat', 'draw', 'tools', 'settings']);
  });

  for (final scale in const [1.0, 2.0]) {
    testWidgets('APP-18: in Chinese at OS text ×$scale a 640x360 rail keeps '
        'Chat, Draw, Call, Tools and Settings in 56 px squares', (
      tester,
    ) async {
      await pumpApp(
        tester,
        size: const Size(640, 360),
        scale: scale,
        locale: const Locale('zh'),
      );

      expect(railIds(tester), ['chat', 'draw', 'call', 'tools', 'settings']);
      expect(square(tester).width, 56);
    });

    testWidgets('APP-18: at OS text ×$scale a 1200x800 rail keeps all six '
        'buttons in squares as large as "Translate" needs', (tester) async {
      await pumpApp(tester, size: const Size(1200, 800), scale: scale);

      expect(railIds(tester), [
        'chat',
        'draw',
        'call',
        'translate',
        'tools',
        'settings',
      ]);
      expect(
        square(tester).width,
        moreOrLessEquals(scale == 1 ? 58.8 : 109.1, epsilon: 0.5),
      );
    });
  }
}
