import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// A country card must hold TWO rows of city pills at any theme font size.
///
/// The pill label inherits `bodyMedium` — the user's theme font size — but the
/// pill row height and the card height were hard-coded (34px / 132px). Raising
/// the font grew the text inside fixed boxes, clipping the second row on a phone
/// while the desktop, at a smaller font, still looked fine.
///
/// The fonts a phone draws with (support/real_fonts.dart), so the names wrap
/// where a phone wraps them (IMP-14).
void main() {
  setUpAll(loadRealFonts);

  Future<ProviderContainer> seeded() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    // 4 cities in one country => exactly 2 rows of 2 pills. Puebla's full
    // name is wider than a pill at every font size, so it wraps.
    await c
        .read(settingsRepoProvider)
        .setString(
          'weather.savedCities',
          '[{"city":"Mexico City","country":"Mexico"},'
              '{"city":"Guadalajara","country":"Mexico"},'
              '{"city":"Heroica Puebla de Zaragoza","country":"Mexico"},'
              '{"city":"Monterrey","country":"Mexico"}]',
        );
    await c
        .read(settingsRepoProvider)
        .setString('weather.countryOrder', '["Mexico"]');
    return c;
  }

  // 12.8 is the shipped default; 20 is the slider's maximum.
  for (final fontSize in [10.0, 12.8, 16.0, 20.0]) {
    testWidgets('both pill rows fit at theme font $fontSize', (tester) async {
      final c = await seeded();
      tester.view.physicalSize = const Size(390, 844); // a phone
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Weather copy comes from AppLocalizations, so this goes through the
      // shared localized host.
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WeatherScreen(),
          theme: l10nTheme(themeSize: fontSize),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mexico City'), findsOneWidget);
      expect(find.text('Guadalajara'), findsOneWidget);
      expect(
        find.text('Heroica Puebla de Zaragoza'),
        findsOneWidget,
        reason: 'row 2 must survive theme font $fontSize',
      );
      expect(find.text('Monterrey'), findsOneWidget);
      // Row 2 sits below row 1 rather than overlapping it.
      expect(
        tester.getRect(find.text('Heroica Puebla de Zaragoza')).top,
        greaterThan(tester.getRect(find.text('Mexico City')).bottom - 1),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('pill and card heights grow with the font, with a floor', (
    tester,
  ) async {
    final c = await seeded();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Future<(double, double, double)> sizesAt(double fontSize) async {
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WeatherScreen(),
          theme: l10nTheme(themeSize: fontSize),
        ),
      );
      await tester.pumpAndSettle();
      final ctx = tester.element(find.byType(WeatherScreen));
      final paint = tester
          .getSize(
            find
                .ancestor(
                  of: find.text('Mexico City'),
                  matching: find.byType(Material),
                )
                .first,
          )
          .height;
      return (paint, cityPillRowHeight(ctx), countryCardHeight(ctx));
    }

    final small = await sizesAt(10.0);
    final big = await sizesAt(20.0);

    // The compact paint stays distinct from its 48px hit region. Puebla's
    // name is wider than its pill and wraps, so every pill makes room for
    // two lines (TOOLS-38.11): 43px, not one line's 34px.
    expect(small.$1, 43.0);
    expect(small.$2, 48.0);
    expect(big.$1, greaterThan(small.$1));
    expect(big.$2, greaterThanOrEqualTo(48));
    expect(big.$3, greaterThan(small.$3));
    expect(big.$3, greaterThan(big.$2 * 2));
  });
}
