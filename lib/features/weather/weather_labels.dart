/// The weather panel's RENDER EDGE: every id, band and instant the report
/// carries, turned into words in the user's language.
///
/// This is the only place weather copy is produced. The report itself holds ids
/// (`WeatherCondition`), measurements (`aqi`) and instants (`DailyEntry.at`) —
/// the values a cache stores, a log quotes and the AQI colour is computed from —
/// and none of them is ever translated in place. A resolver here is what makes
/// a Chinese panel read 多云 / 重度污染 / 今天 / 15时 while the payload behind it
/// still says `partly_cloudy_day` / 180 / `2026-08-03`.
///
/// Every resolver is an EXHAUSTIVE switch expression, so a new condition or a
/// new AQI band cannot compile until it has a translated label.
library;

import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import 'weather_aqi.dart';
import 'weather_conditions.dart';
import 'weather_sections.dart';

/// A unit system's temperature symbol, the same in every language.
String weatherUnitSymbol(WeatherUnit unit) =>
    unit == WeatherUnit.imperial ? '°F' : '°C';

/// The condition's name, e.g. 'Partly cloudy' / 多云.
String weatherConditionLabel(AppLocalizations l10n, WeatherCondition c) =>
    switch (c) {
      WeatherCondition.clearDay => l10n.weatherClearSunny,
      WeatherCondition.clearNight => l10n.weatherClearNight,
      WeatherCondition.partlyCloudyDay => l10n.weatherPartlyCloudy,
      WeatherCondition.partlyCloudyNight => l10n.weatherPartlyCloudyNight,
      WeatherCondition.cloudy => l10n.weatherCloudy,
      WeatherCondition.fog => l10n.weatherFog,
      WeatherCondition.wind => l10n.weatherWindy,
      WeatherCondition.drizzle => l10n.weatherDrizzle,
      WeatherCondition.rain => l10n.weatherRain,
      WeatherCondition.thunderstorm => l10n.weatherThunderstorm,
      WeatherCondition.snow => l10n.weatherSnow,
      WeatherCondition.sleet => l10n.weatherSleet,
      WeatherCondition.hail => l10n.weatherHail,
      WeatherCondition.unknown => l10n.weatherUnknownCondition,
    };

/// The US EPA band's name, e.g. 'Unhealthy' / 重度污染.
String usAqiBandLabel(AppLocalizations l10n, UsAqiBand band) => switch (band) {
  UsAqiBand.good => l10n.weatherAqiGood,
  UsAqiBand.moderate => l10n.weatherAqiModerate,
  UsAqiBand.unhealthySensitive => l10n.weatherAqiUnhealthySensitive,
  UsAqiBand.unhealthy => l10n.weatherAqiUnhealthy,
  UsAqiBand.veryUnhealthy => l10n.weatherAqiVeryUnhealthy,
  UsAqiBand.hazardous => l10n.weatherAqiHazardous,
};

/// The European band's name, e.g. 'Very poor' / 很差.
String euAqiBandLabel(AppLocalizations l10n, EuAqiBand band) => switch (band) {
  EuAqiBand.good => l10n.weatherAqiGood,
  EuAqiBand.fair => l10n.weatherAqiFair,
  EuAqiBand.moderate => l10n.weatherAqiModerate,
  EuAqiBand.poor => l10n.weatherAqiPoor,
  EuAqiBand.veryPoor => l10n.weatherAqiVeryPoor,
  EuAqiBand.extremelyPoor => l10n.weatherAqiExtremelyPoor,
};

/// The band [aq]'s number falls in, named in the user's language — or null when
/// there is no number to band.
///
/// Derived from `aqi` at render time rather than read from `category`: the
/// vendor's own wording is English whatever the UI language is, and it is what
/// the cached payload has to keep. An [AirQuality] with no [AqiScale] is treated
/// as US EPA, which is what both backends default to.
String? aqiBandLabel(AppLocalizations l10n, AirQuality aq) {
  final aqi = aq.aqi;
  if (aqi == null) return null;
  return switch (aq.scale ?? AqiScale.us) {
    AqiScale.us => usAqiBandLabel(l10n, UsAqiBand.of(aqi)),
    AqiScale.european => euAqiBandLabel(l10n, EuAqiBand.of(aqi)),
  };
}

/// The hour [at] as the user's language writes it — '3 PM' in English, 15时 in
/// Chinese. Falls back to [fallback] (the backend's own label) when the entry
/// carries no instant.
String hourLabel(AppLocalizations l10n, DateTime? at, String fallback) =>
    at == null ? fallback : DateFormat.j(l10n.localeName).format(at);

/// A time of day WITH minutes — the local clock and the sun times.
String clockLabel(AppLocalizations l10n, DateTime? at, String fallback) =>
    at == null ? fallback : DateFormat.jm(l10n.localeName).format(at);

/// The forecast day [at] as a heading: 'Today' / 'Tomorrow' for the next two
/// days, then the weekday in the user's language ('Tue' / 周二).
///
/// [today] is the date the panel considers current — passed in rather than read
/// from the clock so the caller decides (and a test can pin it). Falls back to
/// [fallback] when the entry carries no date.
String dayLabel(
  AppLocalizations l10n,
  DateTime? at,
  String fallback, {
  required DateTime today,
}) {
  if (at == null) return fallback;
  final days = DateTime.utc(
    at.year,
    at.month,
    at.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  if (days == 0) return l10n.weatherToday;
  if (days == 1) return l10n.weatherTomorrow;
  return DateFormat.E(l10n.localeName).format(at);
}
