import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A call ending in a tutor line a model wrote, so Hear again and Report
/// show under it; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(id: 'u1', role: Role.user, text: 'My trip to the museum.'),
      CallTurn(
        id: 'a1',
        role: Role.assistant,
        text: 'Lovely! What did you like most there?',
        modelRef: 'openai/gpt-4o',
      ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// CALL-36.6 (owner, 2026-11-11, C): in the shortest windows at OS text ×2,
/// where the circle sits beside the conversation, Hear again under a tutor
/// line was cut to “Hear a…” / 再听… or to its icon. Report now moves under
/// it where the two don't fit side by side, and its label wraps between its
/// words, a word wider than the pill drawn smaller (DESIGN.md §7): whole in
/// every window, in English and Chinese.
///
/// Its own file: where a label runs out of room depends on the font, so this
/// file draws the app's text in the fonts a phone does, Roboto and Noto Sans
/// CJK SC (support/real_fonts.dart), and they stay loaded for every test here.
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

  /// The transcript's viewport.
  Rect viewport(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(FollowingListView<CallTurn>),
          matching: find.byType(Scrollable),
        )
        .first,
  );

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (name, route, size, insets, scale) in const [
      (
        'a 360×300 split under a 35 px status bar',
        '/call',
        Size(360, 300),
        FakeViewPadding(top: 35),
        2.0,
      ),
      (
        'a 320×278 split under a 32 px status bar',
        '/call',
        Size(320, 278),
        FakeViewPadding(top: 32),
        2.0,
      ),
      (
        'a 295×320 split with a 32 px cutout on its left',
        '/tools/call',
        Size(295, 320),
        FakeViewPadding(left: 32),
        2.0,
      ),
      (
        'a 390×844 phone',
        '/call',
        Size(390, 844),
        FakeViewPadding(top: 24, bottom: 24),
        1.0,
      ),
    ]) {
      testWidgets('CALL-36.6: in $name at ×${scale.toInt()} Hear again is '
          'whole, its words never split, and Report beside or under it '
          '(${locale.languageCode})', (tester) async {
        await pumpCall(
          tester,
          route: route,
          size: size,
          insets: insets,
          scale: scale,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final l10n = lookupAppLocalizations(locale);
        final label = find.text(l10n.callHearAgain);
        expect(label, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: label, matching: find.byType(RichText)),
        );
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: 'Hear again is cut',
        );
        // Laid out whole: every word drawn inside the label's box, and an
        // English word on one line (Chinese may break between any two
        // characters).
        final text = paragraph.text.toPlainText();
        expect(text, l10n.callHearAgain);
        final en = locale.languageCode == 'en';
        var start = 0;
        for (final word in en ? text.split(' ') : [text]) {
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: start + word.length),
          );
          expect(boxes, isNotEmpty);
          // Within half a pixel: a centred line as wide as the label is
          // placed to a fraction of a pixel.
          for (final box in boxes) {
            expect(box.left, greaterThanOrEqualTo(-0.5));
            expect(
              box.right,
              lessThanOrEqualTo(paragraph.size.width + 0.5),
              reason: '“$word” runs out of the label: $box',
            );
          }
          if (en) {
            expect(
              boxes.map((b) => b.top.roundToDouble()).toSet(),
              hasLength(1),
              reason: '“$word” is split',
            );
          }
          start += word.length + 1;
        }
        // The pill, and the label drawn in it, inside the conversation.
        final transcript = viewport(tester);
        final pill = tester.getRect(
          find.ancestor(of: label, matching: find.byType(InkWell)).first,
        );
        final drawn = tester.getRect(
          find.descendant(of: label, matching: find.byType(RichText)),
        );
        expect(pill.left, greaterThanOrEqualTo(transcript.left - 0.01));
        expect(pill.right, lessThanOrEqualTo(transcript.right + 0.01));
        expect(drawn.left, greaterThanOrEqualTo(pill.left - 0.01));
        expect(drawn.right, lessThanOrEqualTo(pill.right + 0.01));
        // Report beside it, or under it where the two don't fit side by side.
        final report = tester.getRect(findTooltip(l10n.actionReport).first);
        expect(report.overlaps(pill), isFalse);
        expect(report.right, lessThanOrEqualTo(transcript.right + 0.01));
        if (scale == 1.0) {
          expect(report.center.dy, moreOrLessEquals(pill.center.dy));
        }
      });
    }
  }
}
