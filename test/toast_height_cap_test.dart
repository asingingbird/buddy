import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// APP-19 line 5 (Android 15 emulator, 320×568 dp, OS text ×2, Text
/// size 20): the "No voice-input model installed…" warning grew from under
/// the model bar past the window's foot, its sentence cut and its buttons
/// below the window, out of reach. A toast is now as tall as the window's
/// safe area below its place allows (the status bar, the gesture bar and an
/// on-screen keyboard left out), its message scrolls in that, and Dismiss
/// (and Undo) always show; where that room can't hold one line of the
/// message and them (a phone on its side with the keyboard up) the toast
/// rises over the bar as far as it must. Every toast is this one widget, so
/// the Undo, error and other warnings get the same. Since 2026-11-13 (TOAST-2
/// A) a saved toast has no View or Download: tapping it opens the centre.
///
/// The fonts a phone draws with (support/real_fonts.dart): the toast's lines
/// are theirs.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  const gestureBar = 24.0;

  late ProviderContainer container;

  /// The app on Chat in a [size] window between a status bar and a gesture
  /// bar, at OS text [scale], Buddy's Text size [textSize], in [locale].
  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    required double scale,
    required double textSize,
    required Locale locale,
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
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(textSize),
    );
    await tester.pumpAndSettle();
  }

  /// The tapped mic's warning, as Chat, Draw, Translate and Call raise it,
  /// without its short text: the toast's layout at its longest message.
  Future<AppLocalizations> raiseMissingSpeech(
    WidgetTester tester,
    Locale locale,
  ) async {
    final l10n = lookupAppLocalizations(locale);
    container
        .read(notificationServiceProvider.notifier)
        .missingSpeechInput(l10n.voiceNoInputModelRemedy);
    await tester.pumpAndSettle();
    return l10n;
  }

  /// [finder]'s rect lies inside the window's room: below the status bar and
  /// above [foot].
  void expectInRoom(WidgetTester tester, Finder finder, double foot) {
    expect(finder, findsOneWidget);
    final rect = tester.getRect(finder);
    expect(rect.top, greaterThanOrEqualTo(statusBar - 0.01));
    expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
  }

  /// The toast's message scroll view.
  Finder messageScroll(String message) =>
      find.ancestor(of: find.text(message), matching: find.byType(Scrollable));

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    testWidgets('320×568, ×2, Text size 20 ($lang): the missing-model '
        'warning stays in the window, Dismiss shows, and a tap opens '
        'Notifications', (tester) async {
      await pumpApp(
        tester,
        size: const Size(320, 568),
        scale: 2,
        textSize: 20,
        locale: locale,
      );
      final l10n = await raiseMissingSpeech(tester, locale);
      const foot = 568 - gestureBar;
      expectInRoom(tester, findTooltip(l10n.actionDismiss), foot);
      expect(find.text(l10n.modelActionDownload), findsNothing);
      expect(find.text(l10n.actionView), findsNothing);
      // The sentence the window can't hold whole scrolls to its end.
      final scroll = messageScroll(l10n.voiceNoInputModelRemedy);
      expect(scroll, findsOneWidget);
      final position = tester.state<ScrollableState>(scroll).position;
      expect(position.maxScrollExtent, greaterThan(0));
      // The toast is one tap target: it opens the centre and goes.
      await tester.tap(find.text(l10n.voiceNoInputModelRemedy));
      await tester.pumpAndSettle();
      expect(find.byType(NotificationsScreen), findsOneWidget);
      expect(messageScroll(l10n.voiceNoInputModelRemedy), findsNothing);
    });
  }

  testWidgets('568×320 with the keyboard up, ×2, Text size 20: the warning '
      'rises over the bar and Dismiss sits above the keyboard', (tester) async {
    const locale = Locale('en');
    await pumpApp(
      tester,
      size: const Size(568, 320),
      scale: 2,
      textSize: 20,
      locale: locale,
    );
    // A landscape Gboard as buddy_e6 measured it (its top at 110 dp), as
    // Android hands it over: the gesture bar it covers leaves padding but
    // not viewPadding.
    const keyboard = 210.0;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pumpAndSettle();
    final l10n = await raiseMissingSpeech(tester, locale);
    const foot = 320 - keyboard;
    expectInRoom(tester, findTooltip(l10n.actionDismiss), foot);
    expectInRoom(tester, messageScroll(l10n.voiceNoInputModelRemedy), foot);
  });

  testWidgets('568×320 with the keyboard up, ×2, Text size 20: a long Undo '
      'toast keeps Undo and Dismiss above the keyboard', (tester) async {
    const locale = Locale('en');
    await pumpApp(
      tester,
      size: const Size(568, 320),
      scale: 2,
      textSize: 20,
      locale: locale,
    );
    const keyboard = 210.0;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(locale);
    const message =
        'Removed “Multilingual Research & Technical Translation Assistant” '
        'from your agents.';
    container
        .read(notificationServiceProvider.notifier)
        .flashUndo(message, onUndo: () {});
    await tester.pumpAndSettle();
    const foot = 320 - keyboard;
    expectInRoom(tester, find.text(l10n.actionUndo), foot);
    expectInRoom(tester, findTooltip(l10n.actionDismiss), foot);
    expectInRoom(tester, messageScroll(message), foot);
  });

  testWidgets('a roomy phone keeps a short toast where it was, below the '
      'bar, whole', (tester) async {
    const locale = Locale('en');
    await pumpApp(
      tester,
      size: const Size(411, 914),
      scale: 1,
      textSize: 14,
      locale: locale,
    );
    final appBar = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.byType(AppBar),
    );
    final barBottom = tester.getRect(appBar).bottom;
    final l10n = await raiseMissingSpeech(tester, locale);
    final message = find.text(l10n.voiceNoInputModelRemedy);
    final rect = tester.getRect(message);
    expect(rect.top, greaterThan(barBottom));
    // Whole: nothing scrolls, and nothing cuts it to a number of lines.
    final position = tester
        .state<ScrollableState>(messageScroll(l10n.voiceNoInputModelRemedy))
        .position;
    expect(position.maxScrollExtent, 0);
    expect(
      tester.widget<Text>(message).maxLines,
      isNull,
      reason: 'nothing cuts it to a number of lines',
    );
    expectInRoom(tester, findTooltip(l10n.actionDismiss), 914 - gestureBar);
  });
}
