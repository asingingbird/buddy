import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// Round 78, AGT-47 line 7: the Workshop's "needs a model that can use tools"
/// page fits or scrolls in a short window, its Providers & models button
/// whole above the navigation bar and reachable by a tap, as Chat's setup.
///
/// The real app and shell, a chat model without tools, Android's bars as
/// view padding.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final size in const [
    Size(430, 390),
    Size(430, 410),
    Size(430, 440),
    Size(360, 390),
    Size(360, 420),
    Size(360, 460),
    Size(520, 390),
    Size(520, 440),
    // Where it always fit.
    Size(390, 844),
    Size(844, 390),
  ]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()}: no overflow, '
        'the button reachable', (tester) async {
      const padding = FakeViewPadding(top: 24, bottom: 24);
      final c = await pumpApp(tester, size: size, padding: padding);
      await go(tester, c, '/workshop');
      expect(tester.takeException(), isNull);

      final button = find.byType(ModelSetupButton);
      expect(button, findsOneWidget);
      final rect = tester.getRect(button);
      expect(rect.top, greaterThanOrEqualTo(padding.top - 0.5));
      expect(rect.bottom, lessThanOrEqualTo(size.height - padding.bottom));
      // A tap at its centre lands on it.
      final result = HitTestResult();
      tester.binding.hitTestInView(result, rect.center, tester.view.viewId);
      final inButton = {
        for (final e
            in find
                .descendant(
                  of: button,
                  matching: find.byWidgetPredicate((_) => true),
                )
                .evaluate())
          e.renderObject,
      };
      expect(
        result.path.any((e) => inButton.contains(e.target)),
        isTrue,
        reason: 'the tap at ${rect.center} reaches the button',
      );
    });
  }
}
