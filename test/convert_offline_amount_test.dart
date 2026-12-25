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
import 'package:buddy/features/weather/tool_error_view.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Convert offline over a rate kept from an earlier hour (TOOLS-02): a new
/// amount converts with it at once, the error and Retry stay where they
/// are, and only Retry, Refresh exchange rate or another currency asks the
/// network again (owner, 2026-11-25, TOOLS-48 line 2 A).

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

class _Prefs extends ConvertPrefsNotifier {
  @override
  ConvertPrefs build() =>
      const ConvertPrefs(loaded: true, curFrom: 'USD', curTo: 'EUR');
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['EUR', 'GBP', 'USD'];
}

/// No connection: every rate request fails at once, as in airplane mode.
class _Offline extends FxClient {
  final rateCalls = <String>[];

  /// When set, a request waits on it before failing (a stalled network).
  Completer<void>? stall;
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async {
    rateCalls.add('$from/$to');
    if (stall case final gate?) await gate.future;
    throw ToolServiceFailure(
      DioException(
        requestOptions: RequestOptions(path: '/v2/rate/$from/$to'),
        type: DioExceptionType.connectionError,
      ),
    );
  }

  @override
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async => null;
}

/// USD→EUR at 0.9 and back, saved in an hour long gone.
final _keptCache = jsonEncode({
  'sourceVersion': 2,
  'hour': '2026-11-24T09',
  'rates': {
    'USD_EUR': {'rate': 0.9, 'asOf': '2026-11-24', 'source': 'frankfurterV2'},
    'EUR_USD': {
      'rate': 1 / 0.9,
      'asOf': '2026-11-24',
      'source': 'frankfurterV2',
    },
  },
});

Future<(ProviderContainer, _Offline)> _openOffline(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = _Settings(db)..values['convert.fxCache'] = _keptCache;
  final fx = _Offline();
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsRepoProvider.overrideWithValue(settings),
      fxClientProvider.overrideWithValue(fx),
      fxHistoryClientProvider.overrideWithValue(fx),
      convertPrefsProvider.overrideWith(_Prefs.new),
      currencyCatalogProvider.overrideWith(_Catalog.new),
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
  if (find.text('Rate history').evaluate().isEmpty) {
    await tester.tap(find.text('Currency'));
    await tester.pumpAndSettle();
  }
  // Opened offline: the error and Retry over the kept rate.
  final st = c.read(currencyControllerProvider);
  expect(st.phase, FxPhase.error);
  expect(st.result?.converted, closeTo(0.9, 1e-9));
  expect(find.byType(ToolErrorView), findsOneWidget);
  expect(fx.rateCalls, ['USD/EUR']);
  return (c, fx);
}

Finder get _amount => find.byType(TextField).first;

/// A focused amount field keeps the Currency tab alive; without the focus
/// TabBarView makes the tab again on Units and back.
Future<void> _leaveField(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
}

/// The error and Retry over the kept rate, its figure not dimmed as for a
/// load.
void _expectKept(ProviderContainer c, WidgetTester tester) {
  expect(c.read(currencyControllerProvider).phase, FxPhase.error);
  expect(find.byType(ToolErrorView), findsOneWidget);
  expect(find.text('Retry'), findsOneWidget);
  expect(
    tester
        .widgetList<Opacity>(find.byType(Opacity))
        .where((o) => o.opacity == 0.25),
    isEmpty,
  );
}

void main() {
  testWidgets('a new amount converts with the kept rate at once: no request, '
      'the error and Retry stay', (tester) async {
    final (c, fx) = await _openOffline(tester);
    final errorTop = tester.getTopLeft(find.byType(ToolErrorView)).dy;

    await tester.enterText(_amount, '5');
    await tester.pump();
    var st = c.read(currencyControllerProvider);
    expect(st.phase, FxPhase.error);
    expect(st.error, isNotEmpty);
    expect(st.result?.amount, 5);
    expect(st.result?.converted, closeTo(4.5, 1e-9));
    expect(find.text('4.5 EUR'), findsOneWidget);
    expect(find.byType(ToolErrorView), findsOneWidget);
    expect(tester.getTopLeft(find.byType(ToolErrorView)).dy, errorTop);
    expect(find.text('Retry'), findsOneWidget);

    await tester.enterText(_amount, '50');
    await tester.pumpAndSettle();
    st = c.read(currencyControllerProvider);
    expect(st.phase, FxPhase.error);
    expect(st.result?.converted, closeTo(45, 1e-9));
    expect(find.text('45 EUR'), findsOneWidget);
    expect(fx.rateCalls, ['USD/EUR'], reason: 'no request per keystroke');
  });

  testWidgets('an emptied amount keeps the kept rate for the next figure, '
      'and Enter sends nothing', (tester) async {
    final (c, fx) = await _openOffline(tester);

    await tester.enterText(_amount, '');
    await tester.pump();
    expect(c.read(currencyControllerProvider).phase, FxPhase.error);
    expect(find.byType(ToolErrorView), findsOneWidget);

    await tester.enterText(_amount, '7');
    await tester.pump();
    expect(
      c.read(currencyControllerProvider).result?.converted,
      closeTo(6.3, 1e-9),
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(currencyControllerProvider).phase, FxPhase.error);
    expect(find.byType(ToolErrorView), findsOneWidget);
    expect(fx.rateCalls, ['USD/EUR']);
  });

  testWidgets('Retry, Refresh exchange rate and another currency still ask '
      'the network', (tester) async {
    final (_, fx) = await _openOffline(tester);
    await tester.enterText(_amount, '5');
    await tester.pumpAndSettle();
    expect(fx.rateCalls, hasLength(1));

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(fx.rateCalls, hasLength(2));

    await tester.ensureVisible(findTooltip('Refresh exchange rate'));
    await tester.tap(findTooltip('Refresh exchange rate'));
    await tester.pumpAndSettle();
    expect(fx.rateCalls, hasLength(3));

    await tester.tap(findTooltip('Swap'));
    await tester.pumpAndSettle();
    expect(fx.rateCalls.last, 'EUR/USD');
  });

  // TOOLS-50 line 1: the Currency tab is made again on Units and back and
  // when Convert is opened again; neither asks the network over a kept rate.
  testWidgets('Units and back over a kept rate sends nothing, even on a '
      'stalled network: the error, Retry and the figure stay', (tester) async {
    final (c, fx) = await _openOffline(tester);
    await tester.enterText(_amount, '5');
    await tester.pumpAndSettle();
    await _leaveField(tester);
    await tester.tap(find.text('Units'));
    await tester.pumpAndSettle();
    fx.stall = Completer<void>();

    await tester.tap(find.text('Currency'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    _expectKept(c, tester);
    expect(find.text('4.5 EUR'), findsOneWidget);
    expect(fx.rateCalls, ['USD/EUR']);

    fx.stall!.complete();
    await tester.pumpAndSettle();
    _expectKept(c, tester);
    expect(fx.rateCalls, ['USD/EUR']);
  });

  testWidgets('Convert opened again over a kept rate sends nothing', (
    tester,
  ) async {
    final (c, fx) = await _openOffline(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
    await tester.pumpAndSettle();
    _expectKept(c, tester);
    expect(find.text('0.9 EUR'), findsOneWidget);
    expect(fx.rateCalls, ['USD/EUR']);
  });

  testWidgets('an emptied amount, Units and back: the next figure still '
      'converts with the kept rate', (tester) async {
    final (c, fx) = await _openOffline(tester);
    await tester.enterText(_amount, '');
    await tester.pumpAndSettle();
    await _leaveField(tester);
    await tester.tap(find.text('Units'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Currency'));
    await tester.pumpAndSettle();
    _expectKept(c, tester);

    await tester.enterText(_amount, '7');
    await tester.pump();
    expect(
      c.read(currencyControllerProvider).result?.converted,
      closeTo(6.3, 1e-9),
    );
    _expectKept(c, tester);
    expect(fx.rateCalls, ['USD/EUR']);
  });
}
