import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import 'region_number_locales.dart';

/// The intl locale whose separators Convert reads and writes: the device's
/// locale as intl knows it (its language in its region, else its language,
/// else English), unless the region the device reports writes another
/// decimal separator. Then it is the region's, since the decimal keyboard
/// types the region's: an English or Chinese phone set to Germany types ",",
/// though intl has no en_DE or zh_DE (CHK-23 step 1). A language intl knows
/// in that very region (fr_CH), or one written in its own digits (fa_IR),
/// keeps its own.
String _regionLocale(Locale locale) {
  final country = locale.countryCode;
  final name = country == null
      ? locale.languageCode
      : '${locale.languageCode}_$country';
  final own =
      Intl.verifiedLocale(
        name,
        NumberFormat.localeExists,
        onFailure: (_) => 'en',
      ) ??
      'en';
  final region = country == null ? null : regionNumberLocales[country];
  if (own == name || region == null) return own;
  final symbols = NumberFormat.decimalPattern(own).symbols;
  if (symbols.ZERO_DIGIT != '0' ||
      symbols.DECIMAL_SEP ==
          NumberFormat.decimalPattern(region).symbols.DECIMAL_SEP) {
    return own;
  }
  return region;
}

NumberFormat _regionFormat() => NumberFormat.decimalPattern(
  _regionLocale(WidgetsBinding.instance.platformDispatcher.locale),
);

// Rate labels retain their existing Latin digits and thousands grouping;
// only the owner's chosen regional decimal separator changes.
NumberFormat regionNumberFormat() {
  final regional = _regionFormat();
  return NumberFormat.decimalPattern(
    regional.symbols.DECIMAL_SEP == ',' ? 'de' : 'en',
  );
}

String regionalFigure(String figure) =>
    figure.replaceAll('.', _regionFormat().symbols.DECIMAL_SEP);

double? parseRegionalAmount(String input) {
  final format = _regionFormat();
  final text = input.trim();
  if (text.isEmpty) return null;
  final decimal = format.symbols.DECIMAL_SEP;
  final group = format.symbols.GROUP_SEP;
  final parts = text.split(decimal);
  if (parts.length > 2) return null;
  if (parts.length == 2 && parts.last.contains(group)) return null;
  final integer = parts.first.replaceFirst(RegExp(r'^-'), '');
  if (integer.contains(group)) {
    final groups = integer.split(group);
    if (groups.first.isEmpty ||
        groups.first.length > 3 ||
        groups.skip(1).any((g) => g.length != 3)) {
      return null;
    }
  }
  return double.tryParse(text.replaceAll(group, '').replaceAll(decimal, '.'));
}

class RegionalAmountFormatter extends TextInputFormatter {
  RegionalAmountFormatter({this.signed = false});
  final bool signed;

  /// An exponent straight after a digit, as in a copied "9.4607e+15 m", or
  /// one still being typed at the end ("1e-").
  static final _exponent = RegExp(r'(?<=[0-9])[eE](?:[+-]?[0-9]+|[+-]?$)');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final decimal = _regionFormat().symbols.DECIMAL_SEP;
    // Characters the field can't read are filtered out, so a pasted "$49.99"
    // or "1 234,56" keeps every digit and a stray key cuts nothing (REG-301).
    // The exponent stays whole; what follows it (a unit) goes.
    final allowed = RegExp(
      '[0-9.,${RegExp.escape(decimal)}${signed ? r'\-' : ''}]',
    );
    final text = newValue.text;
    final exponent = _exponent.firstMatch(text);
    final start = exponent?.start ?? text.length;
    final end = exponent?.end ?? text.length;
    final kept = StringBuffer();
    // How many kept characters precede each offset, to move the selection.
    final keptBefore = <int>[];
    for (var i = 0; i < text.length; i++) {
      keptBefore.add(kept.length);
      if (i < start ? allowed.hasMatch(text[i]) : i < end) kept.write(text[i]);
    }
    keptBefore.add(kept.length);
    int map(int offset) => keptBefore[offset.clamp(0, text.length)];
    final number = kept.toString();
    final selection = newValue.selection;
    final composing = newValue.composing;
    final composingStart = composing.isValid ? map(composing.start) : 0;
    final composingEnd = composing.isValid ? map(composing.end) : 0;
    final filtered = TextEditingValue(
      text: number,
      selection: selection.isValid
          ? selection.copyWith(
              baseOffset: map(selection.baseOffset),
              extentOffset: map(selection.extentOffset),
            )
          : selection,
      composing: composingStart < composingEnd
          ? TextRange(start: composingStart, end: composingEnd)
          : TextRange.empty,
    );
    if (filtered.text.split(decimal).length > 2) {
      return oldValue;
    }
    return filtered;
  }
}
