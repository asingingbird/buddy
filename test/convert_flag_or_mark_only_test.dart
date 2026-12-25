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
import 'package:buddy/features/convert/currency_marks.dart';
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

/// Convert lists only the currencies it draws with the flag of their country
/// or region, and the three it draws with their official marks, BTC, BCH and
/// LTC (owner, 2026-11-26: "in convert currency, let's remove those without a
/// flag or official marker, like ADA / ANG / etc."). Every other code goes,
/// whether a rate source or a currency list an earlier run saved has it: it
/// is never listed or found, a saved From or To of it reads as the currency
/// a fresh install starts with, a pin of it is dropped, and it is never
/// converted with. The one exception: the five currencies in daily use that
/// several countries or territories share, XOF, XAF, XCD, XPF and XCG, are
/// listed with Buddy's regional marks (owner, 2026-11-26, Everyday
/// currencies B; test/convert_everyday_currencies_test.dart).

/// The snapshot's codes without a flag or a mark, and the codes
/// the sources list that the snapshot lacks (Frankfurter v2 and
/// open.er-api.com, checked 2026-11-26).
const _removedFromSnapshot = [
  'ANG',
  'CMD',
  'ETH',
  'XAG',
  'XAU',
  'XDR',
  'XPD',
  'XPT',
  'XRP',
];
const _removedFromSources = [
  'ADA', 'APT', 'ARB', 'AXS', 'CHZ', 'CRV', 'DOT', 'ENA', 'ETC', 'FIL', //
  'ICP', 'POL', 'SNX', 'SOL', 'SUI', 'UNI', 'XLM', 'XTZ', 'ZEC', 'ZWL',
];
const _removed = [..._removedFromSnapshot, ..._removedFromSources];

/// Every code Convert keeps: the snapshot's flags, the three official marks
/// and the five regional ones.
const _kept = [
  'AED', 'AFN', 'ALL', 'AMD', 'AOA', 'ARS', 'AUD', 'AWG', 'AZN', 'BAM', //
  'BBD', 'BCH', 'BDT', 'BGN', 'BHD', 'BIF', 'BMD', 'BND', 'BOB', 'BRL', //
  'BSD', 'BTC', 'BTN', 'BWP', 'BYN', 'BZD', 'CAD', 'CDF', 'CHF', 'CLF', //
  'CLP', 'CNH', 'CNY', 'COP', 'CRC', 'CUP', 'CVE', 'CZK', 'DJF', 'DKK', //
  'DOP', 'DZD', 'EGP', 'ERN', 'ETB', 'EUR', 'FJD', 'FKP', 'FOK', 'GBP', //
  'GEL', 'GGP', 'GHS', 'GIP', 'GMD', 'GNF', 'GTQ', 'GYD', 'HKD', 'HNL', //
  'HRK', 'HTG', 'HUF', 'IDR', 'ILS', 'IMP', 'INR', 'IQD', 'IRR', 'ISK', //
  'JEP', 'JMD', 'JOD', 'JPY', 'KES', 'KGS', 'KHR', 'KID', 'KMF', 'KPW', //
  'KRW', 'KWD', 'KYD', 'KZT', 'LAK', 'LBP', 'LKR', 'LRD', 'LSL', 'LTC', //
  'LYD', 'MAD', 'MDL', 'MGA', 'MKD', 'MMK', 'MNT', 'MOP', 'MRU', 'MUR', //
  'MVR', 'MWK', 'MXN', 'MYR', 'MZN', 'NAD', 'NGN', 'NIO', 'NOK', 'NPR', //
  'NZD', 'OMR', 'PAB', 'PEN', 'PGK', 'PHP', 'PKR', 'PLN', 'PYG', 'QAR', //
  'RON', 'RSD', 'RUB', 'RWF', 'SAR', 'SBD', 'SCR', 'SDG', 'SEK', 'SGD', //
  'SHP', 'SLE', 'SLL', 'SOS', 'SRD', 'SSP', 'STN', 'SVC', 'SYP', 'SZL', //
  'THB', 'TJS', 'TMT', 'TND', 'TOP', 'TRY', 'TTD', 'TVD', 'TWD', 'TZS', //
  'UAH', 'UGX', 'USD', 'UYU', 'UZS', 'VES', 'VND', 'VUV', 'WST', 'XAF', //
  'XCD', 'XCG', 'XOF', 'XPF', 'YER', 'ZAR', 'ZMW', 'ZWG',
];
const _marks = {'BTC', 'BCH', 'LTC', 'XAF', 'XCD', 'XCG', 'XOF', 'XPF'};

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

/// The codes of the currency rows on screen.
List<String> _rows(WidgetTester tester) => [
  for (final element
      in find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('currency-row-'),
          )
          .evaluate())
    (element.widget.key! as ValueKey<String>).value.substring(13),
];

void main() {
  test('the bundled catalog is the flags and the marks, and only them', () {
    expect(currenciesByName, _kept);
    for (final code in _removed) {
      expect(currencyMetadata.containsKey(code), isFalse, reason: code);
      expect(currencyInfo.containsKey(code), isFalse, reason: code);
    }
    // The withdrawn ones left keep their flags and their withdrawn line.
    expect(withdrawnCurrencies.keys, unorderedEquals(['BGN', 'HRK', 'SLL']));
  });

  testWidgets('a currency list saved by an earlier run never brings one '
      'back', (tester) async {
    final saved = jsonEncode([..._removed, 'EUR', 'USD']);
    final (c, settings, _) = await _open(
      tester,
      saved: {'convert.fx.currencies': saved},
    );
    expect(c.read(currencyCatalogProvider), _kept);
    // Ignored, not rewritten (test/convert_no_list_refresh_test.dart).
    expect(settings.values['convert.fx.currencies'], saved);
  });

  testWidgets('every code kept draws its flag or its mark', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: [
              for (final code in _kept) CurrencyIdentity(code, key: Key(code)),
            ],
          ),
        ),
      ),
    );
    for (final code in _kept) {
      final identity = find.byKey(Key(code));
      final mark = find.descendant(
        of: identity,
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is CurrencyMarkPainter,
        ),
      );
      final flag = currencyInfoOf(code).flag;
      if (_marks.contains(code)) {
        expect(mark, findsOneWidget, reason: code);
        expect(CurrencyIdentity.identityKey(code), code);
      } else {
        expect(mark, findsNothing, reason: code);
        expect(
          find.descendant(of: identity, matching: find.text(flag)),
          findsOneWidget,
          reason: code,
        );
        expect(CurrencyIdentity.identityKey(code), flag, reason: code);
      }
      // Never its letters in a badge.
      expect(
        find.descendant(of: identity, matching: find.text(code)),
        findsNothing,
        reason: code,
      );
    }
  });

  for (final (language, queries, kept) in const [
    (
      'en',
      [
        'ADA', 'Cardano', 'ETH', 'ether', 'ethereum', 'XRP', 'ripple', //
        'gold', 'XAU', 'silver', 'platinum', 'palladium', 'SDR', //
        'special drawing rights', 'IMF', 'ANG', //
        'Netherlands Antillean guilder', 'guilder', //
        'CMD', 'COMESA', 'SOL', 'DOT', 'ZWL', 'Zimbabwean dollar',
      ],
      [('bitcoin', 'BTC'), ('bitcoin cash', 'BCH'), ('litecoin', 'LTC')],
    ),
    (
      'zh',
      [
        '以太坊', '以太币', '瑞波币', '黄金', '白银', '铂金', '钯金', //
        '特别提款权', '荷属安的列斯盾', '东南非共同市场元', '津巴布韦元',
      ],
      [('比特币', 'BTC'), ('比特币现金', 'BCH'), ('莱特币', 'LTC')],
    ),
  ]) {
    testWidgets('no removed code is listed or found in $language, even when '
        'a source or a saved list has it', (tester) async {
      final (c, _, _) = await _open(
        tester,
        saved: {'convert.fx.currencies': jsonEncode(_removed)},
      );
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(body: CurrencyPicker(value: 'USD')),
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      expect(_rows(tester), isNotEmpty);
      expect(_rows(tester).where(_removed.contains), isEmpty);
      final search = find.byType(TextField);
      for (final query in queries) {
        await tester.enterText(search, query);
        await tester.pumpAndSettle();
        expect(_rows(tester).where(_removed.contains), isEmpty, reason: query);
      }
      // The marks are found as before.
      for (final (query, code) in kept) {
        await tester.enterText(search, query);
        await tester.pumpAndSettle();
        expect(_rows(tester), contains(code), reason: query);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (language, pinned) in const [('en', 'Pinned'), ('zh', '已置顶')]) {
    testWidgets('a saved removed From or To reads as the first-use currency, '
        'its pin goes and it is never converted with, in $language', (
      tester,
    ) async {
      for (final (saved, from, to, pins) in const [
        (
          {
            'curFrom': 'XAU',
            'curTo': 'XDR',
            'curAmount': '5',
            'currencyPins': ['ETH', 'JPY', 'ADA', 'XPT', 'BTC'],
          },
          'USD',
          'EUR',
          ['JPY', 'BTC'],
        ),
        (
          {
            'curFrom': 'LTC',
            'curTo': 'ANG',
            'curAmount': '5',
            'currencyPins': ['CMD', 'LTC', 'XAG', 'HRK'],
          },
          'LTC',
          'EUR',
          ['LTC', 'HRK'],
        ),
        // Kept codes, a mark and a withdrawn flag, are kept as they were.
        (
          {
            'curFrom': 'BCH',
            'curTo': 'HRK',
            'curAmount': '5',
            'currencyPins': ['HRK', 'BCH', 'CNH'],
          },
          'BCH',
          'HRK',
          ['HRK', 'BCH', 'CNH'],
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
        expect(fx.rateCalls, ['$from/$to']);
        final result = c.read(currencyControllerProvider).result!;
        expect((result.from, result.to, result.converted), (from, to, 10.0));
        Finder identity(String code) => find.byWidgetPredicate(
          (w) => w is CurrencyIdentity && w.code == code,
        );
        for (final code in _removed) {
          expect(identity(code), findsNothing, reason: code);
        }
        expect(identity(from), findsWidgets);
        expect(identity(to), findsWidgets);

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
        expect(_rows(tester).where(_removed.contains), isEmpty);
        Navigator.of(tester.element(find.byType(CurrencyPicker))).pop();
        await tester.pumpAndSettle();

        // The next save keeps what was read, not the removed codes.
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
