import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';
import 'support/weather_reports.dart';

const _pudong = GeoCity(
  name: '浦东',
  country: '中国',
  countryCode: 'CN',
  lat: 32.1754493,
  lon: 120.7196343,
);

class _Geocoder extends PhotonGeocoder {
  _Geocoder() : super(Dio());
  int searches = 0;
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) async {
    searches++;
    return [
      _pudong,
      const GeoCity(
        name: '浦东',
        country: 'United States',
        countryCode: 'US',
        lat: 1,
        lon: 2,
      ),
    ];
  }
}

class _Forecast extends OpenMeteoClient {
  _Forecast() : super(Dio());
  final places = <GeoCity>[];
  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    places.add(place);
    return bothUnits((unit) => WeatherReport(city: place.label, unit: unit));
  }
}

class _DictionaryMiss extends YoudaoDictionaryService {
  _DictionaryMiss() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

class _DictionaryHit extends YoudaoDictionaryService {
  _DictionaryHit() : super(Dio());
  final requests = <String>[];
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async {
    requests.add(word);
    return YoudaoEntry(
      word: word,
      direction: DictDirection.en2zh,
      definitions: ['meaning'],
    );
  }
}

class _StreamLlm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Fx extends FxClient {
  _Fx(this.source);
  final FxSource source;
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async => (rate: 0.92, asOf: '2026-10-30', source: source);
  @override
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async => [];
}

Future<void> _weatherPhase(ProviderContainer c, WeatherPhase phase) {
  final done = Completer<void>();
  final sub = c.listen(weatherControllerProvider, (_, state) {
    if (state.phase == phase && !done.isCompleted) done.complete();
  });
  return done.future
      .timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          throw TestFailure(
            'Expected $phase; got ${c.read(weatherControllerProvider).phase}',
          );
        },
      )
      .whenComplete(sub.close);
}

void main() {
  testWidgets('REG-121.13 new Lookup remains available during enrichment', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dictionary = _DictionaryHit();
    final llm = _StreamLlm();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      for (final stream in llm.streams) {
        await stream.close();
      }
      c.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.dailySentence.enabled', false);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      unawaited(
        c.read(dictionaryControllerProvider.notifier).lookup('serendipity'),
      );
      await pumpEventQueue();
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await tester.pump();
    expect(c.read(dictionaryControllerProvider).enrichPending, isTrue);
    final field = tester.widget<TextField>(find.byType(TextField));
    field.controller!.text = 'ephemeral';
    await tester.pump();
    expect(findTooltip('Look up'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(findTooltip('Look up'));
      await pumpEventQueue();
    });
    expect(dictionary.requests, ['serendipity', 'ephemeral']);
  });

  testWidgets('localized China custom chip remembers and bypasses geocoding', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final geocoder = _Geocoder();
    final forecast = _Forecast();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        photonGeocoderProvider.overrideWithValue(geocoder),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setString(
            'weather.savedCities',
            jsonEncode([const CityChip(city: '浦东', country: 'China').toJson()]),
          );
      await c.read(savedCitiesProvider.notifier).ready;
      await c.read(weatherUnitProvider.notifier).ready;
      await c.read(waqiTokenProvider.notifier).ready;
      await c.read(airQualitySourceProvider.notifier).ready;
    });
    await tester.pumpWidget(l10nProviderHost(c, const WeatherScreen()));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final choosing = _weatherPhase(c, WeatherPhase.choosing);
      await tester.tap(find.text('浦东'));
      await choosing;
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final fetched = _weatherPhase(c, WeatherPhase.error);
      await tester.tap(find.text('中国'));
      await fetched;
    });
    await tester.pumpAndSettle();
    const origin = CityChip(city: '浦东', country: 'China');
    expect(c.read(savedCitiesProvider).single.place?.lat, _pudong.lat);
    expect(geocoder.searches, 1);
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final fetched = _weatherPhase(c, WeatherPhase.error);
      await tester.tap(find.text('浦东').last);
      await fetched;
    });
    await tester.pumpAndSettle();
    expect(geocoder.searches, 1);
    expect(forecast.places.last.lon, _pudong.lon);
    final reloaded = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    await tester.runAsync(() async {
      await reloaded.read(savedCitiesProvider.notifier).ready;
    });
    expect(reloaded.read(savedCitiesProvider).single.lat, _pudong.lat);
    reloaded.dispose();
    expect(
      c.read(savedCitiesProvider).singleWhere((c) => c == origin).lat,
      _pudong.lat,
    );
    await tester.runAsync(() async {
      await c.read(savedCitiesProvider.notifier).add('Nanjing', 'China');
      final newChip = c.read(savedCitiesProvider).last;
      expect(newChip.countryCode, 'CN');
      await c
          .read(savedCitiesProvider.notifier)
          .remember(
            newChip,
            const GeoCity(
              name: 'Nanjing',
              country: 'US',
              countryCode: 'US',
              lat: 1,
              lon: 2,
            ),
          );
      expect(c.read(savedCitiesProvider).last.place, isNull);
    });
  });

  test(
    'poisoned persisted default coordinates repair and survive restart',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      const custom = CityChip(
        city: 'Small town',
        country: 'Other',
        countryCode: 'US',
        lat: 1,
        lon: 2,
      );
      await c
          .read(settingsRepoProvider)
          .setString(
            'weather.savedCities',
            jsonEncode([
              {
                'city': 'Paris',
                'country': 'France',
                'countryCode': 'US',
                'lat': 33.6609,
                'lon': -95.5555,
              },
              custom.toJson(),
            ]),
          );
      for (var restart = 0; restart < 2; restart++) {
        final loaded = restart == 0
            ? c
            : ProviderContainer(
                overrides: [appDatabaseProvider.overrideWithValue(db)],
              );
        await loaded.read(savedCitiesProvider.notifier).ready;
        final paris = loaded.read(savedCitiesProvider).first;
        expect(paris.countryCode, 'FR');
        expect(paris.lat, 48.8566);
        expect(paris.lon, 2.3522);
        expect(loaded.read(savedCitiesProvider).last.toJson(), custom.toJson());
        final stored =
            jsonDecode(
                  (await c
                      .read(settingsRepoProvider)
                      .getString('weather.savedCities'))!,
                )
                as List;
        expect((stored.first as Map)['countryCode'], 'FR');
        if (restart != 0) loaded.dispose();
      }
    },
  );

  testWidgets('drill down and Back keep interrupted AI text unstarred', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _StreamLlm();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        youdaoDictionaryServiceProvider.overrideWithValue(_DictionaryMiss()),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.dailySentence.enabled', false);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await tester.pumpAndSettle();
    late Future<void> first;
    await tester.runAsync(() async {
      first = c.read(dictionaryControllerProvider.notifier).lookup('rareword');
      await pumpEventQueue();
      llm.streams.single.add(
        const TextDelta('[[otherword]]\n\nMeaning: unfinished'),
      );
      await pumpEventQueue();
    });
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('otherword', findRichText: true));
      await pumpEventQueue();
      await llm.streams.first.close();
      await first;
    });
    await tester.pump();
    expect(c.read(dictionaryControllerProvider).word, 'otherword');
    await tester.tap(find.byIcon(AppIcons.back));
    await tester.pumpAndSettle();
    expect(
      c.read(dictionaryControllerProvider).markdown,
      contains('unfinished'),
    );
    expect(c.read(dictionaryControllerProvider).phase, DictPhase.stopped);
    final star = find.descendant(
      of: find.byType(SaveWordStar),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(star).onPressed, isNull);
    await tester.tap(star);
    expect(
      await tester.runAsync(() => c.read(savedWordsRepoProvider).all()),
      isEmpty,
    );
    await tester.runAsync(() async {
      await llm.streams.last.close();
    });
  });

  testWidgets('Browse double tap admits only one pending catalog add', (
    tester,
  ) async {
    final gate = Completer<void>();
    var adds = 0;
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: BrowseModelsDialog(
            provider: const ent.Provider(
              id: 'p',
              name: 'P',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.invalid',
              keyRef: 'k',
            ),
            existing: const {},
            fetch: (_) async => ['model-one'],
            onAdd: (_) async {
              adds++;
              await gate.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final add = find.byIcon(AppIcons.add);
    await tester.tap(add);
    // Deliver a second tap before the next build, then one after it.
    await tester.tap(add);
    await tester.pump();
    await tester.tap(add);
    expect(adds, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.statusCheck), findsOneWidget);
    expect(find.byIcon(AppIcons.add), findsNothing);
  });

  testWidgets('Browse failed add remains retryable without a success check', (
    tester,
  ) async {
    var adds = 0;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: BrowseModelsDialog(
            provider: const ent.Provider(
              id: 'p',
              name: 'P',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.invalid',
              keyRef: 'k',
            ),
            existing: const {},
            fetch: (_) async => ['model-one'],
            onAdd: (_) async {
              adds++;
              if (adds == 1) throw StateError('save failed');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.add));
    await tester.pumpAndSettle();
    expect(adds, 1);
    expect(find.byIcon(AppIcons.statusCheck), findsNothing);
    expect(find.byIcon(AppIcons.add), findsOneWidget);
    await tester.tap(find.byIcon(AppIcons.add));
    await tester.pumpAndSettle();
    expect(adds, 2);
    expect(find.byIcon(AppIcons.statusCheck), findsOneWidget);
  });

  for (final language in ['en', 'zh']) {
    for (final scale in [1.5, 2.0]) {
      for (final credit in [false, true]) {
        testWidgets(
          'Currency 360dp fits $language scale $scale credit $credit',
          (tester) async {
            tester.view.physicalSize = const Size(360, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final db = AppDatabase(NativeDatabase.memory());
            final fx = _Fx(
              credit ? FxSource.exchangeRateApi : FxSource.frankfurter,
            );
            final c = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                fxClientProvider.overrideWithValue(fx),
                fxHistoryClientProvider.overrideWithValue(fx),
              ],
            );
            addTearDown(() async {
              c.dispose();
              await db.close();
            });
            await tester.runAsync(() async {
              await c
                  .read(convertPrefsProvider.notifier)
                  .update(
                    (p) => p.copyWith(
                      curFrom: 'USD',
                      curTo: 'EUR',
                      curAmount: '1',
                    ),
                  );
              await c
                  .read(currencyControllerProvider.notifier)
                  .convert(amount: 1, from: 'USD', to: 'EUR');
            });
            await tester.pumpWidget(
              l10nProviderHost(
                c,
                Builder(
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(scale)),
                    child: const ConvertScreen(),
                  ),
                ),
                locale: Locale(language),
                theme: l10nTheme(themeSize: 20),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('0.92 EUR'), findsOneWidget);
            expect(tester.takeException(), isNull);
            expect(find.byType(ErrorWidget), findsNothing);
            expect(
              c.read(currencyControllerProvider).result?.source,
              fx.source,
            );
            await tester.scrollUntilVisible(
              find.byType(SourcesSection),
              250,
              scrollable: find
                  .descendant(
                    of: find.byType(ListView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            final sources = tester.widget<SourcesSection>(
              find.byType(SourcesSection),
            );
            final spot = sources.sources.singleWhere(
              (source) => source.contribution == SourceContribution.spotRate,
            );
            expect(
              spot.url,
              credit
                  ? 'https://www.exchangerate-api.com'
                  : 'https://frankfurter.dev',
            );
            expect(spot.date, c.read(currencyControllerProvider).result!.asOf);
            if (credit) {
              expect(spot.title, 'Rates By Exchange Rate API');
              expect(find.text('Rates By Exchange Rate API'), findsOneWidget);
              expect(spot.url, 'https://www.exchangerate-api.com');
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
