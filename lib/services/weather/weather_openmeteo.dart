import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../features/weather/weather_report.dart';
import '../../ui/source_attribution.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import 'tool_service_failure.dart';

/// Fetches weather from Open-Meteo — a free, key-less API backed by national
/// weather models (ECMWF, GFS, DWD, MeteoFrance, …). Deterministic and far more
/// accurate than reading web-search snippets.
///
/// Pipeline: geocode city -> forecast (current/hourly/daily) + air quality,
/// then map into the app's [WeatherReport].
class OpenMeteoClient {
  OpenMeteoClient(this._dio);
  final Dio _dio;

  static const _geoBase = 'https://geocoding-api.open-meteo.com/v1/search';
  static const _forecastBase = 'https://api.open-meteo.com/v1/forecast';
  static const _aqBase =
      'https://air-quality-api.open-meteo.com/v1/air-quality';

  /// Geocodes [city] into candidate locations (for disambiguating same-named
  /// cities). Empty on no match.
  ///
  /// NOTE: Open-Meteo does NOT rank by prominence, despite what this comment
  /// used to claim — a search for "Mountain View" returned an Arkansas town of
  /// 2,837 people ahead of the California city of 80,435. Results are therefore
  /// re-sorted by population here, most populous first, with unknown-population
  /// entries last. Primary city search now lives in [PhotonGeocoder]; this
  /// remains as the fallback.
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async {
    try {
      // Open-Meteo geocoding resolves Chinese names only with language=zh, and
      // English/pinyin names with language=en. Pick by whether the query has
      // CJK characters.
      final hasCjk = RegExp(r'[\u4e00-\u9fff\u3400-\u4dbf]').hasMatch(city);
      final resp = await _dio.get<Map<String, dynamic>>(
        _geoBase,
        queryParameters: {
          'name': city,
          'count': count,
          'language': hasCjk ? 'zh' : 'en',
        },
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      final results = resp.data?['results'];
      if (results is! List) return const [];
      final out = <GeoCity>[];
      for (final r in results.whereType<Map<String, dynamic>>()) {
        final lat = (r['latitude'] as num?)?.toDouble();
        final lon = (r['longitude'] as num?)?.toDouble();
        if (lat == null || lon == null) continue;
        out.add(
          GeoCity(
            lat: lat,
            lon: lon,
            name: (r['name'] as String?)?.trim() ?? city,
            admin1: (r['admin1'] as String?)?.trim(),
            // admin2 is Open-Meteo's county-level division; it's what separates
            // two same-named places inside one state.
            county: (r['admin2'] as String?)?.trim(),
            country: (r['country'] as String?)?.trim(),
            countryCode: (r['country_code'] as String?)?.trim(),
            population: (r['population'] as num?)?.toInt(),
            source: GeoSource.openMeteo,
          ),
        );
      }
      // Most populous first; entries without a population go last rather than
      // being treated as zero-population and outranking nothing.
      out.sort((a, b) {
        final pa = a.population, pb = b.population;
        if (pa == null && pb == null) return 0;
        if (pa == null) return 1;
        if (pb == null) return -1;
        return pb.compareTo(pa);
      });
      return out;
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      AppLog.error('open_meteo', 'geocode failed for "$city"', e, s);
      throw ToolServiceFailure(e);
    }
  }

  /// Fetches the weather for a specific geocoded [place] in both unit
  /// systems, each from its own forecast request: metric (Open-Meteo's
  /// defaults: °C, km/h) and imperial (°F, mph). Every fetch asks for the
  /// same pair, whatever unit the user sees, so neither request tells the
  /// service the device's region, which the unit follows until the user
  /// picks °C or °F; and each unit shows Open-Meteo's own figures, never a
  /// conversion (owner, 2026-11-26, Weather °F B). Air quality is asked once
  /// and goes on both.
  ///
  /// A unit whose request fails, or whose answer comes in other units, is
  /// null in the result; the other still shows. Null when neither answered
  /// with data; a [ToolServiceFailure] when neither arrived and one failed.
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    try {
      final answers = await Future.wait([
        for (final unit in WeatherUnit.values) _forecast(place, unit, cancel),
      ]);
      final data = {
        for (final (i, unit) in WeatherUnit.values.indexed) unit: answers[i],
      };
      if (data.values.every((a) => a.data == null)) {
        final failure = data.values.map((a) => a.error).nonNulls.firstOrNull;
        if (failure != null) throw ToolServiceFailure(failure);
        return null;
      }

      final aq = await _airQuality(place.lat, place.lon, cancel);
      WeatherReport? report(WeatherUnit unit) => switch (data[unit]!.data) {
        final answer? => _toReport(place.name, place, unit, answer, aq),
        null => null,
      };
      return WeatherReports(
        metric: report(WeatherUnit.metric),
        imperial: report(WeatherUnit.imperial),
      );
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      if (e is ToolServiceFailure) rethrow;
      AppLog.error('open_meteo', 'fetch failed for "${place.label}"', e, s);
      throw ToolServiceFailure(e);
    }
  }

  /// One unit set's forecast: its payload, or the error that kept it away.
  /// Cancellation is rethrown.
  Future<({Map<String, dynamic>? data, Object? error})> _forecast(
    GeoCity place,
    WeatherUnit unit,
    LlmCancelToken? cancel,
  ) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        _forecastBase,
        queryParameters: {
          'latitude': place.lat,
          'longitude': place.lon,
          // The place's own zone, which Open-Meteo reads from the
          // coordinates.
          'timezone': 'auto',
          // Metric is Open-Meteo's default, so its request names no unit.
          if (unit == WeatherUnit.imperial) ...{
            'temperature_unit': 'fahrenheit',
            'wind_speed_unit': 'mph',
          },
          'forecast_days': 7,
          // Hourly is requested SEPARATELY from the daily window. Open-Meteo
          // anchors `forecast_hours` at the current hour, whereas `forecast_days`
          // starts at local midnight — so relying on the daily window returned
          // 168 hourly points of which the UI kept 24 (~74% of the payload
          // wasted), AND the list could come up SHORT, because every hour
          // already elapsed today is skipped as past. Asking for 24 hours
          // directly always yields a full day ahead. Verified against the live
          // API: 168 -> 24 entries, 5828 -> 1508 bytes, daily still 7 days.
          'forecast_hours': 24,
          // Visibility comes in metres; cloud cover in % (owner, 2026-11-20).
          // Pressure is reduced to sea level, the figure weather reports
          // give; the ground's reads far lower in a high city (owner,
          // 2026-11-28, TOOLS-51.4 A).
          'current':
              'temperature_2m,relative_humidity_2m,apparent_temperature,'
              'is_day,weather_code,wind_speed_10m,wind_direction_10m,'
              'pressure_msl,dew_point_2m,uv_index,visibility,cloud_cover',
          'hourly':
              'temperature_2m,weather_code,precipitation_probability,is_day',
          // Today's strongest gust comes in the request's wind unit, as the
          // current wind does: the Wind tile's subtitle (owner, 2026-11-20).
          'daily':
              'weather_code,temperature_2m_max,temperature_2m_min,'
              'precipitation_probability_max,sunrise,sunset,uv_index_max,'
              'wind_gusts_10m_max',
        },
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      final data = resp.data;
      if (data != null && !_inUnit(data, unit)) {
        // Never show one unit's figures under the other's label.
        AppLog.error(
          'open_meteo',
          '${unit.name} forecast for "${place.label}" came in other units',
        );
        return (data: null, error: null);
      }
      return (data: data, error: null);
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      AppLog.error(
        'open_meteo',
        '${unit.name} forecast failed for "${place.label}"',
        e,
        s,
      );
      return (data: null, error: e);
    }
  }

  /// Whether every unit [data] declares is [unit]'s: an answer without
  /// declared units is taken as asked.
  static bool _inUnit(Map<String, dynamic> data, WeatherUnit unit) {
    const metric = {'°C', 'km/h'};
    const imperial = {'°F', 'mp/h'};
    final wrong = unit == WeatherUnit.imperial ? metric : imperial;
    for (final key in const ['current_units', 'hourly_units', 'daily_units']) {
      final units = data[key];
      if (units is Map && units.values.any(wrong.contains)) return false;
    }
    return true;
  }

  Future<Map<String, dynamic>?> _airQuality(
    double lat,
    double lon,
    LlmCancelToken? cancel,
  ) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        _aqBase,
        queryParameters: {
          'latitude': lat,
          'longitude': lon,
          'timezone': 'auto',
          'current': 'european_aqi,us_aqi,pm2_5,pm10,ozone,nitrogen_dioxide',
        },
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      return resp.data?['current'] as Map<String, dynamic>?;
    } catch (error) {
      if (error is DioException && CancelToken.isCancel(error)) rethrow;
      return null; // AQI is optional
    }
  }

  WeatherReport _toReport(
    String city,
    GeoCity geo,
    WeatherUnit unit,
    Map<String, dynamic> data,
    Map<String, dynamic>? aq,
  ) {
    final cur = data['current'] as Map<String, dynamic>? ?? {};
    final curIsDay = (cur['is_day'] as num?)?.toInt() != 0;
    final daily = data['daily'] as Map<String, dynamic>? ?? {};
    final forecastDates = (daily['time'] as List? ?? const [])
        .whereType<String>()
        .toList();
    final airQuality = _aqiOf(aq);
    final dailyUv = (daily['uv_index_max'] as List?);
    final dailyGust = (daily['wind_gusts_10m_max'] as List?);
    final pressure = _double(cur['pressure_msl']);
    // Metres, as asked; feet only if the payload says so.
    final units = data['current_units'] as Map<String, dynamic>? ?? {};
    final metres = _double(cur['visibility']);
    final visibility = metres != null && units['visibility'] == 'ft'
        ? metres * 0.3048
        : metres;

    final current = CurrentWeather(
      temp: _int(cur['temperature_2m']),
      feelsLike: _int(cur['apparent_temperature']),
      conditionText: _wmoText(_int(cur['weather_code'])),
      condition: wmoToCondition(_int(cur['weather_code']), curIsDay),
      humidity: _int(cur['relative_humidity_2m']),
      windSpeed: _double(cur['wind_speed_10m']),
      windDir: _compass(_double(cur['wind_direction_10m'])),
      // Open-Meteo always returns sea-level pressure in hPa.
      pressure: unit == WeatherUnit.imperial && pressure != null
          ? pressure * 0.02953
          : pressure,
      uvIndex: _double(cur['uv_index']),
      maxUvToday: dailyUv != null && dailyUv.isNotEmpty
          ? _double(dailyUv.first)
          : null,
      maxGustToday: dailyGust != null && dailyGust.isNotEmpty
          ? _double(dailyGust.first)
          : null,
      dewPoint: _int(cur['dew_point_2m']),
      // The tile's unit: km, or mi in imperial.
      visibility: visibility == null
          ? null
          : visibility / (unit == WeatherUnit.imperial ? 1609.344 : 1000),
      cloudCover: _int(cur['cloud_cover']),
    );

    return WeatherReport(
      city: city,
      resolvedName: geo.label,
      localTime: _localTime(data['utc_offset_seconds']),
      localTimeAt: _localNow(data['utc_offset_seconds']),
      unit: unit,
      current: current,
      hourly: _hourly(
        data['hourly'] as Map<String, dynamic>?,
        _int(data['utc_offset_seconds']) ?? 0,
      ),
      daily: _daily(daily),
      airQuality: airQuality,
      sun: _sun(daily),
      // Forecast data is always Open-Meteo. The geocoder is credited separately
      // because it may be Photon/OpenStreetMap, whose ODbL licence requires
      // attribution — and it shows which backend resolved the place.
      sources: [
        WeatherSource(
          title: 'Open-Meteo',
          url: 'https://open-meteo.com',
          date: forecastDates.isNotEmpty ? forecastDates.first : null,
          endDate: forecastDates.isNotEmpty ? forecastDates.last : null,
          licence: 'CC BY 4.0',
          licenceUrl: 'https://creativecommons.org/licenses/by/4.0/',
        ),
        if (cur['time'] is String)
          WeatherSource(
            title: 'Open-Meteo',
            url: 'https://open-meteo.com',
            contribution: SourceContribution.currentConditions,
            date: cur['time'] as String,
          ),
        if (airQuality != null)
          WeatherSource(
            title: 'Open-Meteo',
            url: 'https://open-meteo.com',
            contribution: SourceContribution.modeledAirQuality,
            date: aq?['time'] as String?,
          ),
        if (geo.source != null && geo.source != GeoSource.openMeteo)
          WeatherSource(
            title: geo.source!.title,
            url: geo.source!.url,
            contribution: SourceContribution.placeSearch,
            licence: '© OpenStreetMap contributors · ODbL',
            licenceUrl: 'https://www.openstreetmap.org/copyright',
          ),
      ],
    );
  }

  // ---- section mappers -----------------------------------------------------

  List<HourlyEntry> _hourly(Map<String, dynamic>? h, int utcOffsetSeconds) {
    if (h == null) return const [];
    final times = (h['time'] as List?) ?? const [];
    final temps = (h['temperature_2m'] as List?) ?? const [];
    final codes = (h['weather_code'] as List?) ?? const [];
    final pops = (h['precipitation_probability'] as List?) ?? const [];
    final days = (h['is_day'] as List?) ?? const [];

    // "Now" in the LOCATION's local timezone (API hourly times are local),
    // a wall clock flagged UTC as the hours are.
    final localNow = DateTime.now().toUtc().add(
      Duration(seconds: utcOffsetSeconds),
    );
    final startHour = DateTime.utc(
      localNow.year,
      localNow.month,
      localNow.day,
      localNow.hour,
    );

    final out = <HourlyEntry>[];
    for (var i = 0; i < times.length; i++) {
      final t = _wallClock(times[i] as String?);
      if (t == null) continue;
      // The request already anchors the window at the current hour, so these two
      // guards are just belt-and-braces against clock skew between the device
      // and the API (a device running a few minutes behind would otherwise show
      // one stale hour).
      if (t.isBefore(startHour)) continue;
      if (out.length >= 24) break;
      final isDay = i < days.length ? (days[i] as num?)?.toInt() != 0 : true;
      out.add(
        HourlyEntry(
          // Both spellings of the same hour: the English label the cache and the
          // logs have always carried, and the instant the panel formats in the
          // user's language.
          time: _hourLabel(t),
          at: t,
          temp: i < temps.length ? _int(temps[i]) : null,
          condition: wmoToCondition(
            i < codes.length ? _int(codes[i]) : null,
            isDay,
          ),
          precipProb: i < pops.length ? _int(pops[i]) : null,
        ),
      );
    }
    return out;
  }

  List<DailyEntry> _daily(Map<String, dynamic> d) {
    final times = (d['time'] as List?) ?? const [];
    final hi = (d['temperature_2m_max'] as List?) ?? const [];
    final lo = (d['temperature_2m_min'] as List?) ?? const [];
    final codes = (d['weather_code'] as List?) ?? const [];
    final pops = (d['precipitation_probability_max'] as List?) ?? const [];
    final uv = (d['uv_index_max'] as List?) ?? const [];
    final gusts = (d['wind_gusts_10m_max'] as List?) ?? const [];
    final rises = (d['sunrise'] as List?) ?? const [];
    final sets = (d['sunset'] as List?) ?? const [];
    final out = <DailyEntry>[];
    for (var i = 0; i < times.length; i++) {
      final t = _wallClock(times[i] as String?);
      out.add(
        DailyEntry(
          date: t == null ? '${times[i]}' : _dayLabel(t, i),
          at: t,
          high: i < hi.length ? _int(hi[i]) : null,
          low: i < lo.length ? _int(lo[i]) : null,
          condition: wmoToCondition(
            i < codes.length ? _int(codes[i]) : null,
            true,
          ),
          precipProb: i < pops.length ? _int(pops[i]) : null,
          // Each day's own, so a report reused past the place's midnight
          // reads today's from the new day (TOOLS-47 line 2).
          maxUv: i < uv.length ? _double(uv[i]) : null,
          maxGust: i < gusts.length ? _double(gusts[i]) : null,
          sun: _sunAt(
            i < rises.length ? rises[i] : null,
            i < sets.length ? sets[i] : null,
          ),
        ),
      );
    }
    return out;
  }

  AirQuality? _aqiOf(Map<String, dynamic>? aq) {
    if (aq == null) return null;
    // Prefer US AQI (widely understood), fall back to European AQI.
    final us = _int(aq['us_aqi']);
    final eu = _int(aq['european_aqi']);
    final aqi = us ?? eu;
    if (aqi == null) return null;
    return AirQuality(
      aqi: aqi,
      category: _aqiCategory(aqi, isUs: us != null),
      // Which scale the number is on, so the panel can name the band itself:
      // 90 is "Moderate" on the US scale and "Very poor" on the European one.
      scale: us != null ? AqiScale.us : AqiScale.european,
      dominantPollutant: 'PM2.5',
    );
  }

  SunTimes? _sun(Map<String, dynamic> d) {
    Object? first(Object? l) => l is List && l.isNotEmpty ? l.first : null;
    return _sunAt(first(d['sunrise']), first(d['sunset']));
  }

  /// A day's sun times from its sunrise and sunset stamps; null with neither.
  SunTimes? _sunAt(Object? rise, Object? set) {
    DateTime? at(Object? v) => v is String ? _wallClock(v) : null;
    final riseAt = at(rise), setAt = at(set);
    if (riseAt == null && setAt == null) return null;
    return SunTimes(
      sunrise: riseAt == null ? null : _hourLabel(riseAt, withMinutes: true),
      sunset: setAt == null ? null : _hourLabel(setAt, withMinutes: true),
      sunriseAt: riseAt,
      sunsetAt: setAt,
    );
  }

  // ---- helpers -------------------------------------------------------------

  /// [stamp], a time on the place's wall clock as Open-Meteo sends it
  /// ("2027-03-14T02:00", or a date), as a DateTime flagged UTC that holds
  /// those same fields. Read as the device's local time, a time the device's
  /// own zone skips (its spring-forward hour) moved on an hour (TOOLS-54
  /// line 4); the labels format a DateTime's own fields, and the report
  /// compares fields.
  static DateTime? _wallClock(String? stamp) {
    final parsed = stamp == null ? null : DateTime.tryParse(stamp);
    if (parsed == null || parsed.isUtc) return parsed;
    return DateTime.tryParse(
          _dateOnly.hasMatch(stamp!) ? '${stamp}T00:00Z' : '${stamp}Z',
        ) ??
        DateTime.utc(
          parsed.year,
          parsed.month,
          parsed.day,
          parsed.hour,
          parsed.minute,
          parsed.second,
        );
  }

  static final _dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static int? _int(Object? v) =>
      v is num ? v.round() : (v is String ? double.tryParse(v)?.round() : null);
  static double? _double(Object? v) =>
      v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);

  static String _localTime(Object? utcOffsetSeconds) =>
      _hourLabel(_localNow(utcOffsetSeconds), withMinutes: true);

  /// Now on the LOCATION's wall clock. Carried on the report as an instant so
  /// the panel can format it in the user's language (and so the daily forecast
  /// knows which of its rows is the location's "today").
  static DateTime _localNow(Object? utcOffsetSeconds) => DateTime.now()
      .toUtc()
      .add(Duration(seconds: _int(utcOffsetSeconds) ?? 0));

  static String _hourLabel(DateTime t, {bool withMinutes = false}) {
    final h = t.hour == 0 ? 12 : (t.hour > 12 ? t.hour - 12 : t.hour);
    final ap = t.hour < 12 ? 'AM' : 'PM';
    if (withMinutes) {
      final m = t.minute.toString().padLeft(2, '0');
      return '$h:$m $ap';
    }
    return '$h $ap';
  }

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static String _dayLabel(DateTime t, int index) {
    if (index == 0) return 'Today';
    return _weekdays[t.weekday - 1];
  }

  static String? _compass(double? deg) {
    if (deg == null) return null;
    const dirs = [
      'N',
      'NNE',
      'NE',
      'ENE',
      'E',
      'ESE',
      'SE',
      'SSE',
      'S',
      'SSW',
      'SW',
      'WSW',
      'W',
      'WNW',
      'NW',
      'NNW',
    ];
    return dirs[((deg % 360) / 22.5).round() % 16];
  }

  static String _aqiCategory(int aqi, {required bool isUs}) {
    if (isUs) {
      if (aqi <= 50) return 'Good';
      if (aqi <= 100) return 'Moderate';
      if (aqi <= 150) return 'Unhealthy (Sensitive)';
      if (aqi <= 200) return 'Unhealthy';
      if (aqi <= 300) return 'Very Unhealthy';
      return 'Hazardous';
    }
    if (aqi <= 20) return 'Good';
    if (aqi <= 40) return 'Fair';
    if (aqi <= 60) return 'Moderate';
    if (aqi <= 80) return 'Poor';
    if (aqi <= 100) return 'Very Poor';
    return 'Extremely Poor';
  }

  static String? _wmoText(int? code) {
    switch (code) {
      case 0:
        return 'Clear sky';
      case 1:
        return 'Mainly clear';
      case 2:
        return 'Partly cloudy';
      case 3:
        return 'Overcast';
      case 45:
      case 48:
        return 'Fog';
      case 51:
      case 53:
      case 55:
        return 'Drizzle';
      case 56:
      case 57:
        return 'Freezing drizzle';
      case 61:
      case 63:
      case 65:
        return 'Rain';
      case 66:
      case 67:
        return 'Freezing rain';
      case 71:
      case 73:
      case 75:
      case 77:
        return 'Snow';
      case 80:
      case 81:
      case 82:
        return 'Rain showers';
      case 85:
      case 86:
        return 'Snow showers';
      case 95:
        return 'Thunderstorm';
      case 96:
      case 99:
        return 'Thunderstorm with hail';
      default:
        return null;
    }
  }
}

/// Maps a WMO weather code + day/night to the app's [WeatherCondition] enum.
///
/// Covers the full Open-Meteo `weather_code` (WMO WW) table:
///   0                    clear sky
///   1                    mainly clear
///   2                    partly cloudy
///   3                    overcast
///   45, 48               fog / depositing rime fog
///   51, 53, 55           drizzle: light / moderate / dense
///   56, 57               freezing drizzle: light / dense (icy → sleet)
///   61, 63, 65           rain: slight / moderate / heavy
///   66, 67               freezing rain: light / heavy (icy → sleet)
///   71, 73, 75           snow fall: slight / moderate / heavy
///   77                   snow grains
///   80, 81, 82           rain showers: slight / moderate / violent
///   85, 86               snow showers: slight / heavy
///   95                   thunderstorm: slight or moderate
///   96, 99               thunderstorm with slight / heavy hail (→ thunderstorm;
///                        hail has no standalone WMO code)
WeatherCondition wmoToCondition(int? code, bool isDay) {
  switch (code) {
    case 0:
    case 1:
      return isDay ? WeatherCondition.clearDay : WeatherCondition.clearNight;
    case 2:
      return isDay
          ? WeatherCondition.partlyCloudyDay
          : WeatherCondition.partlyCloudyNight;
    case 3:
      return WeatherCondition.cloudy;
    case 45:
    case 48:
      return WeatherCondition.fog;
    case 51:
    case 53:
    case 55:
      return WeatherCondition.drizzle;
    case 56:
    case 57:
    case 66:
    case 67:
      return WeatherCondition.sleet;
    case 61:
    case 63:
    case 65:
    case 80:
    case 81:
    case 82:
      return WeatherCondition.rain;
    case 71:
    case 73:
    case 75:
    case 77:
    case 85:
    case 86:
      return WeatherCondition.snow;
    case 95:
    case 96:
    case 99:
      // 95 = thunderstorm; 96/99 = thunderstorm with slight/heavy hail. Hail
      // never has its own WMO code — it only rides along with a thunderstorm —
      // so classify all three as thunderstorm (the certain, dominant signal)
      // rather than "hail", which otherwise appears on ordinary summer storms.
      return WeatherCondition.thunderstorm;
    default:
      return WeatherCondition.unknown;
  }
}

/// Which geocoder resolved a [GeoCity].
///
/// Tracked so the report can attribute it: Photon is OpenStreetMap data under
/// ODbL, which REQUIRES attribution, and it's also useful to see which backend
/// answered when a lookup returns something unexpected.
enum GeoSource {
  photon('Photon (OpenStreetMap)', 'https://photon.komoot.io'),
  openMeteo('Open-Meteo geocoding', 'https://open-meteo.com');

  const GeoSource(this.title, this.url);

  /// Display title used in the report's Sources footer.
  final String title;
  final String url;

  static GeoSource? byName(String? n) {
    for (final v in GeoSource.values) {
      if (v.name == n) return v;
    }
    return null;
  }
}

class GeoCity {
  const GeoCity({
    required this.lat,
    required this.lon,
    required this.name,
    this.admin1,
    this.county,
    this.country,
    this.countryCode,
    this.population,
    this.source,
  });
  final double lat;
  final double lon;

  /// Just the city name (e.g. "Paris").
  final String name;

  /// Region/state (e.g. "Texas"), if any.
  final String? admin1;

  /// County/second-level division (e.g. "Santa Clara"), if the geocoder reports
  /// one. This is often the ONLY thing separating same-named places inside one
  /// state, so it's shown in the candidate list.
  final String? county;

  /// Country display name (e.g. "United States").
  final String? country;
  final String? countryCode;

  /// Population, when the geocoder reports one. Used only to re-sort Open-Meteo
  /// results, which arrive unordered; Photon has no population field.
  final int? population;

  /// Which geocoder produced this place, so the report can credit it. Null for
  /// places from older persisted data (recent cities saved before this existed)
  /// and for coordinates that never went through a geocoder.
  final GeoSource? source;

  /// A human label: "Mountain View, Santa Clara, California, United States".
  /// The county is included when present — without it two candidates in the same
  /// state read identically.
  String get label => [
    name,
    if (county != null && county!.isNotEmpty && county != name) county,
    if (admin1 != null && admin1!.isNotEmpty && admin1 != name) admin1,
    if (country != null && country!.isNotEmpty) country,
  ].join(', ');

  Map<String, dynamic> toJson() => {
    'lat': lat,
    'lon': lon,
    'name': name,
    if (admin1 != null) 'admin1': admin1,
    if (county != null) 'county': county,
    if (country != null) 'country': country,
    if (countryCode != null) 'countryCode': countryCode,
    if (source != null) 'source': source!.name,
  };

  static GeoCity? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = (j['lat'] as num?)?.toDouble();
    final lon = (j['lon'] as num?)?.toDouble();
    final name = j['name'] as String?;
    if (lat == null || lon == null || name == null) return null;
    return GeoCity(
      lat: lat,
      lon: lon,
      name: name,
      admin1: j['admin1'] as String?,
      county: j['county'] as String?,
      country: j['country'] as String?,
      countryCode: j['countryCode'] as String?,
      source: GeoSource.byName(j['source'] as String?),
    );
  }
}

final openMeteoClientProvider = Provider<OpenMeteoClient>(
  (ref) => OpenMeteoClient(Dio(toolBaseOptions())),
);
