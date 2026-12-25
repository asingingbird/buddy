import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../features/weather/weather_report.dart';
import '../../features/weather/weather_settings.dart';
import '../../ui/source_attribution.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import 'tool_service_failure.dart';

class WaqiTokenRejected implements Exception {
  const WaqiTokenRejected();
}

/// Fetches the nearest monitoring station's air quality from WAQI (aqicn.org).
/// The geo feed chooses the station; no distance limit is applied, and station
/// identity and coordinates are deliberately not included in the report/UI.
///
/// Requires a free token from the Air quality source sheet. Returns null when
/// no token or station reading is available, or a request fails. Rejected tokens
/// throw WaqiTokenRejected so the caller can explain the Open-Meteo fallback.
class WaqiClient {
  WaqiClient(this._dio, this._token);
  final Dio _dio;
  final String _token;

  /// Attribution for a report whose AQI came from here. WAQI's terms require
  /// crediting the source, and the footer should name the backend that actually
  /// supplied the number rather than implying it was an Open-Meteo estimate.
  static const source = WeatherSource(
    title: 'WAQI',
    url: 'https://aqicn.org',
    contribution: SourceContribution.stationAirQuality,
    licence: 'WAQI terms',
    licenceUrl: 'https://aqicn.org/data-platform/tos/',
  );

  bool get isConfigured => _token.trim().isNotEmpty;

  /// The reported AQI is on the US EPA 0–500 scale (WAQI's default index).
  /// WAQI's geo endpoint selects the nearest station at any distance.
  Future<AirQuality?> fetch(
    double lat,
    double lon, {
    LlmCancelToken? cancel,
  }) async {
    if (!isConfigured) return null;
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://api.waqi.info/feed/geo:$lat;$lon/',
        queryParameters: {'token': _token.trim()},
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      final data = resp.data;
      if (data?['status'] == 'error' &&
          RegExp(
            r'(invalid.*(key|token)|token.*(invalid|expired)|key.*(invalid|expired))',
            caseSensitive: false,
          ).hasMatch('${data?['data']}')) {
        throw const WaqiTokenRejected();
      }
      if (data == null || data['status'] != 'ok') return null;
      final d = data['data'];
      if (d is! Map<String, dynamic>) return null;
      final aqi = _asInt(d['aqi']);
      if (aqi == null) return null;
      return AirQuality(
        aqi: aqi,
        observedAt: d['time'] is Map
            ? (d['time'] as Map)['s'] as String?
            : null,
        // The canonical English band WAQI itself publishes — kept for the log
        // and the cached payload. The panel derives the band from `aqi` on
        // `scale` and names it in the user's language.
        category: _usCategory(aqi),
        scale: AqiScale.us,
        dominantPollutant: _pollutantLabel(d['dominentpol'] as String?),
      );
    } on WaqiTokenRejected {
      rethrow;
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      AppLog.error('waqi', 'fetch failed', e, s);
      return null;
    }
  }

  static int? _asInt(Object? v) {
    if (v is num) return v.round();
    if (v is String) return double.tryParse(v.trim())?.round();
    return null;
  }

  static String? _pollutantLabel(String? code) {
    switch (code) {
      case 'pm25':
        return 'PM2.5';
      case 'pm10':
        return 'PM10';
      case 'o3':
        return 'Ozone';
      case 'no2':
        return 'NO₂';
      case 'so2':
        return 'SO₂';
      case 'co':
        return 'CO';
      default:
        return code == null || code.isEmpty ? null : code.toUpperCase();
    }
  }

  static String _usCategory(int aqi) {
    if (aqi <= 50) return 'Good';
    if (aqi <= 100) return 'Moderate';
    if (aqi <= 150) return 'Unhealthy (Sensitive)';
    if (aqi <= 200) return 'Unhealthy';
    if (aqi <= 300) return 'Very Unhealthy';
    return 'Hazardous';
  }
}

final waqiClientProvider = Provider<WaqiClient>((ref) {
  final token = ref.watch(waqiTokenProvider);
  return WaqiClient(Dio(toolBaseOptions()), token);
});
