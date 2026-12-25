import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A call with the canned greeting (no model wrote it, so it has no Report),
/// the learner's answer and a model's reply; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(
        id: 'a1',
        role: Role.assistant,
        text: 'Hi! What would you like to talk about today?',
      ),
      CallTurn(id: 'u1', role: Role.user, text: 'My trip to the museum.'),
      CallTurn(
        id: 'a2',
        role: Role.assistant,
        text: 'Lovely! What did you like most there?',
        modelRef: 'openai/gpt-4o',
      ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// CALL-40.1 (owner, 2026-11-12, B): the row under a tutor line is at least
/// 48 px tall with its buttons centred in it, so the greeting's Hear again,
/// which has no Report beside it, sits as far under its words as a reply's;
/// where Report goes under Hear again the row is already taller, so the
/// shortest windows are as they were (CALL-36.6).
///
/// Roboto and Noto Sans CJK SC (support/real_fonts.dart), as a phone draws
/// them: where Report wraps depends on the font.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  /// Call through the real router and shell at [route] in a [size] window
  /// with Android's bars as the view's [insets], at OS text [scale], in the
  /// OS language [locale].
  Future<void> pumpCall(
    WidgetTester tester, {
    required String route,
    required Size size,
    required FakeViewPadding insets,
    required double scale,
    required Locale locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(_Call.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go(route);
    await tester.pumpAndSettle();
  }

  /// The tutor line [id]'s words and its Hear again pill.
  (Rect words, Rect pill) line(
    WidgetTester tester,
    String id,
    AppLocalizations l10n,
  ) {
    final bubble = find.byWidgetPredicate(
      (w) => w is CallBubble && w.turn.id == id,
    );
    final words = tester.getRect(
      find.descendant(of: bubble, matching: find.byType(SelectableText)),
    );
    final pill = tester.getRect(
      find
          .ancestor(
            of: find.descendant(
              of: bubble,
              matching: find.text(l10n.callHearAgain),
            ),
            matching: find.byType(InkWell),
          )
          .first,
    );
    return (words, pill);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);

    testWidgets('a 390×844 phone: Hear again sits 12 px under the greeting, '
        'as under a reply (${locale.languageCode})', (tester) async {
      await pumpCall(
        tester,
        route: '/call',
        size: const Size(390, 844),
        insets: const FakeViewPadding(top: 24, bottom: 24),
        scale: 1,
        locale: locale,
      );
      expect(tester.takeException(), isNull);
      final (greeting, greetingPill) = line(tester, 'a1', l10n);
      final (reply, replyPill) = line(tester, 'a2', l10n);
      final report = tester.getRect(findTooltip(l10n.actionReport).first);
      expect(report.size.height, 48);
      expect(
        report.center.dy,
        moreOrLessEquals(replyPill.center.dy, epsilon: 0.5),
        reason: 'Hear again centred beside Report',
      );
      expect(
        replyPill.top - reply.bottom,
        moreOrLessEquals(12, epsilon: 0.5),
        reason: 'the reply\'s pill under its words',
      );
      expect(
        greetingPill.top - greeting.bottom,
        moreOrLessEquals(replyPill.top - reply.bottom, epsilon: 0.5),
        reason: 'the greeting\'s pill as far under its words as a reply\'s',
      );
    });

    for (final scale in const [1.0, 2.0]) {
      testWidgets('a 295×320 split with a 32 px cutout at ×${scale.toInt()}: '
          'Report still goes right under Hear again, the row no taller '
          '(${locale.languageCode}, guard)', (tester) async {
        await pumpCall(
          tester,
          route: '/tools/call',
          size: const Size(295, 320),
          insets: const FakeViewPadding(left: 32),
          scale: scale,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final (reply, pill) = line(tester, 'a2', l10n);
        final report = tester.getRect(findTooltip(l10n.actionReport).first);
        expect(report.top, greaterThan(pill.bottom), reason: 'Report under');
        // The row starts 4 px under the words and keeps CALL-36.6's 4 px
        // between its runs: no room added above, between or below.
        expect(pill.top - reply.bottom, moreOrLessEquals(4, epsilon: 0.5));
        expect(report.top - pill.bottom, moreOrLessEquals(4, epsilon: 0.5));
        final row = tester.getRect(
          find
              .ancestor(
                of: findTooltip(l10n.actionReport).first,
                matching: find.byType(Wrap),
              )
              .first,
        );
        expect(row.top, moreOrLessEquals(pill.top, epsilon: 0.5));
        expect(row.bottom, moreOrLessEquals(report.bottom, epsilon: 0.5));
      });
    }
  }
}
