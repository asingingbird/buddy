import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:drift/drift.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  Widget buildApp(Widget child, Locale locale) {
    return ProviderScope(
      overrides: [currencyCatalogProvider.overrideWith(_OfflineCurrencies.new)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    );
  }

  testWidgets('zh currency mode renders localized strings', (tester) async {
    // A phone-shaped window rather than the 800x600 default, which is shorter
    // than any real device: the currency sheet is a fraction of the screen
    // height, so at 600px only a handful of rows fit and the assertions below
    // turn into a test of the window size.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(const ConvertScreen(), const Locale('zh')),
    );
    await tester.pumpAndSettle();

    // App bar title
    expect(find.text('换算'), findsOneWidget);

    // Tabs
    expect(find.text('货币'), findsOneWidget);
    expect(find.text('单位'), findsOneWidget);

    // Currency tab content
    expect(find.text('数量'), findsOneWidget);
    expect(find.text('从'), findsOneWidget);
    expect(find.text('到'), findsOneWidget);

    // Expanded sheet for Currency
    await tester.tap(find.byIcon(Icons.arrow_drop_down).first);
    await tester.pumpAndSettle();

    // Names remain discoverable even as source-driven catalogs expand.
    final search = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    // Looked for in the list's rows: a text finder over the whole sheet
    // also matches the search field the name was typed into.
    Finder rowsShowing(String name) => find.descendant(
      of: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('currency-row-'),
        ),
      ),
      matching: find.textContaining(name),
    );
    for (final name in ['人民币', '阿联酋', '阿根廷']) {
      await tester.enterText(search, name);
      await tester.pumpAndSettle();
      expect(rowsShowing(name), findsWidgets, reason: name);
    }

    // Close sheet
    await tester.tapAt(const Offset(10, 10)); // tap outside
    await tester.pumpAndSettle();
  });

  testWidgets('currency picker search finds by code and by country', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(const ConvertScreen(), const Locale('zh')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_drop_down).first);
    await tester.pumpAndSettle();

    final search = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    Finder rows() => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('currency-row-'),
      ),
    );
    String firstRow() => (tester.widget(rows().first).key! as ValueKey<String>)
        .value
        .substring('currency-row-'.length);

    // Currency code, in any case.
    await tester.enterText(search, 'jpy');
    await tester.pumpAndSettle();
    expect(firstRow(), contains('JPY'));

    // Country name in the app language …
    await tester.enterText(search, '日本');
    await tester.pumpAndSettle();
    expect(rows(), findsOneWidget);
    expect(firstRow(), contains('JPY'));

    // … and in English, whatever the app language.
    await tester.enterText(search, 'japan');
    await tester.pumpAndSettle();
    expect(firstRow(), contains('JPY'));

    await tester.enterText(search, '印尼盾');
    await tester.pumpAndSettle();
    expect(firstRow(), contains('IDR'));
    await tester.enterText(search, 'renminbi');
    await tester.pumpAndSettle();
    expect(firstRow(), contains('CNY'));

    await tester.enterText(search, 'zzzz');
    await tester.pumpAndSettle();
    expect(rows(), findsNothing);
    expect(find.text('没有匹配的货币'), findsOneWidget);

    await tester.enterText(search, '');
    await tester.pumpAndSettle();
    expect(rows(), findsWidgets);
  });

  testWidgets('zh unit mode renders localized strings', (tester) async {
    await tester.pumpWidget(
      buildApp(const ConvertScreen(), const Locale('zh')),
    );
    await tester.pumpAndSettle();

    // Switch to units tab
    await tester.tap(find.text('单位'));
    await tester.pumpAndSettle();

    // Find category picker
    expect(find.text('类别'), findsOneWidget);

    // Expanded category sheet
    await tester.tap(
      find.byIcon(Icons.arrow_drop_down).at(1),
    ); // 'From' unit picker
    await tester.pumpAndSettle();

    // Check some units inside length category
    expect(find.textContaining('米'), findsWidgets);
    expect(find.textContaining('厘米'), findsWidgets);
  });

  /// The choices the open picker sheet lists, top to bottom.
  List<String> sheetChoices(WidgetTester tester) => [
    for (final tile in tester.widgetList<ListTile>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(ListTile),
      ),
    ))
      (tile.title! as Text).data!,
  ];

  // XC-45.7: a unit's choice brackets its symbol as the language does, in
  // full-width brackets in Chinese as its unit names do, in every category.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('XC-45.7 unit choices bracket the symbol as the language does '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final l10n = lookupAppLocalizations(locale);
      final zh = locale.languageCode == 'zh';
      await tester.pumpWidget(buildApp(const ConvertScreen(), locale));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.convertUnitsTab));
      await tester.pumpAndSettle();
      for (final category in UnitCategory.values) {
        await tester.tap(find.byIcon(Icons.arrow_drop_down).at(0));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text(category.labelLocal(l10n)),
          ),
        );
        await tester.pumpAndSettle();
        // The From unit's sheet.
        await tester.tap(find.byIcon(Icons.arrow_drop_down).at(1));
        await tester.pumpAndSettle();
        final units = UnitConverter.unitsFor(category);
        final choices = sheetChoices(tester);
        expect(choices, hasLength(units.length), reason: category.name);
        for (final (i, unit) in units.indexed) {
          final name = unit.nameLocal(l10n);
          expect(choices[i], startsWith(name));
          expect(
            choices[i].substring(name.length),
            zh ? '（${unit.symbol}）' : ' (${unit.symbol})',
            reason: choices[i],
          );
          if (zh) {
            expect(
              choices[i].contains(RegExp('[()]')),
              isFalse,
              reason: choices[i],
            );
          }
        }
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text(choices.first),
          ),
        );
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('unit/country resolvers return localized values', (tester) async {
    await tester.pumpWidget(
      buildApp(
        Builder(
          builder: (context) {
            final l10n = AppLocalizations.of(context);
            final infoUsd = currencyInfoOf('USD');
            final infoGbp = currencyInfoOf('GBP');

            expect(infoUsd.nameLocal(l10n), l10n.convertCurrencyName_usd);
            expect(infoGbp.nameLocal(l10n), l10n.convertCurrencyName_gbp);

            expect(UnitCategory.length.labelLocal(l10n), '长度');
            expect(UnitCategory.mass.labelLocal(l10n), '质量');

            final m = UnitConverter.unitsFor(
              UnitCategory.length,
            ).firstWhere((u) => u.id == 'm');
            expect(m.nameLocal(l10n), '米');

            return const SizedBox();
          },
        ),
        const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
  });
}
