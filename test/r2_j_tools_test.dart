import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/regional_amount.dart';
import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_result.dart';
import 'package:buddy/features/weather/weather_aqi_sheet.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/services/weather/weather_waqi.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Wire implements HttpClientAdapter {
  _Wire(this.body);
  final String? body;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (body == null) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
      );
    }
    return ResponseBody.fromString(
      body!,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dio(String? body) => Dio()..httpClientAdapter = _Wire(body);

class _DictionaryMiss extends YoudaoDictionaryService {
  _DictionaryMiss() : super(_dio(null));
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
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

void main() {
  testWidgets('dictionary outage offers Retry on the shared error surface', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        youdaoDictionaryServiceProvider.overrideWithValue(
          YoudaoDictionaryService(_dio(null)),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'apple');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.actionRetry), findsOneWidget);
    await tester.tap(find.text(l10n.actionRetry));
    await tester.pumpAndSettle();
    expect(find.text(l10n.actionRetry), findsOneWidget);
  });

  testWidgets('WAQI token is obscured until reveal is tapped', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => AqiSettingsSheet.show(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.tap(find.byIcon(Icons.visibility));
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isFalse);
  });

  test(
    'dictionary service failure still uses configured AI fallback',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _StreamLlm();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(
            YoudaoDictionaryService(_dio(null)),
          ),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      final running = c
          .read(dictionaryControllerProvider.notifier)
          .lookup('apple');
      await pumpEventQueue();
      llm.streams.single.add(const TextDelta('definition'));
      await llm.streams.single.close();
      await running;
      expect(c.read(dictionaryControllerProvider).phase, DictPhase.done);
      expect(c.read(dictionaryControllerProvider).source, DictSource.ai);
    },
  );

  test('geocoder outage produces error rather than no matches', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        photonGeocoderProvider.overrideWithValue(PhotonGeocoder(_dio(null))),
        openMeteoClientProvider.overrideWithValue(OpenMeteoClient(_dio(null))),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(weatherControllerProvider.notifier).fetch('London');
    expect(c.read(weatherControllerProvider).phase, WeatherPhase.error);
    expect(c.read(weatherControllerProvider).candidates, isEmpty);
  });

  test('tool clients have bounded connection and response timeouts', () {
    final options = toolBaseOptions();
    expect(options.connectTimeout, const Duration(seconds: 8));
    expect(options.receiveTimeout, const Duration(seconds: 8));
  });

  testWidgets('regional input rejects another decimal and respects grouping', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    expect(parseRegionalAmount('1,000'), 1000);
    expect(parseRegionalAmount('1.2.3'), isNull);
    expect(parseRegionalAmount('1,2'), isNull);
    final formatter = RegionalAmountFormatter();
    const oldValue = TextEditingValue(text: '1.2');
    expect(
      formatter.formatEditUpdate(
        oldValue,
        const TextEditingValue(text: '1.2.3'),
      ),
      oldValue,
    );
    tester.platformDispatcher.localeTestValue = const Locale('de', 'DE');
    expect(parseRegionalAmount('1.234,56'), 1234.56);
    expect(parseRegionalAmount('1,5'), 1.5);
  });

  for (final locale in [
    const Locale('C'),
    const Locale.fromSubtags(
      languageCode: 'yue',
      scriptCode: 'Hant',
      countryCode: 'HK',
    ),
  ]) {
    testWidgets('Convert opens both tabs without intl data for $locale', (
      tester,
    ) async {
      tester.platformDispatcher.localeTestValue = locale;
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          fxClientProvider.overrideWithValue(FxClient(_dio(null))),
          fxHistoryClientProvider.overrideWithValue(FxClient(_dio(null))),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await c
          .read(convertPrefsProvider.notifier)
          .update((p) => p.copyWith(curTo: 'USD'));
      await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(parseRegionalAmount('1.5'), 1.5);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(ConvertScreen)),
      );
      await tester.tap(find.text(l10n.convertUnitsTab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
    });
  }

  for (final hasPrevious in [false, true]) {
    test(
      'Summarize buffers JSON and Stop keeps prior result ($hasPrevious)',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final llm = _StreamLlm();
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(llm),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await c
            .read(settingsRepoProvider)
            .setString(
              'scribe.history',
              jsonEncode([
                ScribeEntry(
                  id: 'one',
                  input: 'input',
                  summary: hasPrevious
                      ? const SummaryResult(tldr: 'Good old summary')
                      : null,
                ).toJson(),
              ]),
            );
        final ctl = c.read(scribeControllerProvider.notifier);
        await pumpEventQueue();
        await c.read(scribeModelProvider.notifier).set('p/m');
        final running = ctl.run('one');
        await pumpEventQueue();
        llm.streams.single.add(
          const TextDelta('{"title":"New","tldr":"Half a'),
        );
        await pumpEventQueue();
        var entry = c.read(scribeControllerProvider).entries.single;
        expect(entry.output, isEmpty);
        expect(entry.summary?.tldr, hasPrevious ? 'Good old summary' : null);
        ctl.stop('one');
        llm.streams.single.add(const TextDelta(' discarded"}'));
        await llm.streams.single.close();
        await running;
        await pumpEventQueue();
        final rows =
            jsonDecode(
                  (await c
                      .read(settingsRepoProvider)
                      .getString('scribe.history'))!,
                )
                as List;
        entry = ScribeEntry.fromJson(rows.single as Map<String, dynamic>);
        expect(entry.phase, ScribePhase.stopped);
        expect(entry.output, isEmpty);
        expect(entry.summary?.tldr, hasPrevious ? 'Good old summary' : null);
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        expect(entry.renderedOutput(l10n), isNot(contains('{"')));
      },
    );
  }

  testWidgets('an already saved word can still be unstarred during a stream', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(savedWordsRepoProvider).add('rareword', 'en2zh');
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const Scaffold(
          body: SaveWordStar(
            word: 'rareword',
            direction: 'en2zh',
            markdown: 'partial',
            canSave: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    expect(
      await c.read(savedWordsRepoProvider).all(),
      hasLength(1),
      reason: 'the saved word remains durable during Undo',
    );
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed,
      isNull,
    );
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed,
      isNotNull,
    );
    await tester.tap(find.byType(IconButton).first);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(await c.read(savedWordsRepoProvider).all(), isEmpty);
  });

  testWidgets('AI fallback cannot be starred before its final definition', (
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
    late Future<void> running;
    await tester.runAsync(() async {
      running = c
          .read(dictionaryControllerProvider.notifier)
          .lookup('zyzzogeton');
      await pumpEventQueue();
      llm.streams.single.add(const TextDelta('Meaning: a lea'));
      await pumpEventQueue();
    });
    await tester.pump();
    final star = find.descendant(
      of: find.byType(SaveWordStar),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(star).onPressed, isNull);
    expect(
      await tester.runAsync(() => c.read(savedWordsRepoProvider).all()),
      isEmpty,
    );
    await tester.runAsync(() async {
      llm.streams.single.add(const TextDelta('fhopper bug of South America.'));
      await llm.streams.single.close();
      await running;
    });
    await tester.pumpAndSettle();
    expect(find.byType(SaveWordStar), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(SaveWordStar),
        matching: find.byType(IconButton),
      ),
    );
    await tester.pumpAndSettle();
    final saved = (await tester.runAsync(
      () => c.read(savedWordsRepoProvider).all(),
    ))!;
    final markdown =
        (jsonDecode(saved.single.enrichment!) as Map)['aiMarkdown'];
    expect(markdown, c.read(dictionaryControllerProvider).markdown);
    expect(markdown, contains('leafhopper bug of South America.'));
  });

  test(
    'summary persists structured data instead of rendered headings',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _StreamLlm();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final ctl = c.read(scribeControllerProvider.notifier);
      await pumpEventQueue();
      final id = c.read(scribeControllerProvider).entries.single.id;
      ctl.setInput(id, 'source content');
      await c.read(scribeModelProvider.notifier).set('p/m');
      final running = ctl.run(id);
      await pumpEventQueue();
      llm.streams.single.add(
        const TextDelta(
          '{"tldr":"brief","key_points":["point"],"action_items":["act"]}',
        ),
      );
      await llm.streams.single.close();
      await running;
      await pumpEventQueue();
      final rows =
          jsonDecode(
                (await c
                    .read(settingsRepoProvider)
                    .getString('scribe.history'))!,
              )
              as List;
      expect(rows.single['summary'], {
        'tldr': 'brief',
        'key_points': ['point'],
        'action_items': ['act'],
        'sources': <Object>[],
      });
      expect(rows.single['output'], '');
      if (llm.streams.length > 1) await llm.streams.last.close();
    },
  );

  test('a typed Scribe title outlives the generated one', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _StreamLlm();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final ctl = c.read(scribeControllerProvider.notifier);
    await pumpEventQueue();
    final id = c.read(scribeControllerProvider).entries.single.id;
    ctl
      ..setMode(id, ScribeMode.format)
      ..setInput(id, 'source content');
    await c.read(scribeModelProvider.notifier).set('p/m');
    final running = ctl.run(id);
    await pumpEventQueue();
    llm.streams.single.add(const TextDelta('formatted'));
    await llm.streams.single.close();
    await running;
    await pumpEventQueue();
    // The title request is out; the user names the card meanwhile.
    expect(llm.streams, hasLength(2));
    ctl.rename(id, '  My notes  ');
    llm.streams.last.add(const TextDelta('Generated Title'));
    await llm.streams.last.close();
    await pumpEventQueue();
    expect(c.read(scribeControllerProvider).entries.single.title, 'My notes');

    // A later run asks for no title at all.
    final again = ctl.run(id);
    await pumpEventQueue();
    llm.streams.last.add(const TextDelta('formatted again'));
    await llm.streams.last.close();
    await again;
    await pumpEventQueue();
    expect(llm.streams, hasLength(3));
    final rows =
        jsonDecode(
              (await c.read(settingsRepoProvider).getString('scribe.history'))!,
            )
            as List;
    expect(rows.single['title'], 'My notes');
    expect(rows.single['titleEdited'], isTrue);
  });

  test('failed FX refresh retains persisted rate and date', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxClientProvider.overrideWithValue(FxClient(_dio(null))),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c
        .read(settingsRepoProvider)
        .setString(
          'convert.fxCache',
          jsonEncode({
            'hour': '2000-01-01T00',
            'rates': {
              'USD_EUR': {'rate': 0.9, 'asOf': '2000-01-01'},
            },
          }),
        );
    final ctl = c.read(currencyControllerProvider.notifier);
    await pumpEventQueue();
    await ctl.convert(amount: 2, from: 'USD', to: 'EUR', force: true);
    final result = c.read(currencyControllerProvider).result;
    expect(result?.converted, 1.8);
    expect(result?.asOf, '2000-01-01');
    final stored =
        jsonDecode(
              (await c
                  .read(settingsRepoProvider)
                  .getString('convert.fxCache'))!,
            )
            as Map;
    expect(stored['rates']['USD_EUR']['rate'], 0.9);
  });

  testWidgets('currency accepts the device region decimal comma', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('de', 'DE');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxClientProvider.overrideWithValue(FxClient(_dio(null))),
        fxHistoryClientProvider.overrideWithValue(FxClient(_dio(null))),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.runAsync(
      () => c
          .read(convertPrefsProvider.notifier)
          .update((p) => p.copyWith(curTo: 'USD')),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(const ConvertScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '1,5');
    await tester.pumpAndSettle();
    expect(c.read(currencyControllerProvider).result?.amount, 1.5);
  });

  for (final query in ['China', '中国']) {
    testWidgets(
      'searching "$query" lists onshore/offshore yuan, HKD, MOP and TWD',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            fxClientProvider.overrideWithValue(
              FxClient(_dio('{"rate":0.9,"date":"2026-10-30"}')),
            ),
            fxHistoryClientProvider.overrideWithValue(FxClient(_dio('[]'))),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nHost(const ConvertScreen()),
          ),
        );
        await tester.pumpAndSettle();
        // Open the "from" currency picker and search it.
        await tester.tap(find.byIcon(Icons.arrow_drop_down).first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, query);
        await tester.pumpAndSettle();
        // Both names and regions are now stacked metadata. Search must still
        // discover the full China currency set without adding unrelated USD.
        for (final code in ['CNH', 'CNY', 'HKD', 'MOP', 'TWD']) {
          expect(
            find.byKey(ValueKey('currency-row-$code')),
            findsOneWidget,
            reason: code,
          );
        }
        expect(find.byKey(const ValueKey('currency-row-USD')), findsNothing);
      },
    );
  }

  test('small conversion preserves significant digits', () {
    final value = UnitConverter.convert(
      1.4,
      UnitCategory.length,
      UnitConverter.unitById(UnitCategory.length, 'mm')!,
      UnitConverter.unitById(UnitCategory.length, 'km')!,
    );
    final displayed = double.parse(UnitConverter.format(value));
    expect(displayed, closeTo(0.0000014, 1e-12));
  });

  for (final service in ['dictionary', 'photon', 'openMeteo']) {
    test(
      '$service distinguishes unavailable service from empty result',
      () async {
        final dio = _dio(null);
        final Future<Object?> result = switch (service) {
          'dictionary' => YoudaoDictionaryService(dio).lookup('apple'),
          'photon' => PhotonGeocoder(dio).searchCities('London'),
          _ => OpenMeteoClient(dio).searchCities('London'),
        };
        await expectLater(result, throwsA(isA<ToolServiceFailure>()));
      },
    );
  }

  test('WAQI distinguishes token rejection from missing station', () async {
    final client = WaqiClient(
      _dio('{"status":"error","data":"Invalid key"}'),
      'bad',
    );
    await expectLater(client.fetch(1, 2), throwsA(isA<WaqiTokenRejected>()));
  });

  test(
    'dictionary initialization prunes only expired unstarred rows',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final settings = c.read(settingsRepoProvider);
      for (final word in ['old', 'starred', 'fresh']) {
        await settings.setString(
          'dict.cache.v1.en2zh:$word',
          jsonEncode({
            '_at': DateTime.now()
                .subtract(Duration(days: word == 'fresh' ? 1 : 31))
                .millisecondsSinceEpoch,
            'entry': YoudaoEntry(
              word: word,
              direction: DictDirection.en2zh,
              definitions: const ['meaning'],
            ).toJson(),
          }),
        );
      }
      await c.read(savedWordsRepoProvider).add('starred', 'en2zh');
      c.read(dictionaryCacheProvider);
      await pumpEventQueue();
      final rows = await settings.entriesWithPrefix('dict.cache.v1.');
      expect(
        rows.keys,
        unorderedEquals([
          'dict.cache.v1.en2zh:starred',
          'dict.cache.v1.en2zh:fresh',
        ]),
      );
    },
  );

  test(
    'failed Scribe stream preserves prior output through persistence',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _StreamLlm();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await c
          .read(settingsRepoProvider)
          .setString(
            'scribe.history',
            jsonEncode([
              const ScribeEntry(
                id: 'one',
                input: 'input',
                mode: ScribeMode.format,
                output: 'previous',
              ).toJson(),
            ]),
          );
      final ctl = c.read(scribeControllerProvider.notifier);
      await pumpEventQueue();
      await c.read(scribeModelProvider.notifier).set('p/m');
      final running = ctl.run('one');
      await pumpEventQueue();
      expect(
        c.read(scribeControllerProvider).entries.single.output,
        'previous',
      );
      llm.streams.single.add(const TextDelta('partial'));
      await pumpEventQueue();
      ctl.toggleExpand('one');
      await pumpEventQueue();
      final during =
          jsonDecode(
                (await c
                    .read(settingsRepoProvider)
                    .getString('scribe.history'))!,
              )
              as List;
      expect(during.single['output'], 'previous');
      llm.streams.single.add(
        const StreamError(LlmError(LlmErrorKind.network, 'offline')),
      );
      await llm.streams.single.close();
      await running;
      expect(
        c.read(scribeControllerProvider).entries.single.output,
        'previous',
      );
    },
  );
}
