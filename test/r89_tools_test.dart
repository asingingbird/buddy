import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/tooltip_finder.dart';

/// The twentieth review's tool lines (TOOLS-47): what each shows after the
/// state around it changes.

// ---- Convert harness (as r87_tools_test.dart) ------------------------------

class _Settings extends SettingsRepo {
  _Settings(super.db);
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  Future<bool?> getBool(String key) async =>
      values[key] == null ? null : values[key] == 'true';
  @override
  Future<void> setBool(String key, bool value) async => values[key] = '$value';
  @override
  Future<void> remove(String key) async => values.remove(key);
}

/// Converts at once; with [refreshFails], a Refresh keeps the last rate and
/// shows an error over it (offline), as the real controller does.
class _Currency extends MockCurrencyController {
  _Currency({this.refreshFails = false});
  final bool refreshFails;
  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {
    if (force && refreshFails) {
      state = FxState(
        phase: FxPhase.error,
        error: 'Offline',
        result: state.result,
      );
      return;
    }
    state = FxState(
      phase: FxPhase.done,
      result: FxResult(
        from: from,
        to: to,
        amount: amount,
        converted: amount * 0.9,
        rate: 0.9,
        asOf: '2026-11-19',
      ),
    );
  }

  /// An error with no rate to keep, as a pair never fetched gives offline:
  /// the history card leaves with the rate.
  void failWithoutRate() =>
      state = const FxState(phase: FxPhase.error, error: 'Offline');
}

class _Prefs extends ConvertPrefsNotifier {
  @override
  ConvertPrefs build() =>
      const ConvertPrefs(loaded: true, curFrom: 'USD', curTo: 'EUR');
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['EUR', 'GBP', 'USD'];
}

class _History extends FxClient {
  final requests = <String>[];
  @override
  Future<List<FxPoint>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async {
    requests.add('$from/$to');
    final today = DateTime.now();
    var i = 0;
    return [
      for (
        var day = start;
        !day.isAfter(today);
        day = day.add(const Duration(days: 1))
      )
        (date: day, rate: 0.9 + (i++ % 7) / 1000),
    ];
  }
}

Future<ProviderContainer> _convert(WidgetTester tester, _History fx) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsRepoProvider.overrideWithValue(_Settings(db)),
      currencyControllerProvider.overrideWith(
        () => _Currency(refreshFails: true),
      ),
      convertPrefsProvider.overrideWith(_Prefs.new),
      currencyCatalogProvider.overrideWith(_Catalog.new),
      fxHistoryClientProvider.overrideWithValue(fx),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await db.close();
    ActivityRegistry.instance.reset();
  });
  await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
  await tester.pumpAndSettle();
  return c;
}

/// Knows every word; "take" has the phrase "take off".
class _Youdao extends YoudaoDictionaryService {
  _Youdao() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      YoudaoEntry(
        word: word,
        direction: DictDirection.en2zh,
        isPhrase: word.contains(' '),
        definitions: ['n. $word'],
        phrases: word == 'take'
            ? const [PhraseRef(head: 'take off', gloss: '起飞')]
            : const [],
      );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('TOOLS-47 line 1: Rate history keeps the range on screen when the '
      'card is made again', () {
    Future<(ProviderContainer, _History)> weekThenError(
      WidgetTester tester,
    ) async {
      final fx = _History();
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Last week'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.week);
      // Refresh offline: the error comes above the kept rate, and the
      // Currency tab's rows move, so the history card is made again.
      await tester.tap(findTooltip('Refresh exchange rate'));
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsOneWidget);
      expect(c.read(fxHistoryControllerProvider).range, FxRange.week);
      return (c, fx);
    }

    testWidgets('Last month after the error shows the month', (tester) async {
      final (c, _) = await weekThenError(tester);
      await tester.tap(find.text('Last month'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.month);
    });

    testWidgets('a tap acts unless the chart already shows that range, '
        'whatever the card last asked for', (tester) async {
      final fx = _History();
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.month);
      // The history moves to the week without the card asking.
      await c
          .read(fxHistoryControllerProvider.notifier)
          .load('USD', 'EUR', FxRange.week);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Last month'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.month);
    });

    testWidgets('Swap after the error reloads the week shown', (tester) async {
      final (c, _) = await weekThenError(tester);
      await tester.tap(findTooltip('Swap'));
      await tester.pumpAndSettle();
      final history = c.read(fxHistoryControllerProvider);
      expect((history.from, history.to), ('EUR', 'USD'));
      expect(history.range, FxRange.week);
    });
  });

  group('TOOLS-48 line 7: a folded Rate history card made again keeps the '
      'range chosen', () {
    Future<ProviderContainer> weekThenFold(WidgetTester tester) async {
      final c = await _convert(tester, _History());
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Last week'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('an error over the rate while folded', (tester) async {
      final c = await weekThenFold(tester);
      await tester.tap(findTooltip('Refresh exchange rate'));
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsOneWidget);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.week);
    });

    testWidgets('the card gone with the rate while folded, and back', (
      tester,
    ) async {
      final c = await weekThenFold(tester);
      final currency = c.read(currencyControllerProvider.notifier) as _Currency;
      currency.failWithoutRate();
      await tester.pumpAndSettle();
      expect(find.text('Rate history'), findsNothing);
      await currency.convert(amount: 1, from: 'USD', to: 'EUR');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).range, FxRange.week);
    });
  });

  testWidgets("TOOLS-48 line 3: Last year's first date carries its year", (
    tester,
  ) async {
    final c = await _convert(tester, _History());
    await tester.tap(find.text('Rate history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Last year'));
    await tester.pumpAndSettle();
    final points = c.read(fxHistoryControllerProvider).points;
    final first = points.first.date;
    final last = points.last.date;
    expect(first.year, isNot(last.year));
    final yy = (first.year % 100).toString().padLeft(2, '0');
    expect(find.text('${first.month}/${first.day}/$yy'), findsOneWidget);
    expect(find.text('${last.month}/${last.day}'), findsOneWidget);
    // Last month keeps month/day at both ends.
    await tester.tap(find.text('Last month'));
    await tester.pumpAndSettle();
    final month = c.read(fxHistoryControllerProvider).points.first.date;
    expect(find.text('${month.month}/${month.day}'), findsOneWidget);
  });

  group("TOOLS-47 line 2: a report reused across the place's midnight", () {
    SunTimes sunOf(int day) => SunTimes(
      sunrise: '6:${day + 1} AM',
      sunset: '4:${day + 10} PM',
      sunriseAt: DateTime(2026, 11, day, 6, day + 1),
      sunsetAt: DateTime(2026, 11, day, 16, day + 10),
    );

    WeatherReport reportAt2355({bool perDay = true}) => WeatherReport(
      city: 'Tokyo',
      localTimeAt: DateTime.utc(2026, 11, 17, 23, 55),
      current: const CurrentWeather(
        uvIndex: 0,
        maxUvToday: 6.4, // 17 Nov's
        windSpeed: 12,
        maxGustToday: 48, // 17 Nov's
      ),
      sun: sunOf(17),
      daily: [
        for (var d = 17; d < 24; d++)
          DailyEntry(
            date: '$d',
            at: DateTime(2026, 11, d),
            maxUv: perDay ? 6.4 - (d - 17) : null,
            maxGust: perDay ? 48.0 + (d - 17) : null,
            sun: perDay ? sunOf(d) : null,
          ),
      ],
    );

    WeatherReport hitAfter(Duration wait, WeatherReport report) {
      var now = DateTime.utc(2026, 11, 17, 23, 55);
      final cache = WeatherReportCache(() => now);
      cache.put('k', WeatherReports(metric: report));
      now = now.add(wait);
      return cache.get('k')!.metric!;
    }

    test("today's maxima and sun times are the new day's", () {
      final hit = hitAfter(const Duration(minutes: 14), reportAt2355());
      expect(hit.daily.first.at, DateTime(2026, 11, 18));
      expect(hit.current!.maxUvToday, 5.4);
      expect(hit.current!.maxGustToday, 49.0);
      expect(hit.current!.uvIndex, 0);
      expect(hit.sun!.sunriseAt, DateTime(2026, 11, 18, 6, 19));
      expect(hit.sun!.sunset, '4:28 PM');
    });

    test("with no values for the new day, none of yesterday's", () {
      final hit = hitAfter(
        const Duration(minutes: 14),
        reportAt2355(perDay: false),
      );
      expect(hit.current!.maxUvToday, isNull);
      expect(hit.current!.maxGustToday, isNull);
      expect(hit.sun, isNull);
    });

    test('before midnight the report keeps its own', () {
      final hit = hitAfter(const Duration(minutes: 4), reportAt2355());
      expect(hit.current!.maxUvToday, 6.4);
      expect(hit.current!.maxGustToday, 48);
      expect(hit.sun!.sunriseAt, DateTime(2026, 11, 17, 6, 18));
    });

    test('both units of a cached pair read the new day\'s', () {
      // Each unit is its own answer (owner, 2026-11-26, Weather °F B): the
      // °F report's gusts in mph, not converted.
      WeatherReport inMph() {
        final km = reportAt2355();
        return WeatherReport(
          city: km.city,
          localTimeAt: km.localTimeAt,
          unit: WeatherUnit.imperial,
          current: const CurrentWeather(windSpeed: 7.5, maxGustToday: 29.8),
          sun: km.sun,
          daily: [
            for (final d in km.daily)
              DailyEntry(
                date: d.date,
                at: d.at,
                maxUv: d.maxUv,
                maxGust: d.maxGust! * 0.62,
                sun: d.sun,
              ),
          ],
        );
      }

      var now = DateTime.utc(2026, 11, 17, 23, 55);
      final cache = WeatherReportCache(() => now);
      cache.put('k', WeatherReports(metric: reportAt2355(), imperial: inMph()));
      now = now.add(const Duration(minutes: 14));
      final hit = cache.get('k')!;
      expect(hit.metric!.current!.maxGustToday, 49);
      expect(hit.imperial!.current!.maxGustToday, closeTo(49 * 0.62, 1e-9));
      for (final unit in WeatherUnit.values) {
        expect(hit[unit]!.current!.maxUvToday, 5.4);
        expect(hit[unit]!.sun!.sunriseAt, DateTime(2026, 11, 18, 6, 19));
        expect(hit[unit]!.unit, unit);
      }
    });
  });

  group(
    'TOOLS-47 line 3: a word typed into Lookup starts a new back-stack',
    () {
      testWidgets('take, its phrase, then "apple" typed over it: no Back', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            youdaoDictionaryServiceProvider.overrideWithValue(_Youdao()),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          c.dispose();
          await db.close();
          ActivityRegistry.instance.reset();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nHost(const DictionaryScreen(), scaffold: false),
          ),
        );
        await tester.pumpAndSettle();
        final field = tester.widget<TextField>(find.byType(TextField));
        field.controller!.text = 'take';
        await tester.pump();
        await tester.tap(findTooltip('Look up'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('take off'));
        await tester.pumpAndSettle();
        // The phrase drill-down has its Back.
        expect(findTooltip('Back'), findsOneWidget);
        // Select all and type: one edit, the field never empty; then Enter.
        await tester.enterText(find.byType(TextField), 'apple');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(c.read(dictionaryControllerProvider).word, 'apple');
        expect(findTooltip('Back'), findsNothing);
        // A phrase of the new word drills down from it again.
        expect(c.read(dictionaryControllerProvider).canGoBack, isFalse);
      });

      test('Retry and a phrase keep the stack', () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            youdaoDictionaryServiceProvider.overrideWithValue(_Youdao()),
          ],
        );
        addTearDown(c.dispose);
        final dict = c.read(dictionaryControllerProvider.notifier);
        await dict.lookup('take');
        await dict.lookup('take off', pushHistory: true);
        // Retry looks the shown word up again, on the same stack.
        await dict.lookup('take off');
        expect(c.read(dictionaryControllerProvider).canGoBack, isTrue);
        dict.back();
        expect(c.read(dictionaryControllerProvider).word, 'take');
        // Recent's saves land before the database closes.
        await pumpEventQueue(times: 50);
      });
    },
  );
}
