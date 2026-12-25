import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Convert's currency list is the one built into Buddy: it no longer asks
/// the rate sources for their currency lists (owner, 2026-11-26, Currency
/// list refresh B), as under the flag-or-mark rule they could add no
/// currency the built-in list lacks. Rates keep their own requests and
/// cache. A list an earlier run saved is ignored, never backed up, and
/// removed from the device.

const _oldList = 'convert.fx.currencies';
const _oldStamp = 'convert.fx.currencies.updatedAt';

/// Frankfurter v2 quotes every pair at 2; [offline] fails every request.
class _Wire implements HttpClientAdapter {
  final paths = <String>[];
  bool offline = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    paths.add(path);
    if (offline) return ResponseBody.fromString('{}', 503);
    final Object? body = path.startsWith('/v2/rate/')
        ? {'date': '2026-11-25', 'rate': 2.0}
        : null;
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

/// The currency-list requests Convert made before.
bool _listRequest(String path) =>
    path == '/v1/currencies' ||
    path == '/v2/currencies' ||
    path == '/v6/latest/USD';

void main() {
  late AppDatabase db;
  late _Wire wire;
  late Dio dio;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    wire = _Wire();
    dio = Dio()..httpClientAdapter = wire;
    final fx = FxClient(dio);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fxClientProvider.overrideWithValue(fx),
        fxHistoryClientProvider.overrideWithValue(fx),
      ],
    );
  });

  Future<void> closeAll(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    dio.close();
    await tester.runAsync(db.close);
    ActivityRegistry.instance.reset();
  }

  testWidgets('Convert and its picker make no currency-list request, and '
      'rates still load and are kept for offline use', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
    await tester.pumpAndSettle();
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    final result = c.read(currencyControllerProvider).result!;
    expect((result.from, result.to, result.converted), ('USD', 'EUR', 2.0));
    expect(result.source, FxSource.frankfurterV2);
    expect(wire.paths, contains('/v2/rate/USD/EUR'));

    // Open the picker and search it, as the refresh used to start there.
    await tester.tap(
      find
          .byWidgetPredicate((w) => w is CurrencyIdentity && w.code == 'USD')
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(CurrencyPicker), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'franc');
    await tester.pumpAndSettle();
    await tester.runAsync(pumpEventQueue);
    expect(wire.paths.where(_listRequest), isEmpty);
    expect(c.read(currencyCatalogProvider), currenciesByName);

    // The rate is kept: offline, a new amount converts with it at once.
    final cache = await tester.runAsync(
      () => c.read(settingsRepoProvider).getString('convert.fxCache'),
    );
    expect(cache, contains('USD_EUR'));
    Navigator.of(tester.element(find.byType(CurrencyPicker))).pop();
    await tester.pumpAndSettle();
    wire.offline = true;
    await tester.enterText(find.byType(TextField).first, '3');
    await tester.pumpAndSettle();
    expect(c.read(currencyControllerProvider).result!.converted, 6.0);
    expect(wire.paths.where(_listRequest), isEmpty);
    await closeAll(tester);
  });

  testWidgets('a currency list an earlier run saved is ignored, never backed '
      'up, and removed from the device', (tester) async {
    await tester.runAsync(() async {
      final settings = SettingsRepo(db);
      await settings.setString(_oldList, jsonEncode(['ADA', 'ZZZ', 'USD']));
      // Two hours old: the refresh, when there was one, ran again.
      await settings.setInt(
        _oldStamp,
        DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch,
      );
    });
    await tester.pumpWidget(
      l10nProviderHost(c, const Scaffold(body: CurrencyPicker(value: 'USD'))),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(pumpEventQueue);
    expect(c.read(currencyCatalogProvider), currenciesByName);
    await tester.enterText(find.byType(TextField), 'ADA');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('currency-row-ADA')), findsNothing);
    expect(find.byKey(const ValueKey('currency-row-ZZZ')), findsNothing);
    // Convert neither reads nor rewrites it.
    expect(
      await tester.runAsync(() => SettingsRepo(db).getString(_oldList)),
      jsonEncode(['ADA', 'ZZZ', 'USD']),
    );
    expect(wire.paths.where(_listRequest), isEmpty);

    for (final key in [_oldList, _oldStamp]) {
      expect(SettingsRepo.retiredKeys, contains(key));
      expect(SettingsRepo.isBackedUp(key), isFalse);
    }
    // Removed as the app's settings load, as other retired settings are.
    await tester.runAsync(() => c.read(uiFontFamilyProvider.notifier).load());
    for (final key in [_oldList, _oldStamp]) {
      expect(
        await tester.runAsync(() => SettingsRepo(db).getString(key)),
        isNull,
        reason: key,
      );
    }
    await closeAll(tester);
  });
}
