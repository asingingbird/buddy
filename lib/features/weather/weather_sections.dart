/// The sections of a [WeatherReport]: current conditions, the hourly and daily
/// forecasts, air quality, sun times and sources.
///
/// Every section is optional, and every field is a measurement, an ID, or a raw string
/// the backend sent. None of them is copy: the words the panel shows are
/// resolved from the ids at the render edge (`weather_labels.dart`), so the
/// English a vendor sent still reaches the cache and the log while a Chinese
/// panel reads Chinese.
library;

import 'package:flutter/foundation.dart';
import '../../ui/source_attribution.dart';

import 'weather_aqi.dart';
import 'weather_conditions.dart';

/// Current API conditions. The UI shows only measurements supplied by the API.
@immutable
class CurrentWeather {
  const CurrentWeather({
    this.temp,
    this.feelsLike,
    this.conditionText,
    this.condition = WeatherCondition.unknown,
    this.humidity,
    this.windSpeed,
    this.windDir,
    this.pressure,
    this.visibility,
    this.cloudCover,
    this.uvIndex,
    this.maxUvToday,
    this.maxGustToday,
    this.dewPoint,
  });

  final int? temp;
  final int? feelsLike;

  /// The backend's own wording for the condition, in whatever language it sent
  /// (Open-Meteo's WMO table is English). Kept because the cached payload and
  /// the log line quote it — the panel renders [condition] through the catalog
  /// instead, so this never reaches the screen.
  final String? conditionText;
  final WeatherCondition condition;
  final int? humidity; // %
  final double? windSpeed;
  final String? windDir; // compass, e.g. "NNE"
  final double? pressure;
  final double? visibility; // km, or mi in imperial

  /// How much of the sky is covered by cloud now, in % (owner, 2026-11-20).
  final int? cloudCover;
  final double? uvIndex;
  final double? maxUvToday;

  /// Today's strongest gust on the location's clock, in [windSpeed]'s unit;
  /// null when the payload has none (owner, 2026-11-20).
  final double? maxGustToday;
  final int? dewPoint;

  /// This with today's UV and gust maxima replaced by [uv] and [gust] (null:
  /// none), as when the place's day has turned since it was read.
  CurrentWeather withTodayMaxima({double? uv, double? gust}) => CurrentWeather(
    temp: temp,
    feelsLike: feelsLike,
    conditionText: conditionText,
    condition: condition,
    humidity: humidity,
    windSpeed: windSpeed,
    windDir: windDir,
    pressure: pressure,
    visibility: visibility,
    cloudCover: cloudCover,
    uvIndex: uvIndex,
    maxUvToday: uv,
    maxGustToday: gust,
    dewPoint: dewPoint,
  );
}

@immutable
class HourlyEntry {
  const HourlyEntry({
    required this.time,
    this.at,
    this.temp,
    this.condition = WeatherCondition.unknown,
    this.precipProb,
  });

  /// The hour as the backend labelled it. A fallback for rendering, not the
  /// preferred one: a mapper that produced it from a timestamp also passes [at],
  /// and the panel formats that in the user's language instead.
  final String time;

  /// The hour as an instant on the LOCATION's wall clock, when the payload
  /// carried a timestamp. Non-null is what lets a Chinese panel read 15时 where
  /// an English one reads "3 PM".
  final DateTime? at;
  final int? temp;
  final WeatherCondition condition;
  final int? precipProb; // %
}

@immutable
class DailyEntry {
  const DailyEntry({
    required this.date,
    this.at,
    this.high,
    this.low,
    this.condition = WeatherCondition.unknown,
    this.precipProb,
    this.maxUv,
    this.maxGust,
    this.sun,
  });

  /// The day as the backend labelled it — the render fallback, for the same
  /// reason as [HourlyEntry.time].
  final String date;

  /// The day as a date on the LOCATION's calendar, when the payload carried one.
  /// Non-null is what lets the panel say 今天 / 周二 rather than "Today" / "Tue".
  final DateTime? at;
  final int? high;
  final int? low;
  final WeatherCondition condition;
  final int? precipProb;

  /// The day's highest UV index, strongest gust (in the report's speed
  /// unit) and sun times: today's tiles read them from the day that is
  /// today, also in a report reused from the cache after the place's
  /// midnight (TOOLS-47 line 2).
  final double? maxUv;
  final double? maxGust;
  final SunTimes? sun;
}

@immutable
class AirQuality {
  const AirQuality({
    this.aqi,
    this.category,
    this.dominantPollutant,
    this.scale,
    this.observedAt,
  });
  final int? aqi;
  final String? observedAt;

  /// The backend's own band wording (WAQI and Open-Meteo both send English).
  /// Kept for the cache and the log; the panel derives the band from [aqi] on
  /// [scale] and names it through the catalog.
  final String? category;
  final String? dominantPollutant;

  /// Which published index [aqi] is on. Needed to name the band: 90 is
  /// "Moderate" on the US scale and "Very poor" on the European one.
  final AqiScale? scale;
}

@immutable
class SunTimes {
  const SunTimes({this.sunrise, this.sunset, this.sunriseAt, this.sunsetAt});

  /// The backend's own labels — the render fallback.
  final String? sunrise;
  final String? sunset;

  /// The same two moments on the LOCATION's wall clock, when the payload
  /// carried timestamps, so they format in the user's language.
  final DateTime? sunriseAt;
  final DateTime? sunsetAt;
}

@immutable
class WeatherSource {
  const WeatherSource({
    required this.title,
    required this.url,
    this.contribution = SourceContribution.forecast,
    this.date,
    this.endDate,
    this.licence,
    this.licenceUrl,
  });
  final String title;
  final String url;
  final SourceContribution contribution;
  final String? date;
  final String? endDate;
  final String? licence;
  final String? licenceUrl;

  SourceAttribution attribution({String? observedAt}) => SourceAttribution(
    title: title,
    url: url,
    contribution: contribution,
    date: observedAt ?? date,
    endDate: endDate,
    licence: licence,
    licenceUrl: licenceUrl,
  );
}
