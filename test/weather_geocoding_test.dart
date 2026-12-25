import 'dart:convert';
import 'dart:io';

import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/source_attribution.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves recorded fixture payloads (or a scripted failure) instead of hitting
/// the network, so these tests are deterministic and offline.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  /// Maps a request to a JSON body string; throwing simulates a transport error.
  final String Function(RequestOptions options) handler;

  final requestedUris = <Uri>[];
  final sentUserAgents = <String?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedUris.add(options.uri);
    sentUserAgents.add(options.headers['User-Agent'] as String?);
    final body = handler(options);
    return ResponseBody.fromBytes(
      utf8.encode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

String _fixture(String name) =>
    File('test/fixtures/$name.json').readAsStringSync();

Dio _dioServing(String Function(RequestOptions) handler) {
  final dio = Dio()..httpClientAdapter = _FakeAdapter(handler);
  return dio;
}

void main() {
  group('PhotonGeocoder', () {
    test('ranks the prominent Mountain View first (Open-Meteo ranked a '
        '2,837-person town above the city of 80,435)', () async {
      final geo = PhotonGeocoder(
        _dioServing((_) => _fixture('photon_mountain_view')),
      );

      final results = await geo.searchCities('Mountain View');

      expect(results, isNotEmpty);
      expect(results.first.name, 'Mountain View');
      expect(results.first.admin1, 'California');
      expect(results.first.county, 'Santa Clara');
      // The Arkansas village must still be offered, just not first.
      expect(results.any((c) => c.admin1 == 'Arkansas'), isTrue);
    });

    test('finds Shanghai\'s 浦东新区, which Open-Meteo omits entirely', () async {
      final geo = PhotonGeocoder(_dioServing((_) => _fixture('photon_pudong')));

      final results = await geo.searchCities('浦东');

      expect(results, isNotEmpty);
      expect(results.first.name, '浦东新区');
      expect(results.first.admin1, '上海市');
    });

    test(
      'drops non-settlement hits (bus stops, rail stations, boundaries)',
      () async {
        final geo = PhotonGeocoder(
          _dioServing((_) => _fixture('photon_pudong')),
        );

        final results = await geo.searchCities('浦东');

        // The fixture contains 浦东大道 rail stations and a bus stop.
        expect(results.every((c) => !c.name.contains('浦东大道')), isTrue);
        expect(results.every((c) => !c.name.contains('航站楼')), isTrue);
      },
    );

    test(
      'collapses 上海 reported at two administrative levels into one row',
      () async {
        final geo = PhotonGeocoder(
          _dioServing((_) => _fixture('photon_shanghai')),
        );

        final results = await geo.searchCities('上海');

        // Photon returns 上海市 as BOTH a `state` relation (R913067) and a `city`
        // node (N778910398) ~0.001° apart. Left alone they rendered as two
        // identical "上海市, 中国" rows — unpickable.
        expect(results.where((c) => c.name == '上海市').length, 1);
        expect(results.first.name, '上海市');
      },
    );

    test('drops a verbatim repeat of the same OSM object', () async {
      final geo = PhotonGeocoder(
        _dioServing((_) => _fixture('photon_shanghai')),
      );

      final results = await geo.searchCities('上海');

      final ids = results.map((c) => '${c.name}@${c.lat},${c.lon}').toList();
      expect(ids.length, ids.toSet().length);
    });

    test('every candidate row is visibly distinct (the whole point of the '
        'picker)', () async {
      for (final fx in [
        'photon_shanghai',
        'photon_mountain_view',
        'photon_pudong',
      ]) {
        final geo = PhotonGeocoder(_dioServing((_) => _fixture(fx)));
        final labels = (await geo.searchCities(
          'q',
        )).map((c) => c.label).toList();
        expect(
          labels.length,
          labels.toSet().length,
          reason: 'dupe rows in $fx',
        );
      }
    });

    test('does not send lang= (Photon supports only default/de/en/fr, and the '
        'default already returns native CJK names)', () async {
      final adapter = _FakeAdapter((_) => _fixture('photon_pudong'));
      final geo = PhotonGeocoder(Dio()..httpClientAdapter = adapter);

      await geo.searchCities('浦东');

      expect(
        adapter.requestedUris.single.queryParameters.containsKey('lang'),
        isFalse,
      );
    });

    test(
      'sends an identifying User-Agent (Photon 403s the default Dart one)',
      () async {
        final adapter = _FakeAdapter((_) => _fixture('photon_shanghai'));
        final geo = PhotonGeocoder(Dio()..httpClientAdapter = adapter);

        await geo.searchCities('上海');

        expect(adapter.sentUserAgents.single, isNotNull);
        expect(adapter.sentUserAgents.single, contains('buddy'));
        expect(adapter.sentUserAgents.single, isNot(startsWith('Dart/')));
      },
    );

    test(
      'reports an outage as a ToolServiceFailure, distinct from no matches, '
      'so the caller can fall back and still say the service was unreachable',
      () async {
        final geo = PhotonGeocoder(
          _dioServing((_) {
            throw const SocketException('offline');
          }),
        );

        await expectLater(
          geo.searchCities('Paris'),
          throwsA(isA<ToolServiceFailure>()),
        );
      },
    );
  });

  group('OpenMeteoClient geocoding (fallback role)', () {
    test(
      're-sorts by population, since Open-Meteo does not rank by prominence',
      () async {
        final client = OpenMeteoClient(
          _dioServing((_) => _fixture('openmeteo_mountain_view')),
        );

        final results = await client.searchCities('Mountain View');

        // Raw fixture order puts Arkansas (pop 2,837) first.
        expect(results.first.admin1, 'California');
        expect(results.first.population, 80435);
        final pops = results.map((c) => c.population).whereType<int>().toList();
        final sorted = List<int>.of(pops)
          ..sort((int a, int b) => b.compareTo(a));
        expect(pops, orderedEquals(sorted));
      },
    );

    test('captures admin2 as county for disambiguation', () async {
      final client = OpenMeteoClient(
        _dioServing((_) => _fixture('openmeteo_mountain_view')),
      );

      final results = await client.searchCities('Mountain View');

      expect(results.first.county, contains('Santa Clara'));
    });
  });

  group('geocoder attribution in report sources', () {
    /// Serves the forecast fixture for any forecast/air-quality request.
    OpenMeteoClient forecastClient() => OpenMeteoClient(
      _dioServing((o) {
        if (o.uri.host.startsWith('air-quality')) {
          return jsonEncode(<String, Object?>{});
        }
        return _fixture('openmeteo_forecast_mtv');
      }),
    );

    test('a Photon-resolved place credits Photon/OpenStreetMap (ODbL requires '
        'attribution)', () async {
      const place = GeoCity(
        lat: 37.3894,
        lon: -122.0832,
        name: 'Mountain View',
        county: 'Santa Clara',
        admin1: 'California',
        source: GeoSource.photon,
      );

      // The recorded °F answer serves both requests; only °F matches it.
      final report = (await forecastClient().fetchReports(place))?.imperial;

      final titles = report!.sources.map((s) => s.title).toList();
      expect(titles, contains('Open-Meteo')); // forecast data
      expect(titles, contains('Photon (OpenStreetMap)')); // geocoder
      expect(
        report.sources.firstWhere((s) => s.title.contains('Photon')).url,
        'https://photon.komoot.io',
      );
    });

    test('an Open-Meteo-resolved place is not credited twice', () async {
      const place = GeoCity(
        lat: 37.3894,
        lon: -122.0832,
        name: 'Mountain View',
        source: GeoSource.openMeteo,
      );

      // The recorded °F answer serves both requests; only °F matches it.
      final report = (await forecastClient().fetchReports(place))?.imperial;

      expect(report!.sources.map((s) => s.title).toSet(), {'Open-Meteo'});
      expect(
        report.sources.where(
          (s) => s.contribution == SourceContribution.placeSearch,
        ),
        isEmpty,
      );
    });

    test('a place with no geocoder (device reverse-geocode) credits only the '
        'forecast', () async {
      const place = GeoCity(lat: 37.3894, lon: -122.0832, name: 'Here');

      // The recorded °F answer serves both requests; only °F matches it.
      final report = (await forecastClient().fetchReports(place))?.imperial;

      expect(report!.sources.map((s) => s.title).toSet(), {'Open-Meteo'});
      expect(
        report.sources.where(
          (s) => s.contribution == SourceContribution.placeSearch,
        ),
        isEmpty,
      );
    });

    test(
      'source survives a JSON round-trip, so a recent city keeps its credit',
      () {
        const c = GeoCity(lat: 1, lon: 2, name: 'X', source: GeoSource.photon);
        final back = GeoCity.fromJson(jsonDecode(jsonEncode(c.toJson())));
        expect(back!.source, GeoSource.photon);
      },
    );

    test('an unknown persisted source name degrades to null, not a crash', () {
      final back = GeoCity.fromJson({
        'lat': 1.0,
        'lon': 2.0,
        'name': 'X',
        'source': 'some_retired_geocoder',
      });
      expect(back!.source, isNull);
    });

    test('Photon stamps its own results', () async {
      final geo = PhotonGeocoder(
        _dioServing((_) => _fixture('photon_mountain_view')),
      );

      final results = await geo.searchCities('Mountain View');

      expect(results.every((c) => c.source == GeoSource.photon), isTrue);
    });

    test('Open-Meteo stamps its own results', () async {
      final client = OpenMeteoClient(
        _dioServing((_) => _fixture('openmeteo_mountain_view')),
      );

      final results = await client.searchCities('Mountain View');

      expect(results.every((c) => c.source == GeoSource.openMeteo), isTrue);
    });
  });

  group('GeoCity', () {
    test('label includes county so same-state candidates differ', () {
      const c = GeoCity(
        lat: 37.4,
        lon: -122.1,
        name: 'Mountain View',
        county: 'Santa Clara',
        admin1: 'California',
        country: 'United States',
      );
      expect(c.label, 'Mountain View, Santa Clara, California, United States');
    });

    test('county survives a JSON round-trip', () {
      const c = GeoCity(
        lat: 1,
        lon: 2,
        name: 'X',
        county: 'Kent',
        admin1: 'England',
      );
      final back = GeoCity.fromJson(jsonDecode(jsonEncode(c.toJson())));
      expect(back!.county, 'Kent');
    });
  });

  group('WeatherController geocoding fallback', () {
    /// Builds a container whose geocoders are backed by fixtures/failures.
    ProviderContainer containerWith({
      required String Function(RequestOptions) photon,
      required String Function(RequestOptions) openMeteo,
    }) {
      final c = ProviderContainer(
        overrides: [
          photonGeocoderProvider.overrideWithValue(
            PhotonGeocoder(_dioServing(photon)),
          ),
          openMeteoClientProvider.overrideWithValue(
            OpenMeteoClient(_dioServing(openMeteo)),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test(
      'uses Photon when it returns hits, and never calls Open-Meteo',
      () async {
        var openMeteoCalls = 0;
        final c = containerWith(
          photon: (_) => _fixture('photon_mountain_view'),
          openMeteo: (_) {
            openMeteoCalls++;
            return _fixture('openmeteo_mountain_view');
          },
        );

        await c.read(weatherControllerProvider.notifier).fetch('Mountain View');

        final state = c.read(weatherControllerProvider);
        expect(state.phase, WeatherPhase.choosing);
        // Photon's prominent city leads the picker.
        expect(state.candidates.first.admin1, 'California');
        expect(state.candidates.first.county, 'Santa Clara');
        expect(openMeteoCalls, 0);
      },
    );

    test('falls back to Open-Meteo when Photon fails', () async {
      final c = containerWith(
        photon: (_) => throw const SocketException('photon down'),
        openMeteo: (_) => _fixture('openmeteo_mountain_view'),
      );

      await c.read(weatherControllerProvider.notifier).fetch('Mountain View');

      final state = c.read(weatherControllerProvider);
      expect(state.phase, WeatherPhase.choosing);
      // Open-Meteo's raw order led with Arkansas; the re-sort must still apply.
      expect(state.candidates.first.admin1, 'California');
    });

    test(
      'falls back to Open-Meteo when Photon returns no usable place',
      () async {
        final c = containerWith(
          photon: (_) => jsonEncode({
            'type': 'FeatureCollection',
            'features': <Object?>[],
          }),
          openMeteo: (_) => _fixture('openmeteo_mountain_view'),
        );

        await c.read(weatherControllerProvider.notifier).fetch('Mountain View');

        expect(c.read(weatherControllerProvider).candidates, isNotEmpty);
      },
    );

    test(
      'keeps same-named places in one state as separate candidates',
      () async {
        final c = containerWith(
          photon: (_) => _fixture('photon_mountain_view'),
          openMeteo: (_) => _fixture('openmeteo_mountain_view'),
        );

        await c.read(weatherControllerProvider.notifier).fetch('Mountain View');

        final cands = c.read(weatherControllerProvider).candidates;
        final californian = cands
            .where((x) => x.admin1 == 'California')
            .toList();
        // Santa Clara and Contra Costa both survive dedup.
        expect(californian.length, greaterThan(1));
        expect(californian.map((x) => x.county), contains('Contra Costa'));
      },
    );
  });
}
