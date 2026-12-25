import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// A phone on its side with the on-screen keyboard up: the side rail is
/// planned on the window without the keyboard and sits under it, as the
/// bottom bar does in portrait, so its squares keep the size APP-18 and
/// APP-19.3 give them; only the page beside it gives way to the keyboard.
///
/// Before, the rail was planned in what the keyboard left (about 100 px at
/// 914x411 with a 255 px keyboard), so Chat, Tools and Settings shared it in
/// 25 px squares and each overflowed (emulator: 27 dp squares, "BOTTOM
/// OVERFLOWED").
///
/// The fonts a phone draws with (support/real_fonts.dart): the squares are
/// sized for their labels.
void main() {
  setUpAll(loadRealFonts);

  /// The app on Chat in a [size] window under a [statusBar] and above a
  /// 24 px gesture bar, at OS text [scale], in [locale]. The saved bar is
  /// Chat, Draw, Call, Translate and Settings.
  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    required double statusBar,
    double scale = 1.0,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: statusBar, bottom: 24);
    tester.view.viewPadding = FakeViewPadding(top: statusBar, bottom: 24);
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

  /// Opens an on-screen keyboard [height] tall for Chat's message box. As on
  /// Android, the gesture bar it covers leaves `padding` but not
  /// `viewPadding`.
  Future<void> openKeyboard(
    WidgetTester tester, {
    required double statusBar,
    required double height,
  }) async {
    await tester.tap(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      ),
    );
    tester.view.padding = FakeViewPadding(top: statusBar);
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  /// Each rail button's id and highlight box, top to bottom.
  List<(String, Rect)> rail(WidgetTester tester) => [
    for (final element in find.byType(NavRailButton).evaluate())
      (
        (element.widget as NavRailButton).item.id,
        tester.getRect(
          find.descendant(
            of: find.byWidget(element.widget),
            matching: find.byType(InkWell),
          ),
        ),
      ),
  ];

  for (final scenario in const [
    // A Pixel 7 on its side with Gboard (buddy_e3, measured).
    (Size(914, 411), 28.0, 261.0),
    // A 360 dp phone on its side with Gboard.
    (Size(640, 360), 28.0, 235.0),
  ]) {
    final (size, statusBar, keyboard) = scenario;
    for (final (scale, locale) in const [
      (1.0, Locale('en')),
      (2.0, Locale('en')),
      (2.0, Locale('zh')),
    ]) {
      testWidgets('a ${size.width.toInt()}x${size.height.toInt()} phone on '
          'its side at OS text ×$scale (${locale.languageCode}) keeps its rail '
          'as it is under a ${keyboard.toInt()} px keyboard', (tester) async {
        await pumpApp(
          tester,
          size: size,
          statusBar: statusBar,
          scale: scale,
          locale: locale,
        );
        final before = rail(tester);
        expect(before.map((b) => b.$1), contains('chat'));

        await openKeyboard(tester, statusBar: statusBar, height: keyboard);
        expect(tester.takeException(), isNull);
        // The same buttons in the same squares at the same places: the
        // lower ones under the keyboard, as the bottom bar is in portrait.
        expect(rail(tester), before);

        tester.view.resetViewInsets();
        tester.view.padding = FakeViewPadding(top: statusBar, bottom: 24);
        await tester.pumpAndSettle();
        expect(rail(tester), before);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
