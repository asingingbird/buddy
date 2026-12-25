// Dart adaptation of misakid 0.1.0 lib/src/languages/en/number_speller.dart
// (Apache-2.0), misakid's clean-room reproduction of the num2words 0.5.14
// output that hexgrad/misaki/misaki/en.py at
// fba1236595f2d2bf21d414ba6e57d25256afada3 (Misaki 0.9.4, Apache-2.0)
// consumes. No num2words code is used.
//
// Modifications: never throws; the scale table stops at decillion, and larger
// magnitudes, negative ordinals and non-finite decimals fall back to
// digit-by-digit words.

/// English number words in the shape Misaki's number rules expect.
final class NumberSpeller {
  const NumberSpeller();

  /// Spells a cardinal integer (`and` included, as num2words does).
  List<String> cardinal(BigInt value) {
    if (value == BigInt.zero) {
      return <String>['zero'];
    }
    final result = <String>[];
    var remaining = value;
    if (remaining.isNegative) {
      result.add('minus');
      remaining = -remaining;
    }
    final groups = <int>[];
    final thousand = BigInt.from(1000);
    while (remaining > BigInt.zero) {
      groups.add((remaining % thousand).toInt());
      remaining ~/= thousand;
    }
    if (groups.length > _scaleNames.length) {
      return digits(value.abs().toString());
    }
    final nonzero = <int>[
      for (var index = groups.length - 1; index >= 0; index--)
        if (groups[index] != 0) index,
    ];
    for (var position = 0; position < nonzero.length; position++) {
      final index = nonzero[position];
      final group = groups[index];
      final isFinal = position + 1 == nonzero.length;
      if (isFinal && index == 0 && group < 100 && position > 0) {
        result.add('and');
      }
      result.addAll(_underThousand(group));
      if (index > 0) {
        result.add(_scaleNames[index]);
      }
    }
    return result;
  }

  /// Spells an ordinal integer.
  List<String> ordinal(BigInt value) {
    if (value.isNegative) {
      return cardinal(value);
    }
    final words = cardinal(value);
    words[words.length - 1] = _ordinalWord(words.last);
    return words;
  }

  /// Spells a four-digit year (`nineteen oh five`, `twenty twenty six`).
  List<String> year(BigInt value) {
    if (value.isNegative ||
        value < BigInt.from(100) ||
        value > BigInt.from(9999)) {
      return cardinal(value);
    }
    final number = value.toInt();
    final high = number ~/ 100;
    final low = number % 100;
    if (low == 0) {
      if (number % 1000 == 0) {
        return cardinal(value);
      }
      return <String>[...cardinal(BigInt.from(high)), 'hundred'];
    }
    if (high % 10 == 0 && low < 10) {
      return cardinal(value);
    }
    return <String>[
      ...cardinal(BigInt.from(high)),
      if (low < 10) 'oh',
      ...cardinal(BigInt.from(low)),
    ];
  }

  /// Spells a decimal: its whole part as a number, then "point" and each
  /// digit written after the point, so "3.10" is not read as "3.1" nor
  /// "3.0" as "3" (SPEECH-45 line 2). num2words reads the parsed float,
  /// which drops those zeros; anything but digits around one point is still
  /// read that way. A sign is left to the caller, as before.
  List<String> decimal(String source) {
    final written = _writtenDecimal.firstMatch(source);
    if (written != null) {
      return <String>[
        ...cardinal(BigInt.parse(written[1]!)),
        'point',
        ...digits(written[2]!),
      ];
    }
    final value = double.tryParse(source);
    if (value == null || !value.isFinite) {
      return digits(source);
    }
    final absolute = value.abs();
    final integer = absolute.truncate();
    if (absolute == integer.toDouble()) {
      return cardinal(BigInt.from(integer));
    }
    final precision = _decimalPrecision(absolute.toString());
    if (precision == 0) {
      return cardinal(BigInt.from(integer));
    }
    var factor = 1.0;
    for (var index = 0; index < precision; index++) {
      factor *= 10;
    }
    final scaled = (absolute - integer) * factor;
    final nearest = scaled.round();
    // num2words floors the binary-float remainder after snapping values within
    // 0.01 of an integer (0.29 must not become "two eight").
    final fraction = (nearest - scaled).abs() < 0.01 ? nearest : scaled.floor();
    final fractionDigits = fraction.toString().padLeft(precision, '0');
    return <String>[
      ...cardinal(BigInt.from(integer)),
      'point',
      for (final unit in fractionDigits.codeUnits) _smallNumbers[unit - 0x30],
    ];
  }

  /// One word per ASCII digit of [source]; other characters are skipped.
  List<String> digits(String source) => <String>[
    for (final unit in source.codeUnits)
      if (unit >= 0x30 && unit <= 0x39) _smallNumbers[unit - 0x30],
  ];
}

/// A decimal as written: an optional sign, the whole part's digits, a point
/// and the digits after it.
final _writtenDecimal = RegExp(r'^[-+]?(\d+)\.(\d+)$');

List<String> _underThousand(int value) {
  final result = <String>[];
  var remaining = value;
  if (remaining >= 100) {
    result
      ..add(_smallNumbers[remaining ~/ 100])
      ..add('hundred');
    remaining %= 100;
    if (remaining != 0) {
      result.add('and');
    }
  }
  if (remaining >= 20) {
    result.add(_tens[remaining ~/ 10]);
    remaining %= 10;
  }
  if (remaining != 0) {
    result.add(_smallNumbers[remaining]);
  }
  return result;
}

String _ordinalWord(String word) =>
    _irregularOrdinals[word] ??
    (word.endsWith('y')
        ? '${word.substring(0, word.length - 1)}ieth'
        : '${word}th');

int _decimalPrecision(String representation) {
  final exponentIndex = representation.indexOf(RegExp('[eE]'));
  final mantissa = exponentIndex < 0
      ? representation
      : representation.substring(0, exponentIndex);
  final exponent = exponentIndex < 0
      ? 0
      : int.parse(representation.substring(exponentIndex + 1));
  final decimalIndex = mantissa.indexOf('.');
  final mantissaDigits = decimalIndex < 0
      ? 0
      : mantissa.length - decimalIndex - 1;
  final precision = mantissaDigits - exponent;
  return precision < 0 ? 0 : precision;
}

const List<String> _smallNumbers = <String>[
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'ten',
  'eleven',
  'twelve',
  'thirteen',
  'fourteen',
  'fifteen',
  'sixteen',
  'seventeen',
  'eighteen',
  'nineteen',
];

const List<String> _tens = <String>[
  '',
  '',
  'twenty',
  'thirty',
  'forty',
  'fifty',
  'sixty',
  'seventy',
  'eighty',
  'ninety',
];

const Map<String, String> _irregularOrdinals = <String, String>{
  'zero': 'zeroth',
  'one': 'first',
  'two': 'second',
  'three': 'third',
  'four': 'fourth',
  'five': 'fifth',
  'eight': 'eighth',
  'nine': 'ninth',
  'twelve': 'twelfth',
};

// Index is the power-of-1000 group. Larger magnitudes are read digit by digit.
const List<String> _scaleNames = <String>[
  '',
  'thousand',
  'million',
  'billion',
  'trillion',
  'quadrillion',
  'quintillion',
  'sextillion',
  'septillion',
  'octillion',
  'nonillion',
  'decillion',
];
