import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/currency_marks.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/ui/currency_identity_palette.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['BAM', 'BTC', 'CNY', 'EUR', 'LTC', 'USD'];
}

void main() {
  test('symbols and asset aliases are additive in both languages', () {
    for (final l10n in [AppLocalizationsEn(), AppLocalizationsZh()]) {
      for (final (code, term) in [
        ('BTC', '₿'),
        ('BTC', '比特币'),
        ('BCH', 'bitcoin cash'),
        ('LTC', 'litecoin'),
        ('LTC', '莱特币'),
        ('EUR', '€'),
      ]) {
        expect(currencyInfoOf(code).searchTerms(l10n), contains(term));
      }
      expect(currencyInfoOf('CNY').searchTerms(l10n), contains('renminbi'));
      expect(currencyInfoOf('GBP').searchTerms(l10n), contains('sterling'));
    }
  });

  test('the marks stay distinct, same issuer shares flag, unknown is code', () {
    const codes = ['BTC', 'BCH', 'LTC', 'XAF', 'XOF', 'XCD', 'XPF', 'XCG'];
    expect(
      codes.map(CurrencyIdentity.identityKey).toSet(),
      hasLength(codes.length),
    );
    expect(
      CurrencyIdentity.identityKey('CNH'),
      CurrencyIdentity.identityKey('CNY'),
    );
    expect(CurrencyIdentity.identityKey('ZZQ'), 'ZZQ');
    // Every disc keeps its emblem apart: white on it reads at 3:1 (WCAG
    // 1.4.11), in both themes, as no disc is themed, except the official
    // Bitcoin and Bitcoin Cash marks, which keep their brand colours.
    const emblemDiscs = [
      CurrencyIdentityPalette.litecoin,
      CurrencyIdentityPalette.centralAfrica,
      CurrencyIdentityPalette.westAfrica,
      CurrencyIdentityPalette.caribbean,
      CurrencyIdentityPalette.pacific,
      CurrencyIdentityPalette.antilles,
    ];
    final white = CurrencyIdentityPalette.mark.computeLuminance();
    for (final color in emblemDiscs) {
      expect(
        (white + .05) / (color.computeLuminance() + .05),
        greaterThanOrEqualTo(3),
        reason: '$color',
      );
    }
    expect(emblemDiscs.toSet(), hasLength(emblemDiscs.length));
  });

  testWidgets(
    'pins do not select or close, persist and are shared by both pickers',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      var container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      String? selected;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  for (final value in ['USD', 'EUR'])
                    TextButton(
                      key: ValueKey('open-$value'),
                      onPressed: () async {
                        selected = await showAppPickerSheet<String>(
                          context: context,
                          builder: (_) => CurrencyPicker(value: value),
                        );
                      },
                      child: Text(value),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-USD')));
      await tester.pumpAndSettle();
      final search = find.descendant(
        of: find.byType(CurrencyPicker),
        matching: find.byType(TextField),
      );
      await tester.enterText(search, 'bitcoin');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('currency-pin-BTC')));
      await tester.pumpAndSettle();
      expect(selected, isNull);
      expect(find.byType(CurrencyPicker), findsOneWidget);
      expect(container.read(convertPrefsProvider).currencyPins, ['BTC']);
      expect(
        tester.getSize(find.byKey(const ValueKey('currency-pin-BTC'))),
        const Size(48, 48),
      );
      await tester.enterText(search, '₿');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('currency-row-BTC')), findsOneWidget);
      expect(find.byKey(const ValueKey('currency-row-CNY')), findsNothing);
      await tester.enterText(search, '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('currency-row-BTC')), findsOneWidget);
      final btcY = tester
          .getTopLeft(find.byKey(const ValueKey('currency-row-BTC')))
          .dy;
      final cnyY = tester
          .getTopLeft(find.byKey(const ValueKey('currency-row-CNY')))
          .dy;
      expect(btcY, lessThan(cnyY));
      expect(
        tester.getSize(find.byKey(const ValueKey('currency-row-BTC'))).height,
        greaterThanOrEqualTo(64),
      );
      await tester.runAsync(() async {
        await pumpEventQueue();
        final raw = await container
            .read(settingsRepoProvider)
            .getString('convert.prefs');
        expect((jsonDecode(raw!) as Map)['currencyPins'], ['BTC']);
      });
      Navigator.of(tester.element(find.byType(CurrencyPicker))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-EUR')));
      await tester.pumpAndSettle();
      expect(findTooltip('Unpin BTC'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('BTC.*Digital asset')),
        findsOneWidget,
      );
      semantics.dispose();
      await tester.tap(find.byKey(const ValueKey('currency-pin-BTC')));
      await tester.pumpAndSettle();
      expect(container.read(convertPrefsProvider).currencyPins, isEmpty);
      expect(find.byType(CurrencyPicker), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(container.read(convertPrefsProvider).currencyPins, ['BTC']);
      await tester.tap(find.byKey(const ValueKey('currency-pin-BTC')));
      await tester.pumpAndSettle();
      expect(container.read(convertPrefsProvider).currencyPins, isEmpty);
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      await tester.runAsync(() => pumpEventQueue());
      await tester.runAsync(() async {
        await container
            .read(convertPrefsProvider.notifier)
            .update((p) => p.copyWith(currencyPins: const ['USD', 'CNY']));
      });
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      expect(container.read(convertPrefsProvider).currencyPins, ['USD', 'CNY']);
    },
  );

  for (final language in ['en', 'zh']) {
    testWidgets('full metadata survives wrapping at large text in $language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(280, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: const CurrencyPicker(value: 'USD'),
            ),
          ),
          locale: Locale(language),
          theme: l10nTheme(themeSize: 14),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byType(TextField);
      await tester.enterText(search, 'BAM');
      await tester.pumpAndSettle();
      final l10n = language == 'zh'
          ? AppLocalizationsZh()
          : AppLocalizationsEn();
      final full = currencyInfoOf('BAM').nameLocal(l10n);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('BAM.*${RegExp.escape(full)}')),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('currency-row-BAM'))).height,
        greaterThan(64),
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  // HRK, SLL and BGN are no longer legal tender and open.er-api.com still
  // lists them: each row says when it stopped and what replaced it, where
  // its territory was, but keeps its flag, and is still found by its name
  // and territory and chosen as before (owner, 2026-11-26).
  for (final (language, cases) in const [
    (
      'en',
      [
        (
          'HRK',
          'kuna',
          'Croatia',
          'Withdrawn in 2023, replaced by EUR',
          'HRK · Croatian kuna, Withdrawn in 2023, replaced by EUR',
        ),
        (
          'SLL',
          'leone',
          'Sierra Leone',
          'Withdrawn in 2024, replaced by SLE',
          'SLL · Sierra Leonean leone (1964—2022), '
              'Withdrawn in 2024, replaced by SLE',
        ),
        (
          'BGN',
          'lev',
          'Bulgaria',
          'Withdrawn in 2026, replaced by EUR',
          'BGN · Bulgarian lev, Withdrawn in 2026, replaced by EUR',
        ),
      ],
    ),
    (
      'zh',
      [
        (
          'HRK',
          '库纳',
          '克罗地亚',
          '已于 2023 年停用，由 EUR 取代',
          'HRK · 克罗地亚库纳，已于 2023 年停用，由 EUR 取代',
        ),
        (
          'SLL',
          '利昂',
          '塞拉利昂',
          '已于 2024 年停用，由 SLE 取代',
          'SLL · 塞拉利昂利昂，已于 2024 年停用，由 SLE 取代',
        ),
        (
          'BGN',
          '列弗',
          '保加利亚',
          '已于 2026 年停用，由 EUR 取代',
          'BGN · 保加利亚列弗，已于 2026 年停用，由 EUR 取代',
        ),
      ],
    ),
  ]) {
    testWidgets('HRK, SLL and BGN say they are withdrawn in $language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_Replaced.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      String? chosen;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => chosen = await showAppPickerSheet(
                  context: context,
                  builder: (_) => const CurrencyPicker(value: 'USD'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          locale: Locale(language),
        ),
      );
      Finder row(String code) => find.byKey(ValueKey('currency-row-$code'));
      Finder rowText(String code, String text) =>
          find.descendant(of: row(code), matching: find.text(text));

      for (final (code, name, territory, withdrawn, spoken) in cases) {
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final search = find.byType(TextField);
        await tester.enterText(search, name);
        await tester.pumpAndSettle();
        expect(rowText(code, withdrawn), findsOneWidget, reason: code);
        // Only the withdrawn row says so: the one that replaced it, listed
        // beside it by the same name or territory, does not.
        expect(find.text(withdrawn), findsOneWidget, reason: code);
        expect(rowText(code, territory), findsNothing, reason: code);
        final semantics = tester.ensureSemantics();
        expect(find.bySemanticsLabel(spoken), findsOneWidget, reason: code);
        semantics.dispose();
        // Its flag stays.
        final flag = const {'HRK': '🇭🇷', 'SLL': '🇸🇱', 'BGN': '🇧🇬'}[code]!;
        expect(rowText(code, flag), findsOneWidget, reason: code);
        expect(CurrencyIdentity.identityKey(code), flag, reason: code);
        expect(
          find.descendant(
            of: row(code),
            matching: find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is CurrencyMarkPainter,
            ),
          ),
          findsNothing,
          reason: code,
        );

        // Search finds it by its territory as before, not by the new words.
        await tester.enterText(search, territory);
        await tester.pumpAndSettle();
        expect(row(code), findsOneWidget, reason: code);
        // The whole line, and its last part alone ("replaced by EUR", "由
        // EUR 取代"), as search scores each comma-separated part on its own.
        for (final words in [withdrawn, withdrawn.split(_clause).last]) {
          await tester.enterText(search, words);
          await tester.pumpAndSettle();
          expect(row(code), findsNothing, reason: '$code: $words');
        }
        await tester.enterText(search, code);
        await tester.pumpAndSettle();
        await tester.tap(rowText(code, withdrawn));
        await tester.pumpAndSettle();
        expect(chosen, code);
      }
      expect(tester.takeException(), isNull);
    });
  }
}

/// A clause break in an en or zh line.
final _clause = RegExp(r'[,，]\s*');

class _Replaced extends CurrencyCatalog {
  @override
  List<String> build() => ['BGN', 'EUR', 'HRK', 'SLE', 'SLL', 'USD'];
}
