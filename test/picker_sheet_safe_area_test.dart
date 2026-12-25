import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/shell.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// A picker sheet stays inside the safe area: below the status bar and, with
/// its rows, above the shell's bottom bar or the system navigation.
///
/// buddy_e5 (XC-41 line 22, 2026-11-11), 568×320 at OS text ×2, no keyboard:
/// Chat's model picker rose under the status bar. Its room was worked out
/// from the window, but under the shell the sheet's Navigator ends at the
/// bottom bar, so the sheet was cut to the Navigator's height and its top
/// reached the window's.
///
/// Every picker opens through [showAppPickerSheet]; a list of rows stands in
/// for their content, in the full-height and the fit-content shapes. The
/// real app's shell, under a 24 px status bar and above a 24 px gesture bar.
/// The fonts a phone draws with (support/real_fonts.dart).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  const gestureBar = 24.0;

  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    required double scale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    tester.view.viewPadding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
  }

  Widget rows(BuildContext _) => ListView(
    shrinkWrap: true,
    children: [for (var i = 0; i < 30; i++) ListTile(title: Text('Row $i'))],
  );

  /// Opens a sheet from [context] and checks it against the safe area: the
  /// sheet, drag handle included, below the status bar, and the rows' last
  /// visible pixel above whatever ends the page at the bottom.
  Future<void> expectInsideSafeArea(
    WidgetTester tester,
    BuildContext context, {
    required Size size,
    required bool fitContent,
    required String where,
  }) async {
    final bar = bottomNavBarHeightOf(context);
    // The bottom bar includes the gesture bar under it; without one the
    // system navigation ends the page.
    final bottom = size.height - (bar > 0 ? bar : gestureBar);
    unawaited(
      showAppPickerSheet<void>(
        context: context,
        fitContent: fitContent,
        builder: rows,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final sheet = tester.getRect(find.byType(BottomSheet));
    expect(
      sheet.top,
      greaterThanOrEqualTo(statusBar - 0.01),
      reason: '$where: the sheet stays below the status bar',
    );
    final content = tester.getRect(find.byType(ListView).last);
    expect(
      content.bottom,
      lessThanOrEqualTo(bottom + 0.01),
      reason: '$where: the rows stay above the bottom bar / navigation',
    );
    expect(
      sheet.bottom,
      lessThanOrEqualTo(size.height + 0.01),
      reason: '$where: the sheet ends on screen',
    );
    expect(tester.getRect(find.byType(AppPickerSheet)).height, greaterThan(0));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(568, 320), Size(640, 360), Size(390, 844)]) {
    final window = '${size.width.toInt()}×${size.height.toInt()}';
    for (final scale in const [1.0, 2.0]) {
      for (final fitContent in const [false, true]) {
        final shape = fitContent ? 'fit-content' : 'full-height';
        testWidgets('$window at ×${scale.toInt()}: a $shape picker opened '
            'under the shell and one on a pushed route stay inside the safe '
            'area', (tester) async {
          await pumpApp(tester, size: size, scale: scale);
          final shellContext = tester.element(find.byType(ChatInputBar));
          await expectInsideSafeArea(
            tester,
            shellContext,
            size: size,
            fitContent: fitContent,
            where: 'under the shell',
          );

          late BuildContext pushedContext;
          unawaited(
            Navigator.of(shellContext, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  appBar: AppBar(title: const Text('Pushed')),
                  body: Builder(
                    builder: (context) {
                      pushedContext = context;
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await expectInsideSafeArea(
            tester,
            pushedContext,
            size: size,
            fitContent: fitContent,
            where: 'on a pushed route',
          );
        });
      }
    }
  }
}
