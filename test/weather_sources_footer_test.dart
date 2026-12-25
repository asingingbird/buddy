import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The Sources footer must credit the geocoder that actually resolved the place.
///
/// Photon serves OpenStreetMap data under ODbL, which REQUIRES attribution, so a
/// Photon-resolved city has to name it — showing only "Open-Meteo" would be both
/// wrong about provenance and a licence problem.
void main() {
  Widget host(List<WeatherSource> sources) => l10nHost(
    WeatherPanel(
      report: WeatherReport(
        city: 'Mountain View',
        current: const CurrentWeather(
          temp: 18,
          condition: WeatherCondition.clearDay,
        ),
        sources: sources,
      ),
      onRefresh: () {},
      onToggleUnit: () {},
    ),
    theme: l10nTheme(),
    scaffold: true,
  );

  testWidgets('a Photon-resolved report names Photon/OpenStreetMap', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(const [
        WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
        WeatherSource(
          title: 'Photon (OpenStreetMap)',
          url: 'https://photon.komoot.io',
        ),
      ]),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sources'), findsOneWidget);
    expect(find.text('Open-Meteo'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
  });

  testWidgets('an Open-Meteo-only report does not mention Photon', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(const [
        WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
      ]),
    );
    await tester.pumpAndSettle();

    expect(find.text('Open-Meteo'), findsOneWidget);
    expect(find.textContaining('Photon'), findsNothing);
  });

  testWidgets('each source is tappable — it is styled as a link, so it must '
      'behave like one', (tester) async {
    await tester.pumpWidget(
      host(const [
        WeatherSource(title: 'Open-Meteo', url: 'https://open-meteo.com'),
        WeatherSource(
          title: 'Photon (OpenStreetMap)',
          url: 'https://photon.komoot.io',
        ),
      ]),
    );
    await tester.pumpAndSettle();

    for (final title in ['Open-Meteo', '© OpenStreetMap contributors']) {
      expect(
        find.ancestor(of: find.text(title), matching: find.byType(InkWell)),
        findsOneWidget,
        reason: '"$title" has no tap target',
      );
    }
  });
}
