/// The full structured weather report the panel renders — and the single import
/// every call site uses: the taxonomy, the sections and the report are exported
/// together from here.
library;

import 'package:flutter/foundation.dart';
import '../../ui/source_attribution.dart';

import 'weather_conditions.dart';
import 'weather_sections.dart';

export 'weather_aqi.dart';
export 'weather_conditions.dart';
export 'weather_sections.dart';

/// The forecast and optional air-quality report returned by the weather APIs.
@immutable
class WeatherReport {
  const WeatherReport({
    required this.city,
    this.resolvedName,
    this.localTime,
    this.localTimeAt,
    this.unit = WeatherUnit.metric,
    this.current,
    this.hourly = const [],
    this.daily = const [],
    this.airQuality,
    this.sun,
    this.sources = const [],
    this.waqiTokenRejected = false,
  });

  final String city;
  final String? resolvedName;

  /// The location's wall-clock time as the backend labelled it — the render
  /// fallback for [localTimeAt].
  final String? localTime;

  /// The location's wall-clock time as an instant, when it could be derived
  /// (Open-Meteo sends a UTC offset). Non-null is what lets the hero read 15:07
  /// in Chinese where English reads 3:07 PM.
  final DateTime? localTimeAt;
  final WeatherUnit unit;
  final CurrentWeather? current;
  final List<HourlyEntry> hourly;
  final List<DailyEntry> daily;
  final AirQuality? airQuality;
  final SunTimes? sun;
  final List<WeatherSource> sources;
  final bool waqiTokenRejected;

  /// True when the report carries station-based air quality from WAQI.
  bool get isStationAirQuality =>
      sources.any((s) => s.url == 'https://aqicn.org' || s.title == 'WAQI');

  /// True when the report carries essentially no usable data (so the UI can
  /// show a "couldn't find weather" state rather than an empty panel).
  bool get isEmpty =>
      current == null && hourly.isEmpty && daily.isEmpty && airQuality == null;

  /// Returns a copy with the air-quality section replaced (used to override the
  /// modeled AQI with a station-based one from WAQI).
  ///
  /// [source] credits whoever supplied [aq] in the footer. It is appended (not
  /// replacing the forecast/geocoder credits) and de-duplicated by url, because
  /// the AQI provider is a THIRD backend alongside them — attributing it is
  /// both honest and required by WAQI's terms. Passing null, or an AQI of null,
  /// leaves the credits untouched so we never credit a backend we didn't use.
  WeatherReport withAirQuality(AirQuality? aq, {WeatherSource? source}) {
    final credit = aq == null ? null : source;
    return WeatherReport(
      city: city,
      resolvedName: resolvedName,
      localTime: localTime,
      localTimeAt: localTimeAt,
      unit: unit,
      current: current,
      hourly: hourly,
      daily: daily,
      airQuality: aq,
      sun: sun,
      sources: [
        for (final existing in sources)
          if (credit == null ||
              existing.contribution != SourceContribution.modeledAirQuality)
            existing,
        if (credit != null && !sources.any((s) => s.url == credit.url)) credit,
      ],
      waqiTokenRejected: false,
    );
  }

  /// Returns a copy with no air quality: no reading, no credit for one and no
  /// rejected token, as a report whose air quality failed reads. What shows
  /// while a newly chosen air-quality source loads, and stays if it fails.
  WeatherReport withoutAirQuality() => WeatherReport(
    city: city,
    resolvedName: resolvedName,
    localTime: localTime,
    localTimeAt: localTimeAt,
    unit: unit,
    current: current,
    hourly: hourly,
    daily: daily,
    sun: sun,
    sources: [
      for (final existing in sources)
        if (existing.contribution != SourceContribution.modeledAirQuality &&
            existing.contribution != SourceContribution.stationAirQuality)
          existing,
    ],
  );

  /// Returns a copy with the [waqiTokenRejected] flag updated.
  WeatherReport withWaqiTokenRejected(bool rejected) => WeatherReport(
    city: city,
    resolvedName: resolvedName,
    localTime: localTime,
    localTimeAt: localTimeAt,
    unit: unit,
    current: current,
    hourly: hourly,
    daily: daily,
    airQuality: airQuality,
    sun: sun,
    sources: sources,
    waqiTokenRejected: rejected,
  );

  /// Returns a copy whose location clock reads [elapsed] later: a report
  /// reused from the cache shows the time now, not the time it was fetched.
  /// [localTime] stays as it is; it is shown only when [localTimeAt] is null.
  WeatherReport withLocalTimeAdvanced(Duration elapsed) {
    final at = localTimeAt;
    if (at == null || elapsed == Duration.zero) return this;
    final now = at.add(elapsed);
    // The clock and the forecast's times are wall clocks: compare their
    // fields, not the instants, so a time flagged device-local (as the
    // forecast's were before TOOLS-54 line 4) keeps the right hours in every
    // zone (REG-302).
    DateTime hourOf(DateTime t) => DateTime.utc(t.year, t.month, t.day, t.hour);
    DateTime dayOf(DateTime t) => DateTime.utc(t.year, t.month, t.day);
    final hour = hourOf(now);
    final day = dayOf(now);
    final days = [
      for (final entry in daily)
        if (entry.at == null || !dayOf(entry.at!).isBefore(day)) entry,
    ];
    // Past the place's midnight the report's "today" is another day: its
    // UV and gust maxima and sun times are read from the day that is today
    // now, or left out, never yesterday's (TOOLS-47 line 2).
    var cur = current;
    var sunToday = sun;
    if (days.length < daily.length) {
      final first = days.firstOrNull;
      final today = first?.at != null && dayOf(first!.at!) == day
          ? first
          : null;
      cur = cur?.withTodayMaxima(uv: today?.maxUv, gust: today?.maxGust);
      sunToday = today?.sun;
    }
    return WeatherReport(
      city: city,
      resolvedName: resolvedName,
      localTime: localTime,
      localTimeAt: now,
      unit: unit,
      current: cur,
      hourly: [
        for (final entry in hourly)
          if (entry.at == null || !hourOf(entry.at!).isBefore(hour)) entry,
      ],
      daily: days,
      airQuality: airQuality,
      sun: sunToday,
      sources: sources,
      waqiTokenRejected: waqiTokenRejected,
    );
  }
}

/// One place's report in both unit systems, each from its own forecast
/// request, so either unit shows the service's own figures (owner,
/// 2026-11-26, Weather °F B). A unit whose request failed is null.
@immutable
class WeatherReports {
  const WeatherReports({this.metric, this.imperial});

  final WeatherReport? metric;
  final WeatherReport? imperial;

  WeatherReport? operator [](WeatherUnit unit) => switch (unit) {
    WeatherUnit.metric => metric,
    WeatherUnit.imperial => imperial,
  };

  /// Both units arrived with something to show.
  bool get complete => _shows(metric) && _shows(imperial);

  /// Neither unit has anything to show.
  bool get isEmpty => !_shows(metric) && !_shows(imperial);

  static bool _shows(WeatherReport? report) =>
      report != null && !report.isEmpty;

  /// The report to show for [unit]: its own, or, when its own didn't
  /// arrive, the other unit's, with [unit] named as [missing]. Null when
  /// neither has anything to show.
  ({WeatherReport report, WeatherUnit? missing})? shownIn(WeatherUnit unit) {
    final own = this[unit];
    if (_shows(own)) return (report: own!, missing: null);
    final other =
        this[unit == WeatherUnit.metric
            ? WeatherUnit.imperial
            : WeatherUnit.metric];
    if (_shows(other)) return (report: other!, missing: unit);
    return null;
  }

  /// Both reports through [change], as when air quality arrives for both.
  WeatherReports map(WeatherReport Function(WeatherReport report) change) =>
      WeatherReports(
        metric: metric == null ? null : change(metric!),
        imperial: imperial == null ? null : change(imperial!),
      );
}
