import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import 'tool_service_failure.dart';
import 'weather_openmeteo.dart';

/// City search backed by Photon (Komoot), an OpenStreetMap geocoder.
///
/// Open-Meteo's geocoder is the weather source's own, but its city search is
/// weak in two ways that made the picker unusable:
///  - it does NOT rank by prominence. "Mountain View" returned an Arkansas town
///    of 2,837 people ahead of the California city of 80,435, with unrelated
///    places (Villa Park, Edgewood) mixed in.
///  - it omits many districts entirely. "浦东" returned four obscure villages in
///    Zhejiang/Jiangsu/Guangxi and never Shanghai's Pudong, so the place the user
///    wanted simply could not be picked.
///
/// Photon fixes both, needs no API key, and returns `county` — often the only
/// thing distinguishing two same-named places in one state. It is used as the
/// PRIMARY search with Open-Meteo as fallback, because Photon explicitly offers
/// no availability guarantee ("please be fair — extensive usage will be
/// throttled").
class PhotonGeocoder {
  PhotonGeocoder(this._dio);

  final Dio _dio;

  static const _base = 'https://photon.komoot.io/api/';

  /// Photon rejects Dio's default `Dart/x.y (dart:io)` User-Agent with HTTP 403,
  /// so it MUST be overridden. An identifying UA is also what Photon's terms of
  /// use ask for. Verified live: default Dart UA -> 403, this UA -> 200.
  /// The one request that names the app (owner, 2026-11-26, Photon agent B);
  /// the other clients send `neutralUserAgent` or dart:io's own
  /// `Dart/x.y (dart:io)`, and neither names it.
  static const _userAgent =
      'Buddy/1.0 (+https://asingingbird.github.io/buddy/)';

  /// OSM place values worth offering for a WEATHER lookup: settlements and
  /// administrative areas, not streets, shops or houses. Photon happily returns
  /// `house` and `street` hits ("浦东大道"), which are noise here.
  static const _placeValues = <String>{
    'city',
    'town',
    'village',
    'hamlet',
    'suburb',
    'borough',
    'district',
    'municipality',
    'county',
    'state',
    'province',
    'region',
    'country',
    'island',
  };

  /// Two same-named hits within this many degrees (~2 km) are treated as one
  /// place reported at different administrative levels, not as rival candidates.
  static const _dupDegrees = 0.02;

  /// Geocodes [city] into candidate locations, most prominent first (Photon's
  /// own ordering). Returns an empty list for no match; request failures throw
  /// a typed ToolServiceFailure so callers can distinguish an outage.
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        _base,
        queryParameters: {
          'q': city,
          // Over-fetch: filtering out streets/houses below would otherwise leave
          // too few settlements to choose from.
          'limit': count * 3,
          // NOTE: no `lang`. Photon supports only default/de/en/fr, and the
          // DEFAULT already returns native names ("浦东新区", "上海市"), which is
          // what a CJK query needs.
        },
        options: Options(
          responseType: ResponseType.json,
          headers: const {'User-Agent': _userAgent},
        ),
        cancelToken: cancel?.dioToken,
      );
      final features = resp.data?['features'];
      if (features is! List) return const [];

      final out = <GeoCity>[];
      final seenOsm = <String>{};
      for (final f in features.whereType<Map<String, dynamic>>()) {
        final props = (f['properties'] as Map?)?.cast<String, dynamic>();
        final geom = (f['geometry'] as Map?)?.cast<String, dynamic>();
        if (props == null || geom == null) continue;

        // Photon can repeat one OSM object verbatim in a single response.
        final osmId = '${props['osm_type'] ?? ''}${props['osm_id'] ?? ''}';
        if (osmId.isNotEmpty && !seenOsm.add(osmId)) continue;

        // Settlements and admin areas only.
        final osmKey = props['osm_key'] as String?;
        final osmValue = props['osm_value'] as String?;
        if (osmKey != 'place' || !_placeValues.contains(osmValue)) continue;

        final coords = geom['coordinates'];
        if (coords is! List || coords.length < 2) continue;
        final lon = (coords[0] as num?)?.toDouble();
        final lat = (coords[1] as num?)?.toDouble();
        final name = (props['name'] as String?)?.trim();
        if (lat == null || lon == null || name == null || name.isEmpty) {
          continue;
        }

        final state = (props['state'] as String?)?.trim();
        final county = (props['county'] as String?)?.trim();
        final country = (props['country'] as String?)?.trim();

        // One place often arrives at several administrative levels — 上海 comes
        // back as both a `state` relation and a `city` node ~0.001° apart, which
        // rendered as two identical "上海市, 中国" rows in the picker. Those differ
        // in their state/county fields, so a field-based key won't catch them;
        // collapse on name + proximity instead. Photon ranks by prominence, so
        // the first (most prominent) form is the one kept.
        if (out.any(
          (c) =>
              c.name == name &&
              (c.lat - lat).abs() < _dupDegrees &&
              (c.lon - lon).abs() < _dupDegrees,
        )) {
          continue;
        }

        out.add(
          GeoCity(
            lat: lat,
            lon: lon,
            name: name,
            admin1: (state != null && state.isNotEmpty) ? state : null,
            county: (county != null && county.isNotEmpty) ? county : null,
            country: (country != null && country.isNotEmpty) ? country : null,
            countryCode: (props['countrycode'] as String?)?.trim(),
            source: GeoSource.photon,
          ),
        );
        if (out.length >= count) break;
      }
      return out;
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      AppLog.error('photon', 'geocode failed for "$city"', e, s);
      throw ToolServiceFailure(e);
    }
  }
}

final photonGeocoderProvider = Provider<PhotonGeocoder>(
  (ref) => PhotonGeocoder(Dio(toolBaseOptions())),
);
