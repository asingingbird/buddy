import 'package:buddy/features/convert/region_number_locales.dart';
import 'package:buddy/features/convert/regional_amount.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

/// Convert reads and writes the decimal separator of the region the device
/// reports (its locale's country), as the decimal keyboard types it: an
/// English or Chinese phone set to Germany or the Netherlands types "," (CHK-23
/// step 1), though intl knows no en_DE, en_NL or zh_DE.
void main() {
  void useLocale(WidgetTester tester, Locale locale) {
    tester.platformDispatcher.localeTestValue = locale;
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
  }

  for (final locale in const [
    Locale('en', 'DE'),
    Locale('en', 'NL'),
    Locale('zh', 'DE'),
    Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hans',
      countryCode: 'DE',
    ),
  ]) {
    testWidgets('$locale reads and writes its region\'s decimal comma', (
      tester,
    ) async {
      useLocale(tester, locale);
      expect(parseRegionalAmount('1,5'), 1.5);
      expect(parseRegionalAmount('1.234,56'), 1234.56);
      // A point groups thousands there, so "1.5" is no amount.
      expect(parseRegionalAmount('1.5'), isNull);
      expect(parseRegionalAmount('1,2,3'), isNull);
      expect(regionalFigure('2.5'), '2,5');
      expect(regionNumberFormat().format(1234.5), '1.234,5');
      const typed = TextEditingValue(text: '1,2');
      expect(
        RegionalAmountFormatter().formatEditUpdate(
          typed,
          const TextEditingValue(text: '1,2,3'),
        ),
        typed,
      );
    });
  }

  testWidgets('a German phone set to the US reads the region\'s point', (
    tester,
  ) async {
    useLocale(tester, const Locale('de', 'US'));
    expect(parseRegionalAmount('1.5'), 1.5);
    expect(parseRegionalAmount('1,234.5'), 1234.5);
    expect(parseRegionalAmount('1,5'), isNull);
    expect(regionalFigure('2.5'), '2.5');
  });

  // Unchanged: a language intl knows in that region, a language written in
  // its own digits, a region writing the same decimal as the language, and a
  // locale without a region.
  for (final (locale, figure, grouped) in const [
    (Locale('en', 'US'), '2.5', '1,234.5'),
    (Locale('de', 'DE'), '2,5', '1.234,5'),
    (Locale('fr', 'FR'), '2,5', '1 234,5'),
    (Locale('de', 'CH'), '2.5', "1'234.5"),
    (Locale('fr', 'CH'), '2,5', '1 234,5'),
    (Locale('en', 'CH'), '2.5', '1,234.5'),
    (Locale('pt', 'AO'), '2,5', '1.234,5'),
    (Locale('fa', 'IR'), '2٫5', '1٬234٫5'),
    (Locale('ar', 'EG'), '2٫5', '1٬234٫5'),
    (Locale('en', 'IN'), '2.5', '1,234.5'),
    (Locale('de'), '2,5', '1.234,5'),
    (Locale('en'), '2.5', '1,234.5'),
  ]) {
    testWidgets('$locale keeps its own separators', (tester) async {
      useLocale(tester, locale);
      expect(regionalFigure('2.5'), figure);
      expect(parseRegionalAmount(grouped), 1234.5);
    });
  }

  test('every region names an intl locale written in Latin digits', () {
    expect(regionNumberLocales.length, greaterThan(250));
    for (final MapEntry(key: region, value: locale)
        in regionNumberLocales.entries) {
      expect(region, matches(RegExp(r'^[A-Z]{2}$')));
      expect(NumberFormat.localeExists(locale), isTrue, reason: region);
      expect(
        NumberFormat.decimalPattern(locale).symbols.ZERO_DIGIT,
        '0',
        reason: region,
      );
    }
    expect(regionNumberLocales['DE'], 'de');
    expect(regionNumberLocales['NL'], 'de');
    expect(regionNumberLocales['US'], 'en');
  });
}
