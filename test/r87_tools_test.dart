import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/rate_sparkline.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/tooltip_finder.dart';

/// Settings kept in memory, so no write waits on a database.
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

// ---- Convert ---------------------------------------------------------------

/// Converts whatever pair the screen asks for, at once; a [failing] pair
/// works for 300 ms, keeping the last result, then has no rate. With
/// [refreshFails], a refresh keeps the last rate and shows an error.
class _Currency extends MockCurrencyController {
  _Currency([this.failing = const {}, this.refreshFails = false]);
  final Set<String> failing;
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
    if (failing.contains('$from/$to')) {
      state = FxState(phase: FxPhase.working, result: state.result);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      state = const FxState(phase: FxPhase.error, error: 'No rate');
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

/// A year of daily rates per pair; each request waits for its gate when
/// [held], the first request of a [failOnce] pair throws, and a [none]
/// pair has no history.
class _History extends FxClient {
  _History({this.held = false, Set<String>? failOnce, this.none = const {}})
    : failOnce = failOnce ?? {};
  final bool held;
  final Set<String> failOnce;
  final Set<String> none;
  final requests = <String>[];
  final gates = <Completer<void>>[];

  static const rates = {
    'USD/EUR': 0.9,
    'EUR/USD': 1.1,
    'USD/GBP': 0.8,
    'GBP/USD': 1.25,
  };

  @override
  Future<List<FxPoint>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async {
    requests.add('$from/$to');
    if (held) {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    if (failOnce.remove('$from/$to')) throw StateError('offline');
    if (none.contains('$from/$to')) return null;
    final today = DateTime.now();
    return [
      for (
        var day = start;
        !day.isAfter(today);
        day = day.add(const Duration(days: 1))
      )
        (date: day, rate: rates['$from/$to']!),
    ];
  }
}

/// The real Convert page.
Future<ProviderContainer> _convert(
  WidgetTester tester,
  _History fx, {
  Set<String> failing = const {},
  bool refreshFails = false,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsRepoProvider.overrideWithValue(_Settings(db)),
      currencyControllerProvider.overrideWith(
        () => _Currency(failing, refreshFails),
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

/// The Convert page's Swap button.
final _swap = find.byIcon(Icons.swap_calls).hitTestable();

/// The Rate history card.
final _card = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_RateHistoryCard',
);

/// Rate history's loader: the rate lookup's flags marquee, in the card.
final _loader = find.descendant(
  of: _card,
  matching: find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_FlagsMarquee',
  ),
);

/// Picks [code] in the To field's list; returns once the card's header
/// names the new pair, at the first frame built with it.
Future<void> _pickTo(WidgetTester tester, String code, String pair) async {
  await tester.tap(
    find
        .descendant(
          of: find.widgetWithText(InputDecorator, 'To'),
          matching: find.byType(InkWell),
        )
        .first,
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find
        .descendant(
          of: find.byKey(ValueKey('currency-row-$code')),
          matching: find.byType(InkWell),
        )
        .first,
  );
  for (var i = 0; i < 60 && find.text(pair).evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(find.text(pair), findsOneWidget);
}

// ---- Lookup ----------------------------------------------------------------

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p/m';
}

String _day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  // Swapping From and To with Rate history open reloaded the history from
  // the card's didUpdateWidget, so during the frame's build: the load set
  // its loading state there, which Riverpod forbids, then its catch set the
  // error state there too, which went unhandled. The card showed "request
  // failed" for "Tried to modify a provider while the widget tree was
  // building." (owner, 2026-11-20). The reload now runs after that frame,
  // and the card shows the loader in it, as a release build did.
  group('Convert: Swap with Rate history open', () {
    testWidgets('shows the loader for that frame, then the swapped pair\'s '
        'history, from the pair it had', (tester) async {
      final fx = _History();
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pumpAndSettle();
      var history = c.read(fxHistoryControllerProvider);
      expect(history.phase, FxHistoryPhase.done);
      expect((history.from, history.to), ('USD', 'EUR'));

      await tester.tap(_swap);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('EUR→USD'), findsOneWidget);
      expect(_loader, findsOneWidget, reason: 'the frame of the swap');
      expect(find.byType(RateSparkline), findsNothing);

      // The next frame: the swapped year, the inverse of the one loaded.
      await tester.pump();
      expect(_loader, findsNothing);
      expect(
        tester
            .widget<RateSparkline>(find.byType(RateSparkline))
            .points
            .last
            .rate,
        closeTo(1 / 0.9, 1e-9),
      );

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      history = c.read(fxHistoryControllerProvider);
      expect(history.phase, FxHistoryPhase.done, reason: '${history.error}');
      expect((history.from, history.to), ('EUR', 'USD'));
      expect(history.points.last.rate, closeTo(1 / 0.9, 1e-9));
      // No second request.
      expect(fx.requests, ['USD/EUR']);
      expect(find.text('EUR→USD'), findsOneWidget);
      expect(find.byType(RateSparkline), findsOneWidget);
    });

    testWidgets('a load the swap replaced still drops its result, and each '
        'load holds Back up only while it runs', (tester) async {
      final fx = _History(held: true);
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pump();
      await tester.pump();
      expect(fx.requests, ['USD/EUR']);

      await tester.tap(_swap);
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(fx.requests, ['USD/EUR', 'EUR/USD']);
      var history = c.read(fxHistoryControllerProvider);
      expect(history.phase, FxHistoryPhase.loading, reason: '${history.error}');
      expect((history.from, history.to), ('EUR', 'USD'));
      expect(ActivityRegistry.instance.running, [Activity.currency]);

      // The USD→EUR year lands after the swap: it is not shown.
      fx.gates.first.complete();
      await tester.pump();
      history = c.read(fxHistoryControllerProvider);
      expect(history.phase, FxHistoryPhase.loading);
      expect((history.from, history.to), ('EUR', 'USD'));

      fx.gates.last.complete();
      await tester.pumpAndSettle();
      history = c.read(fxHistoryControllerProvider);
      expect(history.phase, FxHistoryPhase.done);
      expect((history.from, history.to), ('EUR', 'USD'));
      expect(history.points.last.rate, 1.1);
      expect(ActivityRegistry.instance.running, isEmpty);
    });

    testWidgets('picking another currency shows the loader from that frame '
        'until its year lands', (tester) async {
      final fx = _History(held: true);
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pump();
      fx.gates.single.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RateSparkline), findsOneWidget);

      await _pickTo(tester, 'GBP', 'USD→GBP');
      expect(tester.takeException(), isNull);
      expect(_loader, findsOneWidget, reason: 'the frame of the change');
      expect(find.byType(RateSparkline), findsNothing);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_loader, findsOneWidget);
      }
      expect(fx.requests, ['USD/EUR', 'USD/GBP']);

      fx.gates.last.complete();
      await tester.pumpAndSettle();
      final history = c.read(fxHistoryControllerProvider);
      expect(
        (history.phase, history.from, history.to),
        (FxHistoryPhase.done, 'USD', 'GBP'),
      );
      expect(
        tester
            .widget<RateSparkline>(find.byType(RateSparkline))
            .points
            .last
            .rate,
        0.8,
      );
    });

    testWidgets('a range or Retry still loads at once, as before', (
      tester,
    ) async {
      final fx = _History(held: true, failOnce: {'USD/EUR'});
      final c = await _convert(tester, fx);
      await tester.tap(find.text('Rate history'));
      await tester.pump();
      fx.gates.single.complete();
      await tester.pumpAndSettle();
      expect(c.read(fxHistoryControllerProvider).phase, FxHistoryPhase.error);

      // Retry: its load's loader in the very next frame, then the chart.
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(_loader, findsOneWidget);
      fx.gates.last.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RateSparkline), findsOneWidget);

      // A range comes from the year already loaded: the next frame shows it.
      await tester.tap(find.text('Last week'));
      await tester.pump();
      expect(_loader, findsNothing);
      expect(c.read(fxHistoryControllerProvider).range, FxRange.week);
      expect(find.byType(RateSparkline), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(fx.requests, ['USD/EUR', 'USD/EUR']);
    });
  });

  // The card is made again in other ways too: an error over the rate
  // moves the list's rows. For its own pair it keeps what it showed and
  // loads nothing, as before, whatever the history's state.
  testWidgets('Convert: a card made again for its own pair loads nothing', (
    tester,
  ) async {
    final fx = _History(none: {'USD/EUR'});
    await _convert(tester, fx, refreshFails: true);
    await tester.tap(find.text('Rate history'));
    await tester.pumpAndSettle();
    const unavailable = "Rate history isn't available for this pair.";
    expect(find.text(unavailable), findsOneWidget);
    final card = tester.state(_card);

    await tester.tap(findTooltip('Refresh exchange rate'));
    await tester.pump();
    expect(tester.state(_card), isNot(same(card)), reason: 'made again');
    expect(_loader, findsNothing);
    expect(find.text(unavailable), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(unavailable), findsOneWidget);
    expect(fx.requests, ['USD/EUR']);
  });

  // An older bug: the card leaves while the rate has an error and no
  // result, and comes back as a new card when a rate shows again. Picked
  // away and back while it was gone, the new card loaded nothing and showed
  // the other pair's year under this pair's header, in release builds too.
  // Now a card made again while open for another pair's history loads its
  // own pair after the frame, with the loader until then.
  testWidgets('Convert: back from a pair with no rate, the card shows its '
      'own pair', (tester) async {
    final fx = _History();
    final c = await _convert(tester, fx, failing: {'USD/GBP'});
    await tester.tap(find.text('Rate history'));
    await tester.pumpAndSettle();

    await _pickTo(tester, 'GBP', 'USD→GBP');
    await tester.pumpAndSettle();
    expect(find.text('Rate history'), findsNothing, reason: 'no rate');

    await _pickTo(tester, 'EUR', 'USD→EUR');
    // The frame it comes back in.
    final loaderShown = _loader.evaluate().length;
    final chartShown = find.byType(RateSparkline).evaluate().length;
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final history = c.read(fxHistoryControllerProvider);
    expect(
      (history.phase, history.from, history.to),
      (FxHistoryPhase.done, 'USD', 'EUR'),
    );
    expect((loaderShown, chartShown), (1, 0), reason: 'loader, no chart');
    expect(
      tester.widget<RateSparkline>(find.byType(RateSparkline)).points.last.rate,
      0.9,
    );
    // USD→EUR's year came from the cache.
    expect(fx.requests, ['USD/EUR', 'USD/GBP']);
  });

  // The sentence card's build asked the controller whether the local day had
  // rolled over, and on a new day the controller invalidated itself there,
  // during the build: in a debug build that threw "setState() or
  // markNeedsBuild() called during build." from the provider scope, unhandled,
  // the first time the card was built after midnight. The check now runs
  // after that frame, and the card still reloads once.
  testWidgets('Lookup: the sentence card reloads once after midnight, '
      'without changing a provider during the build', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = _Settings(db);
    settings.values['dictionary.dailySentence'] = jsonEncode({
      'day': _day(DateTime.now()),
      'sentence': {'en': 'Cached.', 'zh': '缓存。'},
    });
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(settings),
        dictionaryModelProvider.overrideWith(_LookupModel.new),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await db.close();
    });
    Widget panel(Locale locale) => l10nProviderHost(
      c,
      ExplorePanel(onPick: (_) {}),
      locale: locale,
      scaffold: true,
    );
    await tester.pumpWidget(panel(const Locale('en')));
    await tester.pumpAndSettle();
    expect(c.read(dailySentenceProvider).value?.en, 'Cached.');

    var loads = 0;
    c.listen(dailySentenceProvider, (_, next) {
      if (next.isLoading) loads++;
    });
    // Midnight passes with Lookup open, then the card builds again (here
    // for a change of language).
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    DailySentenceController.now = () => tomorrow;
    addTearDown(() => DailySentenceController.now = DateTime.now);
    await tester.pumpWidget(panel(const Locale('zh')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(loads, 1);
    // No Lookup model is stored, so the new day's sentence is "no model".
    expect(
      c.read(dailySentenceProvider.notifier).miss,
      DailySentenceMiss.noModel,
    );

    // Later builds the same day don't reload again.
    await tester.pumpWidget(panel(const Locale('en')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(loads, 1);
  });
}
