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
import 'package:buddy/services/convert/currency_metadata.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// ZWL, the Zimbabwean dollar the ZiG (ZWG) replaced in 2024, is dropped
/// from Convert: open.er-api.com quotes it at ZWG's rate, though 2,498.7242
/// ZWL made one ZWG, so a conversion came out about 2,500 times too large
/// (owner, 2026-11-26). It is never listed or found, even when a list
/// saved before has it; a saved choice of it falls back to the field's
/// first-use currency and its pin is dropped. ZWG stays.

class _Settings extends SettingsRepo {
  _Settings(super.db);
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  Future<int?> getInt(String key) async => int.tryParse(values[key] ?? '');
  @override
  Future<void> setInt(String key, int value) async => values[key] = '$value';
}

/// Quotes every pair at 2, and records which pairs it was asked for.
class _Fx extends FxClient {
  final rateCalls = <String>[];

  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async {
    rateCalls.add('$from/$to');
    return (rate: 2.0, asOf: '2026-11-25', source: FxSource.exchangeRateApi);
  }

  @override
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async => null;
}

Future<(ProviderContainer, _Settings, _Fx)> _open(
  WidgetTester tester, {
  Map<String, String> saved = const {},
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = _Settings(db)..values.addAll(saved);
  final fx = _Fx();
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsRepoProvider.overrideWithValue(settings),
      fxClientProvider.overrideWithValue(fx),
      fxHistoryClientProvider.overrideWithValue(fx),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.runAsync(db.close);
    ActivityRegistry.instance.reset();
  });
  await tester.runAsync(() async {
    c.read(convertPrefsProvider);
    await pumpEventQueue();
  });
  return (c, settings, fx);
}

void main() {
  test('the built-in list never lists ZWL', () {
    expect(currencyMetadata.containsKey('ZWL'), isFalse);
    expect(currenciesByName, isNot(contains('ZWL')));
    expect(currenciesByName, contains('ZWG'));
    expect(withdrawnCurrencies.containsKey('ZWL'), isFalse);
  });

  for (final (language, zimbabwe, zwl) in const [
    ('en', 'zimbabwe', ['ZWL', 'Zimbabwean dollar']),
    ('zh', '津巴布韦', ['ZWL', '津巴布韦元']),
  ]) {
    testWidgets('ZWL is not listed or found in $language, even when a list '
        'an earlier run saved has it', (tester) async {
      final (c, _, _) = await _open(
        tester,
        // The catalog a version before this one saved, ZWL in it.
        saved: {
          'convert.fx.currencies': jsonEncode(['EUR', 'USD', 'ZWG', 'ZWL']),
        },
      );
      expect(c.read(currencyCatalogProvider), contains('ZWG'));
      expect(c.read(currencyCatalogProvider), isNot(contains('ZWL')));
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(body: CurrencyPicker(value: 'USD')),
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      Finder row(String code) => find.byKey(ValueKey('currency-row-$code'));
      final search = find.byType(TextField);
      await tester.enterText(search, zimbabwe);
      await tester.pumpAndSettle();
      expect(row('ZWG'), findsOneWidget);
      expect(row('ZWL'), findsNothing);
      for (final words in zwl) {
        await tester.enterText(search, words);
        await tester.pumpAndSettle();
        expect(row('ZWL'), findsNothing, reason: words);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (language, pinned) in const [('en', 'Pinned'), ('zh', '已置顶')]) {
    testWidgets('a saved ZWL choice falls back to the first-use currency and '
        'its pin is dropped in $language', (tester) async {
      for (final (saved, from, to, pins) in const [
        (
          {
            'curFrom': 'ZWL',
            'curTo': 'JPY',
            'curAmount': '5',
            'currencyPins': ['ZWL', 'JPY'],
          },
          'USD',
          'JPY',
          ['JPY'],
        ),
        (
          {
            'curFrom': 'GBP',
            'curTo': 'ZWL',
            'curAmount': '5',
            'currencyPins': ['GBP', 'ZWL', 'EUR'],
          },
          'GBP',
          'EUR',
          ['GBP', 'EUR'],
        ),
      ]) {
        final (c, settings, fx) = await _open(
          tester,
          saved: {'convert.prefs': jsonEncode(saved)},
        );
        final prefs = c.read(convertPrefsProvider);
        expect((prefs.curFrom, prefs.curTo), (from, to));
        expect(prefs.currencyPins, pins);
        await tester.pumpWidget(
          l10nProviderHost(c, const ConvertScreen(), locale: Locale(language)),
        );
        await tester.pumpAndSettle();
        // Never converted with ZWL's rate: the pair asked is the fallback's.
        expect(fx.rateCalls, ['$from/$to']);
        final result = c.read(currencyControllerProvider).result!;
        expect((result.from, result.to, result.converted), (from, to, 10.0));
        Finder identity(String code) => find.byWidgetPredicate(
          (w) => w is CurrencyIdentity && w.code == code,
        );
        expect(identity('ZWL'), findsNothing);
        expect(identity(from), findsWidgets);
        expect(identity(to), findsWidgets);

        // The pins left are listed; ZWL's is gone.
        await tester.tap(identity(from).first);
        await tester.pumpAndSettle();
        expect(find.byType(CurrencyPicker), findsOneWidget);
        expect(find.text(pinned), findsOneWidget);
        for (final pin in pins) {
          expect(
            find.byKey(ValueKey('currency-row-$pin')),
            findsOneWidget,
            reason: pin,
          );
        }
        expect(find.byKey(const ValueKey('currency-row-ZWL')), findsNothing);
        Navigator.of(tester.element(find.byType(CurrencyPicker))).pop();
        await tester.pumpAndSettle();

        // The next save keeps the fallback, not ZWL.
        await tester.enterText(find.byType(TextField).first, '6');
        await tester.pumpAndSettle();
        await tester.runAsync(pumpEventQueue);
        final stored =
            jsonDecode(settings.values['convert.prefs']!)
                as Map<String, dynamic>;
        expect((stored['curFrom'], stored['curTo']), (from, to));
        expect(stored['currencyPins'], pins);
        expect(fx.rateCalls, ['$from/$to']);
        await tester.pumpWidget(const SizedBox());
      }
      expect(tester.takeException(), isNull);
    });
  }
}
