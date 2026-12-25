import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The banner's icon sits in the middle of the box and grows with the UI font.
///
/// Both were got wrong at some point. Top-aligned, the icon climbed away from
/// the message as the text wrapped. Nudged downward to "optically" centre the
/// glyph, it sat 3px low on a real screen --- Flutter has already accounted
/// for the glyph's bearings by the time the icon's box is laid out, so
/// correcting again double-counts. Pinned to a fixed size, it shrank into a
/// dot beside text the user had scaled up.
void main() {
  const message =
      'App-wide preferences that shape how Buddy looks and behaves.';

  Future<void> pumpBanner(
    WidgetTester tester, {
    required double width,
    double themeSize = 12,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(themeSize: themeSize),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: const SettingsInfoBanner(text: message),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Where the icon is actually PAINTED. Distinct from [WidgetTester.getRect],
  /// which reports the layout rect and would not see a Transform.
  Rect paintedIcon(WidgetTester tester) {
    final box = tester.renderObject<RenderBox>(
      find.byIcon(AppIcons.statusInfo),
    );
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  double drift(WidgetTester tester) =>
      paintedIcon(tester).center.dy -
      tester.getRect(find.byType(SettingsInfoBanner)).center.dy;

  testWidgets('the icon centres on the box', (tester) async {
    await pumpBanner(tester, width: 600);
    expect(drift(tester).abs(), lessThan(0.5));
  });

  testWidgets('it is not nudged off centre', (tester) async {
    // The regression this guards: a downward "optical" correction of
    // size * 0.125, which measured 3px low against a real screenshot.
    await pumpBanner(tester, width: 600);

    final icon = paintedIcon(tester);
    expect(
      drift(tester).abs(),
      lessThan(icon.height * 0.02),
      reason: 'the icon is being nudged away from the centre',
    );
  });

  testWidgets('and still centres once the text wraps', (tester) async {
    await pumpBanner(tester, width: 220);

    final banner = tester.getRect(find.byType(SettingsInfoBanner));
    expect(
      banner.height,
      greaterThan(60),
      reason: 'the text must actually wrap for this to test anything',
    );
    expect(drift(tester).abs(), lessThan(0.5));
  });

  testWidgets('it stays centred at every theme font size', (tester) async {
    // Including 17.1, the size the misalignment was reported at.
    for (final themeSize in [10.0, 12.0, 17.1, 20.0]) {
      await pumpBanner(tester, width: 600, themeSize: themeSize);
      expect(
        drift(tester).abs(),
        lessThan(0.5),
        reason: 'drifted at themeSize $themeSize',
      );
    }
  });

  testWidgets('but it does grow with the theme font size', (tester) async {
    Future<(double, double)> measure(double themeSize) async {
      await pumpBanner(tester, width: 600, themeSize: themeSize);
      return (
        tester.getRect(find.byIcon(AppIcons.statusInfo)).height,
        tester.widget<Text>(find.byType(Text)).style!.fontSize!,
      );
    }

    final (refIcon, refFont) = await measure(12);

    for (final themeSize in [10.0, 17.1, 20.0]) {
      final (icon, font) = await measure(themeSize);
      expect(
        icon,
        isNot(refIcon),
        reason: 'the icon did not follow the font at themeSize $themeSize',
      );
      expect(
        icon / font,
        closeTo(refIcon / refFont, 0.06),
        reason: 'lost its proportion at themeSize $themeSize',
      );
    }
  });

  testWidgets('a missing font size falls back rather than vanishing', (
    tester,
  ) async {
    expect(LabelIconSize.forFontSize(null), 16);
    expect(LabelIconSize.forFontSize(0), 16);
  });
}
