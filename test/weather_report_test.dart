import 'package:buddy/features/weather/weather_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WeatherReport.withAirQuality', () {
    const forecast = WeatherSource(
      title: 'Open-Meteo',
      url: 'https://open-meteo.com',
    );
    const waqi = WeatherSource(title: 'WAQI', url: 'https://aqicn.org');
    const base = WeatherReport(city: 'Beijing', sources: [forecast]);
    const aq = AirQuality(aqi: 88, category: 'Moderate', scale: AqiScale.us);

    test('credits the AQI backend when it supplies a reading', () {
      final report = base.withAirQuality(aq, source: waqi);
      expect(report.airQuality?.aqi, 88);
      expect(report.sources.map((source) => source.title), [
        'Open-Meteo',
        'WAQI',
      ]);
    });
    test('keeps forecast credits when the AQI backend returns nothing', () {
      final report = base.withAirQuality(null, source: waqi);
      expect(report.airQuality, isNull);
      expect(report.sources.map((source) => source.title), ['Open-Meteo']);
    });
    test('keeps forecast credits when no additional source is supplied', () {
      final report = base.withAirQuality(aq);
      expect(report.sources.map((source) => source.title), ['Open-Meteo']);
    });
    test('credits each source once when its reading is refreshed', () {
      final prior = base.withAirQuality(aq, source: waqi);
      final report = prior.withAirQuality(
        const AirQuality(aqi: 91),
        source: waqi,
      );
      expect(report.airQuality?.aqi, 91);
      expect(
        report.sources.where((source) => source.url == waqi.url).length,
        1,
      );
    });
  });
}
