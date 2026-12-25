// Open-Meteo sends the forecast's hours, days and sun times as the place's
// wall clock ("2027-03-14T02:00", timezone=auto). Read as the device's local
// time, an hour the device's own zone skips (its spring-forward hour) moved
// on an hour, so the Hourly strip showed one hour twice (TOOLS-54 line 4).
// The spring-forward case needs a device zone with daylight saving time
// (TZ=America/New_York, Europe/Berlin, America/Santiago) and is skipped,
// saying so, elsewhere; the current-hour case needs a zone other than UTC.
import 'dart:ui' show Locale;

import 'package:buddy/features/weather/weather_labels.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

const _place = GeoCity(name: 'Tokyo', lat: 35.68, lon: 139.65);
const _tokyoOffset = Duration(hours: 9);

String _two(int n) => n.toString().padLeft(2, '0');

String _date(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// [t]'s fields as Open-Meteo writes an hour on the place's clock.
String _stamp(DateTime t) => '${_date(t)}T${_two(t.hour)}:${_two(t.minute)}';

/// Open-Meteo answering in Tokyo's time: the hours [hours] (wall clocks
/// flagged UTC), and the first one's day with its sunrise and sunset.
Dio _service(List<DateTime> hours) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.uri.host.startsWith('air-quality')) {
          handler.resolve(Response(requestOptions: options, data: null));
          return;
        }
        final imperial =
            options.queryParameters['temperature_unit'] == 'fahrenheit';
        final day = hours.first;
        handler.resolve(
          Response(
            requestOptions: options,
            data: <String, dynamic>{
              'utc_offset_seconds': _tokyoOffset.inSeconds,
              'current_units': {'temperature_2m': imperial ? '°F' : '°C'},
              'current': {'temperature_2m': 10, 'is_day': 1},
              'hourly': {
                'time': [for (final h in hours) _stamp(h)],
                'temperature_2m': [for (final _ in hours) 1],
                'weather_code': [for (final _ in hours) 0],
                'is_day': [for (final _ in hours) 0],
              },
              'daily': {
                'time': [_date(day)],
                'temperature_2m_max': [12],
                'temperature_2m_min': [3],
                'weather_code': [0],
                'sunrise': ['${_date(day)}T${_two(hours.first.hour)}:47'],
                'sunset': ['${_date(day)}T${_two(hours.last.hour)}:05'],
              },
            },
          ),
        );
      },
    ),
  );

Future<List<DateTime?>> _hoursShown(List<DateTime> hours) async {
  final report = (await OpenMeteoClient(
    _service(hours),
  ).fetchReports(_place))!.metric!;
  return [for (final h in report.hourly) h.at];
}

/// The next day, from tomorrow on, with an hour the device's clock skips,
/// and that hour; null in a zone without daylight saving time.
final (DateTime, int)? _springForward = () {
  final now = DateTime.now();
  for (var d = 1; d < 800; d++) {
    final day = DateTime(now.year, now.month, now.day + d);
    for (var h = 0; h < 24; h++) {
      if (DateTime(day.year, day.month, day.day, h).hour != h) {
        return (DateTime.utc(day.year, day.month, day.day), h);
      }
    }
  }
  return null;
}();

void main() {
  late AppLocalizations l10n;
  setUpAll(() async {
    await initializeDateFormatting('en');
    l10n = lookupAppLocalizations(const Locale('en'));
  });

  test('the hours, the day and the sun times keep the place\'s own clock, '
      'whatever the device zone', () async {
    final hours = [for (var h = 0; h < 6; h++) DateTime.utc(2027, 3, 14, h)];
    final report = (await OpenMeteoClient(
      _service(hours),
    ).fetchReports(_place))!.metric!;

    expect([for (final h in report.hourly) h.at], hours);
    expect(report.daily.single.at, DateTime.utc(2027, 3, 14));
    expect(report.sun?.sunriseAt, DateTime.utc(2027, 3, 14, 0, 47));
    expect(report.sun?.sunsetAt, DateTime.utc(2027, 3, 14, 5, 5));
  });

  test(
    'the Hourly strip starts at the place\'s current hour',
    () async {
      var now = DateTime.now().toUtc();
      if (now.minute == 59 && now.second > 50) {
        await Future<void>.delayed(const Duration(seconds: 12));
        now = DateTime.now().toUtc();
      }
      final inTokyo = now.add(_tokyoOffset);
      final current = DateTime.utc(
        inTokyo.year,
        inTokyo.month,
        inTokyo.day,
        inTokyo.hour,
      );
      final hours = [
        for (var h = -2; h < 4; h++) current.add(Duration(hours: h)),
      ];

      expect(await _hoursShown(hours), hours.skip(2).toList());
    },
    skip: DateTime.now().timeZoneOffset == Duration.zero
        ? 'the device keeps UTC, where its clock and the place\'s compare '
              'alike; run it under another zone'
        : false,
  );

  test(
    'on the device\'s spring-forward day the Hourly strip shows each hour '
    'once',
    () async {
      final (day, skipped) = _springForward!;
      final first = skipped < 2 ? 0 : skipped - 2;
      final hours = [
        for (var h = first; h < first + 6 && h < 24; h++)
          DateTime.utc(day.year, day.month, day.day, h),
      ];
      final report = (await OpenMeteoClient(
        _service(hours),
      ).fetchReports(_place))!.metric!;

      expect(
        [for (final h in report.hourly) hourLabel(l10n, h.at, h.time)],
        [for (final h in hours) hourLabel(l10n, h, '')],
      );
    },
    skip: _springForward == null
        ? '${DateTime(2026).timeZoneName} keeps no daylight saving time, so '
              'no hour is skipped; run it under TZ=America/New_York or '
              'Europe/Berlin'
        : false,
  );
}
