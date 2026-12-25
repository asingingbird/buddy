import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _circle = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_PhaseIndicator',
);

/// Call on its tab, through the real router and shell, in a [size] phone
/// window under Android's 24 px status bar and over its 24 px gesture bar, in
/// the OS language [locale]; its call listening after the greeting, then
/// paused by hiding Buddy.
Future<CallHarness> _hidePausedCall(
  WidgetTester tester, {
  required Size size,
  required Locale locale,
}) async {
  // Chinese is offered with a cloud read-aloud model (owner, REG-196.8).
  final h = CallHarness(l10n: lookupAppLocalizations(locale))
    ..speech.cloudTtsOverride = true;
  addTearDown(() async {
    h.container.dispose();
    await h.db.close();
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  const bars = FakeViewPadding(top: 24, bottom: 24);
  tester.view.padding = bars;
  tester.view.viewPadding = bars;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.localesTestValue = [locale];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  FlutterSecureStorage.setMockInitialValues({});
  await tester.runAsync(() => markPrivacyNoticeSeen(h.db));
  await tester.pumpWidget(
    UncontrolledProviderScope(container: h.container, child: const BuddyApp()),
  );
  await _settle(tester, () => false, rounds: 5);
  h.container.read(routerProvider).go('/call');
  await _settle(tester, () => h.state.phase == CallPhase.listening);
  expect(h.speech.listens, 1);
  await _lifecycle(tester, [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
  ]);
  await _lifecycle(tester, [
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);
  expect(h.ctl.pausedByHide, isTrue);
  return h;
}

Future<void> _settle(
  WidgetTester tester,
  bool Function() done, {
  int rounds = 50,
}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }
}

Future<void> _lifecycle(
  WidgetTester tester,
  List<AppLifecycleState> states,
) async {
  states.forEach(tester.binding.handleAppLifecycleStateChanged);
  await tester.pump();
}

/// Options → Language → [language], then the sheet closed.
Future<void> _changeLanguage(
  WidgetTester tester,
  CallHarness h,
  String language,
) async {
  final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
  // Captioned on a phone; an icon with its tooltip on a phone on its side.
  final caption = find.text(l10n.chatOptions);
  await tester.tap(
    caption.evaluate().isEmpty ? findTooltip(l10n.chatOptions) : caption,
  );
  await tester.pump(const Duration(milliseconds: 800));
  await tester.ensureVisible(find.text(l10n.callLanguage));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.text(l10n.callLanguage));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 800));
  // The list builds its rows as they scroll in; a short window starts with
  // Chinese below the fold.
  final row = find.descendant(
    of: find.byType(ListTile),
    matching: find.text(callLanguageLabel(l10n, language)),
  );
  await tester.scrollUntilVisible(
    row,
    40,
    scrollable: find
        .descendant(
          of: find.byType(TabBarView),
          matching: find.byType(Scrollable),
        )
        .last,
  );
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(row);
  await _settle(tester, () => h.state.language == language);
  // Close the sheet; its own mute is lifted as it goes.
  Navigator.of(tester.element(find.byType(TabBarView))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  // CALL-32 line 9: after Buddy was hidden, a Language change in Options
  // started the new session at once, its greeting spoken and the microphone
  // open when the sheet closed. A hide-paused call waits for a tap (CALL-32.2).
  testWidgets('AndChk19Call C2: a Language change on a hide-paused call keeps '
      'it paused in the new language until Tap to resume', (tester) async {
    // Chinese is offered with a cloud read-aloud model (owner, REG-196.8).
    final h = CallHarness()..speech.cloudTtsOverride = true;
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
    }

    Future<void> lifecycle(List<AppLifecycleState> states) async {
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
      await tester.pump();
    }

    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.speech.listens, 1);
    final greetings = h.speech.spoken;
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await lifecycle([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(h.ctl.pausedByHide, isTrue);

    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text(l10n.callLanguage));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(l10n.callLanguage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text(l10n.callLanguageChinese));
    await settle(() => h.state.language == 'zh');
    // Close the sheet; its own mute is lifted as it goes.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await settle(() => h.speech.listens > 1 || h.speech.spoken > greetings);

    expect(h.state.language, 'zh');
    expect(h.state.turns, isEmpty, reason: 'a new session for the language');
    expect(h.state.phase, CallPhase.paused);
    expect(h.ctl.pausedByHide, isTrue);
    expect(h.state.muted, isFalse);
    expect(h.speech.listens, 1, reason: 'the microphone waits for a tap');
    expect(h.speech.spoken, greetings, reason: 'nothing is said before it');
    expect(findTooltip(l10n.callTapToResume), findsOneWidget);

    await tester.tap(findTooltip(l10n.callTapToResume));
    await settle(() => h.state.phase == CallPhase.listening);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.spoken, greaterThan(greetings), reason: 'it greets');
    expect(h.speech.spokenLocales.last, 'zh');
    expect(h.speech.listens, 2);
    await tester.pumpWidget(const SizedBox());
  });

  // CALL-55 line 2: a Language picked while the call opening Call started is
  // still starting (its checks pending) built the new call idle, waiting for
  // a tap: the screen restarted only a live call. A call still starting
  // starts again in the language picked, as a live one does and as a level
  // change across Free talk does (owner, 2026-11-25, REG-312.2 A).
  testWidgets('CALL-55 line 2: a Language picked while the call is still '
      'starting starts the call in that language', (tester) async {
    // Chinese is offered with a cloud read-aloud model (owner, REG-196.8).
    final h = CallHarness()..speech.cloudTtsOverride = true;
    addTearDown(() async {
      h.container.dispose();
      await h.db.close();
    });
    // Opening Call starts a call; it waits here at the speech check.
    h.speech.liveAvailabilityGate = Completer<void>();
    await tester.binding.setSurfaceSize(const Size(600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await _settle(tester, () => h.state.starting);
    expect(h.state.starting, isTrue);
    expect(h.state.active, isFalse);

    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text(l10n.callLanguage));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(l10n.callLanguage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text(l10n.callLanguageChinese));
    await _settle(tester, () => h.state.language == 'zh', rounds: 10);
    h.speech.liveAvailabilityGate!.complete();
    await _settle(tester, () => h.state.phase == CallPhase.listening);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await _settle(tester, () => h.state.phase == CallPhase.listening);

    expect(h.state.language, 'zh');
    expect(
      h.state.phase,
      CallPhase.listening,
      reason: 'the call that was starting goes on in the language picked',
    );
    expect(h.speech.spokenLocales, ['zh'], reason: 'one greeting, in zh');
    expect(h.speech.listens, 1);
    expect(h.state.muted, isFalse, reason: "the sheet's mute is lifted");
    await tester.pumpWidget(const SizedBox());
  });

  // IMP-13 A (owner, 2026-11-12): that new session's page has no turns, and
  // it was blank, since the empty-call hint showed only for an idle call. The
  // tap starts it with its greeting, so it shows the same hint an idle new
  // call does, where the conversation will be.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (size, beside) in const [
      (Size(390, 844), false),
      (Size(568, 320), true),
    ]) {
      final where =
          '${size.width.toInt()}×${size.height.toInt()} '
          '(${locale.languageCode})';
      testWidgets('IMP-13 $where: the new call a Language change keeps paused '
          'shows Tap the circle to start the call', (tester) async {
        final h = await _hidePausedCall(tester, size: size, locale: locale);
        final l10n = lookupAppLocalizations(locale);
        expect(find.text(l10n.callEmptyHint), findsNothing);
        final other = h.state.language == 'zh' ? 'en' : 'zh';
        await _changeLanguage(tester, h, other);

        expect(h.state.language, other);
        expect(h.state.turns, isEmpty, reason: 'a new session');
        expect(h.state.phase, CallPhase.paused);
        expect(h.ctl.pausedByHide, isTrue);
        final hint = find.text(l10n.callEmptyHint);
        expect(hint, findsOneWidget);
        final text = tester.getRect(hint);
        final circle = tester.getRect(_circle);
        final screen = tester.getRect(find.byType(CallScreen));
        final bar = tester.getRect(
          find
              .descendant(
                of: find.byType(CallScreen),
                matching: find.byType(AppBar),
              )
              .first,
        );
        // Under Call's bar, inside its body.
        expect(text.top, greaterThanOrEqualTo(bar.bottom));
        expect(screen.contains(text.bottomRight), isTrue);
        if (beside) {
          // Beside the circle on a phone on its side.
          expect(text.right, lessThanOrEqualTo(circle.left));
          expect(text.center.dy, closeTo(circle.center.dy, circle.height / 2));
        } else {
          // Between the bar and the circle on a phone.
          expect(text.bottom, lessThanOrEqualTo(circle.top));
          expect(text.center.dx, closeTo(screen.center.dx, 1));
        }
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('IMP-13 $where: a paused call with turns shows them, '
          'not the hint', (tester) async {
        final h = await _hidePausedCall(tester, size: size, locale: locale);
        final l10n = lookupAppLocalizations(locale);
        expect(h.state.phase, CallPhase.paused);
        expect(h.state.turns, isNotEmpty, reason: 'its greeting');
        expect(find.text(l10n.callEmptyHint), findsNothing);
        expect(find.byType(CallBubble), findsWidgets);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
