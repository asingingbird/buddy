import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Fixtures implements HttpClientAdapter {
  bool offline = false;
  int historyStartDelay = 0;
  Completer<void>? spotGate;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (offline) return ResponseBody.fromString('{}', 503);
    Object? body;
    switch (options.uri.path) {
      case '/v2/rate/USD/EUR':
        await spotGate?.future;
        body = {'date': '2026-10-30', 'rate': 0.9};
      case '/v2/rate/USD/DOP':
      case '/v2/rate/USD/FOK':
        break;
      case '/v2/rate/BTC/LTC':
      case '/v2/rate/BTC/BCH':
      case '/v2/rate/XOF/XCG':
        await spotGate?.future;
        break;
      case '/v6/latest/USD':
        body = {
          'result': 'success',
          'time_last_update_utc': 'Fri, 30 Oct 2026 00:00:00 +0000',
          'rates': {'USD': 1, 'EUR': 0.91, 'DOP': 61.5, 'FOK': 6.8},
        };
      case '/v2/rate/USD/CNH':
        body = {'date': '2026-10-30', 'rate': 7.1};
      case '/v2/rates':
        final today = DateTime.now();
        final start = FxRange.month
            .startFrom(today)
            .add(Duration(days: historyStartDelay));
        body = options.queryParameters['quotes'] == 'FOK'
            ? []
            : [
                for (
                  var day = start;
                  !day.isAfter(today);
                  day = day.add(const Duration(days: 1))
                )
                  {
                    'date': day.toIso8601String().split('T').first,
                    'base': 'USD',
                    'quote': 'DOP',
                    'rate': 61.5,
                  },
              ];
      default:
        throw TestFailure('Unexpected request: ${options.uri}');
    }
    return ResponseBody.fromString(
      jsonEncode(body ?? {}),
      body == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Rig {
  _Rig() {
    dio = Dio()..httpClientAdapter = wire;
    client = FxClient(dio);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxClientProvider.overrideWithValue(client),
        fxHistoryClientProvider.overrideWithValue(client),
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final wire = _Fixtures();
  late final Dio dio;
  late final FxClient client;
  late ProviderContainer container;

  Future<void> close() async {
    container.dispose();
    dio.close();
    await db.close();
  }
}

void main() {
  // BTC beside LTC, and beside BCH, which shares its B on another disc, and
  // two regional marks: each keeps its own mark in the triggers and the
  // marquee.
  for (final (from, to) in const [
    ('BTC', 'LTC'),
    ('BTC', 'BCH'),
    ('XOF', 'XCG'),
  ]) {
    testWidgets('$from and $to triggers and marquee keep both identities', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final rig = _Rig();
      addTearDown(rig.close);
      await tester.runAsync(() async {
        rig.container.read(convertPrefsProvider);
        await pumpEventQueue();
        await rig.container
            .read(convertPrefsProvider.notifier)
            .update(
              (p) => p.copyWith(curFrom: from, curTo: to, curAmount: '1'),
            );
      });
      rig.wire.spotGate = Completer<void>();
      await tester.pumpWidget(
        l10nProviderHost(rig.container, const ConvertScreen()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        rig.container.read(currencyControllerProvider).phase,
        FxPhase.working,
      );
      // One in each trigger and one in the shared marquee: assets must not be
      // dropped as empty flags or merged into the old Unknown Region glyph.
      for (final code in [from, to]) {
        expect(
          find.byWidgetPredicate(
            (w) => w is CurrencyIdentity && w.code == code,
          ),
          findsNWidgets(2),
        );
      }
      await tester.pumpWidget(const SizedBox());
      // The rate fetch belongs to its controller and finishes after the screen
      // is gone; let it settle so no timer outlives the test.
      rig.wire.spotGate!.complete();
      await tester.pumpAndSettle();
      expect(
        rig.container.read(currencyControllerProvider).phase,
        isNot(FxPhase.working),
      );
    });
  }

  test(
    'fallback-only spot currency keeps date/source in reciprocal offline cache',
    () async {
      final rig = _Rig();
      addTearDown(rig.close);
      final controller = rig.container.read(
        currencyControllerProvider.notifier,
      );
      await controller.convert(amount: 2, from: 'USD', to: 'DOP');
      final result = rig.container.read(currencyControllerProvider).result!;
      expect(result.converted, 123);
      expect(result.asOf, '2026-10-30');
      expect(result.source, FxSource.exchangeRateApi);
      expect(rig.wire.requests.map((r) => r.uri.path), [
        '/v2/rate/USD/DOP',
        '/v6/latest/USD',
      ]);
      rig.wire.offline = true;
      await controller.convert(amount: 61.5, from: 'DOP', to: 'USD');
      final reciprocal = rig.container.read(currencyControllerProvider).result!;
      expect(reciprocal.converted, closeTo(1, 0.000001));
      expect(reciprocal.source, FxSource.exchangeRateApi);
      expect(reciprocal.asOf, '2026-10-30');
      expect(rig.wire.requests.length, 2);
    },
  );

  test('legacy Frankfurter cache keeps its v2 provenance offline', () async {
    final rig = _Rig();
    addTearDown(rig.close);
    rig.wire.offline = true;
    await rig.container
        .read(settingsRepoProvider)
        .setString(
          'convert.fxCache',
          jsonEncode({
            'hour': '2000-01-01T00',
            'rates': {
              'USD_EUR': {
                'rate': 0.9,
                'asOf': '2026-10-29',
                'source': 'frankfurter',
              },
            },
          }),
        );
    await rig.container
        .read(currencyControllerProvider.notifier)
        .convert(amount: 10, from: 'USD', to: 'EUR');
    final result = rig.container.read(currencyControllerProvider).result!;
    expect(result.source, FxSource.frankfurterV2);
    expect(result.asOf, '2026-10-29');
    expect(result.converted, 9);
  });

  test('v2-only currency also has a dated spot quote', () async {
    final rig = _Rig();
    addTearDown(rig.close);
    final rate = await rig.client.rate('USD', 'CNH');
    expect(rate?.rate, 7.1);
    expect(rate?.source, FxSource.frankfurterV2);
    expect(rate?.asOf, '2026-10-30');
  });

  test(
    'history only offers covered ranges and switching/inverting uses cache',
    () async {
      final rig = _Rig();
      addTearDown(rig.close);
      final controller = rig.container.read(
        fxHistoryControllerProvider.notifier,
      );
      await controller.load('USD', 'DOP', FxRange.year);
      final state = rig.container.read(fxHistoryControllerProvider);
      expect(state.phase, FxHistoryPhase.done);
      expect(state.availableRanges, [FxRange.week, FxRange.month]);
      expect(state.range, FxRange.month);
      await controller.load('USD', 'DOP', FxRange.week);
      await controller.load('DOP', 'USD', FxRange.week);
      expect(rig.wire.requests.length, 1);
      expect(
        rig.container.read(fxHistoryControllerProvider).points.last.rate,
        closeTo(1 / 61.5, 0.000001),
      );
    },
  );

  test(
    'a source starting three days into a month does not offer that month',
    () async {
      final rig = _Rig();
      addTearDown(rig.close);
      rig.wire.historyStartDelay = 3;
      await rig.container
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'DOP', FxRange.month);
      final state = rig.container.read(fxHistoryControllerProvider);
      expect(state.availableRanges, [FxRange.week]);
      expect(state.range, FxRange.week);
    },
  );

  test(
    'currency absent from history feed has no fabricated chart or CDN fetch',
    () async {
      final rig = _Rig();
      addTearDown(rig.close);
      await rig.container
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'FOK', FxRange.year);
      final state = rig.container.read(fxHistoryControllerProvider);
      expect(state.phase, FxHistoryPhase.unsupported);
      expect(state.availableRanges, isEmpty);
      expect(rig.wire.requests.single.uri.path, '/v2/rates');
    },
  );

  testWidgets('chart disables uncovered year and shows source/reference date', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rig = _Rig();
    addTearDown(rig.close);
    await tester.runAsync(() async {
      await rig.container
          .read(convertPrefsProvider.notifier)
          .update(
            (p) => p.copyWith(curFrom: 'USD', curTo: 'DOP', curAmount: '1'),
          );
      await rig.container
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'DOP', FxRange.year);
      await rig.container
          .read(currencyControllerProvider.notifier)
          .convert(amount: 1, from: 'USD', to: 'DOP');
    });
    await tester.pumpWidget(
      l10nProviderHost(rig.container, const ConvertScreen()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Rate history'));
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    final control = tester.widget<SegmentedButton<FxRange>>(
      find.byWidgetPredicate((w) => w is SegmentedButton<FxRange>),
    );
    expect(
      control.segments.firstWhere((s) => s.value == FxRange.year).enabled,
      isFalse,
    );
    expect(
      control.segments.firstWhere((s) => s.value == FxRange.month).enabled,
      isTrue,
    );
    expect(control.selected, {FxRange.month});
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
    final sources = tester.widget<SourcesSection>(find.byType(SourcesSection));
    final history = sources.sources.singleWhere(
      (s) => s.contribution == SourceContribution.rateHistory,
    );
    expect(history.dataset, 'v2');
    expect(
      history.endDate,
      rig.container
          .read(fxHistoryControllerProvider)
          .points
          .last
          .date
          .toIso8601String()
          .split('T')
          .first,
    );
  });

  for (final (language, query, expected) in [
    ('en', 'peso', 'Dominican peso'),
    ('zh', '比索', '多米尼加比索'),
  ]) {
    testWidgets(
      'expanded picker finds $query and preserves code/country search',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = _Rig();
        addTearDown(rig.close);
        await tester.pumpWidget(
          l10nProviderHost(
            rig.container,
            const ConvertScreen(),
            locale: Locale(language),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.arrow_drop_down).first);
        await tester.pumpAndSettle();
        final search = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        );
        await tester.enterText(search, query);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining(expected),
          100,
          scrollable: find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(Scrollable),
              )
              .last,
        );
        expect(find.textContaining(expected), findsOneWidget);
        await tester.enterText(
          search,
          language == 'zh' ? '多米尼加' : 'Dominican Republic',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining(expected), findsOneWidget);
        await tester.enterText(search, 'dop');
        await tester.pumpAndSettle();
        expect(find.textContaining(expected), findsOneWidget);
        expect(currencyInfoOf('DOP').currencyNames, [
          'Dominican peso',
          '多米尼加比索',
        ]);
      },
    );
  }
}
