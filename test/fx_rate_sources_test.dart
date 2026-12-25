import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Fixture responses for the v2 primary and open ExchangeRate-API fallback.
class _Rates implements HttpClientAdapter {
  _Rates({
    this.frankfurter = const {},
    this.erApi = const {},
    this.frankfurterDown = false,
  });
  final Map<String, double> frankfurter;
  final Map<String, double> erApi;
  final bool frankfurterDown;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final url = options.uri.toString();
    requested.add(url);
    if (options.uri.path.startsWith('/v2/rate/')) {
      final parts = options.uri.pathSegments;
      final from = parts[2];
      final to = parts[3];
      final rate = frankfurter['$from/$to'];
      if (frankfurterDown || rate == null) {
        return ResponseBody.fromString(
          jsonEncode({'status': 404, 'message': 'not found'}),
          frankfurterDown ? 503 : 404,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      return _json({
        'date': '2026-10-29',
        'base': from,
        'quote': to,
        'rate': rate,
      });
    }
    if (url.contains('open.er-api.com/v6/latest/USD')) {
      return _json({
        'result': 'success',
        'time_last_update_utc': 'Thu, 29 Oct 2026 00:02:31 +0000',
        'rates': erApi,
      });
    }
    return ResponseBody.fromString('', 404);
  }

  ResponseBody _json(Object body) => ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

FxClient _client(_Rates rates) => FxClient(Dio()..httpClientAdapter = rates);

/// The rate chart asks for a year of history; this test is about the
/// current rate, so history is simply unavailable instead of a network call.
class _NoHistory extends FxClient {
  @override
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async => null;
}

/// No source quotes the pair.
class _NoRateFx extends _NoHistory {
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async => null;
}

class _StaleHistoryFx extends _NoRateFx {
  _StaleHistoryFx([this.lagDays = 4]);
  final int lagDays;
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async => (rate: 1.0, asOf: null, source: FxSource.frankfurterV2);
  @override
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async => [
    (date: start, rate: 1),
    (date: DateTime.now().subtract(Duration(days: lagDays)), rate: 2),
  ];
}

void main() {
  testWidgets('REG-121.9 absent direct pair shows source coverage advice', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final fx = _NoRateFx();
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
    await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Currency'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => c
          .read(currencyControllerProvider.notifier)
          .convert(from: 'BTC', to: 'FOK', amount: 1),
    );
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l10n.toolsConvertRateUnavailable), findsWidgets);
    expect(l10n.toolsConvertRateUnavailable, isNot(contains('connection')));
  });

  test('REG-121.11 long feed lag uses nonempty as-of windows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxHistoryClientProvider.overrideWithValue(_StaleHistoryFx(40)),
      ],
    );
    try {
      await c
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'EUR', FxRange.week);
      final state = c.read(fxHistoryControllerProvider);
      expect(state.phase, FxHistoryPhase.done);
      expect(state.points, isNotEmpty);
      expect(
        state.points.last.date.isBefore(
          DateTime.now().subtract(const Duration(days: 39)),
        ),
        isTrue,
      );
    } finally {
      c.dispose();
      await db.close();
    }
  });

  testWidgets('REG-121.11 stale history displays its actual as-of date', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final fx = _StaleHistoryFx();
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
    await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Currency'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rate history'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => c
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'EUR', FxRange.month),
    );
    await tester.pumpAndSettle();
    expect(c.read(fxHistoryControllerProvider).phase, FxHistoryPhase.done);
    final asOf = DateTime.now()
        .subtract(const Duration(days: 4))
        .toIso8601String()
        .split('T')
        .first;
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
    expect(history.endDate, asOf);
    expect(find.textContaining(asOf), findsWidgets);
    expect(
      find.text("Rate history isn't available for this pair."),
      findsNothing,
    );
  });

  test(
    'REG-121.9 unsupported direct pair and history are not network errors',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              final status = o.uri.path.startsWith('/v2/') ? 422 : 404;
              h.reject(
                DioException(
                  requestOptions: o,
                  type: DioExceptionType.badResponse,
                  response: Response(
                    requestOptions: o,
                    statusCode: status,
                    data: {'message': 'invalid currency'},
                  ),
                ),
              );
            },
          ),
        );
      final client = FxClient(dio);
      expect(await client.rate('BTC', 'FOK'), isNull);
      expect(await client.history('USD', 'FOK', DateTime(2026)), isNull);
      dio.interceptors.clear();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            h.reject(
              DioException(
                requestOptions: o,
                type: DioExceptionType.connectionError,
              ),
            );
          },
        ),
      );
      await expectLater(
        client.rate('BTC', 'FOK'),
        throwsA(isA<ToolServiceFailure>()),
      );
    },
  );

  test('REG-119 Frankfurter v2 is asked first and supplies the rate', () async {
    final rates = _Rates(frankfurter: {'USD/EUR': 0.9}, erApi: {'EUR': 0.89});
    final r = await _client(rates).rate('USD', 'EUR');
    expect(r?.rate, 0.9);
    expect(r?.asOf, '2026-10-29');
    expect(r?.source, FxSource.frankfurterV2);
    expect(
      rates.requested.single,
      contains('api.frankfurter.dev/v2/rate/USD/EUR'),
    );
  });

  test('a currency Frankfurter lacks falls back to ExchangeRate-API', () async {
    final rates = _Rates(erApi: {'FOK': 6.8});
    final r = await _client(rates).rate('USD', 'FOK');
    expect(r?.rate, 6.8);
    expect(r?.source, FxSource.exchangeRateApi);
    expect(rates.requested, hasLength(2));
    expect(rates.requested.first, contains('/v2/rate/USD/FOK'));
    expect(rates.requested.last, contains('open.er-api.com'));
  });

  test('Frankfurter being down falls back to ExchangeRate-API', () async {
    final rates = _Rates(
      frankfurter: {'USD/EUR': 0.9},
      erApi: {'EUR': 0.897},
      frankfurterDown: true,
    );
    final r = await _client(rates).rate('USD', 'EUR');
    expect(r?.rate, 0.897);
    expect(r?.source, FxSource.exchangeRateApi);
  });

  test('neither source having the pair gives no rate', () async {
    final rates = _Rates();
    expect(await _client(rates).rate('USD', 'EUR'), isNull);
    expect(rates.requested, hasLength(2));
    expect(rates.requested.any((url) => url.contains('/v1/')), isFalse);
  });

  for (final viaFallback in [false, true]) {
    testWidgets(
      viaFallback
          ? 'a rate from ExchangeRate-API shows its required credit'
          : 'a rate from Frankfurter shows no third-party credit',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final rates = viaFallback
            ? _Rates(erApi: {'EUR': 0.897})
            : _Rates(frankfurter: {'USD/EUR': 0.8965});
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            fxClientProvider.overrideWithValue(_client(rates)),
            fxHistoryClientProvider.overrideWithValue(_NoHistory()),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.runAsync(
          () => c
              .read(convertPrefsProvider.notifier)
              .update((p) => p.copyWith(curFrom: 'USD', curTo: 'EUR')),
        );
        await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
        await tester.runAsync(
          () => c
              .read(currencyControllerProvider.notifier)
              .convert(amount: 10, from: 'USD', to: 'EUR', force: true),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        expect(
          find.textContaining(l10n.convertRatesByExchangeRateApi),
          viaFallback ? findsOneWidget : findsNothing,
        );
        expect(
          c.read(currencyControllerProvider).result?.source,
          viaFallback ? FxSource.exchangeRateApi : FxSource.frankfurterV2,
        );
        await tester.scrollUntilVisible(
          find.byType(SourcesSection),
          250,
          scrollable: find
              .descendant(
                of: find.byType(ConvertScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        final spot = tester
            .widget<SourcesSection>(find.byType(SourcesSection))
            .sources
            .singleWhere((s) => s.contribution == SourceContribution.spotRate);
        expect(spot.dataset, viaFallback ? isNull : 'v2');
        expect(spot.date, '2026-10-29');
        expect(
          spot.url,
          viaFallback
              ? 'https://www.exchangerate-api.com'
              : 'https://frankfurter.dev',
        );
      },
    );
  }
}
