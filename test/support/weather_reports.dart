import 'package:buddy/features/weather/weather_report.dart';

/// Both unit sets, each the report [build] makes for it: what a fake
/// forecast answers where a test doesn't look at the units, since every
/// fetch asks for both (owner, 2026-11-26, Weather °F B).
WeatherReports bothUnits(WeatherReport Function(WeatherUnit unit) build) =>
    WeatherReports(
      metric: build(WeatherUnit.metric),
      imperial: build(WeatherUnit.imperial),
    );
