// Dart adaptation of `Lexicon` (special cases, `lookup`, `get_word`,
// `is_known`, `stem_s`, `stem_ed`, `stem_ing`, `get_NNP`, `get_number`,
// `append_currency`, `is_number`) in hexgrad/misaki/misaki/en.py at
// fba1236595f2d2bf21d414ba6e57d25256afada3 (Misaki 0.9.4, Apache-2.0), via
// misakid 0.1.0 lib/src/languages/en/pinned_lexicon.dart (Apache-2.0).
//
// Modifications: American English only (misaki's British lexicon and suffix
// rules are dropped); one flat Kokoro pack lexicon (gold and silver already
// merged, contextual entries reduced to their default) instead of embedded
// tables; no tagger, so the tags the special cases test come from Buddy's
// heuristics and the tag-only branches (`by` as an adverb, contextual
// variants, number flags) are gone; `used` before `to` derives its past form
// from the pack entry; a missing number word is spelled out instead of
// throwing; one-digit cents mean tens of cents ($3.5 is fifty cents); -ied
// and doubled-consonant -ed stems (verified, chatted), clock times (3:30,
// 3:05, 3:00), contractions the pack lacks (would've, that'll), compounds
// of pack words for otherwise unknown words (Riverpod) and yen and rupee
// amounts are Buddy additions.

import 'context.dart';
import 'inflection.dart';
import 'number_speller.dart';
import 'pack_lexicon.dart';
import 'stress.dart';

/// Reports a word that had to be spelled because the pack lacked it.
typedef SpelledSink = void Function(String word);

/// Misaki's word lookup rules over one [PackLexicon].
final class LexiconRules {
  LexiconRules(this._lexicon);

  final PackLexicon _lexicon;

  /// Whether the pack has the exact (lowercase) [key].
  bool hasKey(String key) => _lexicon.containsKey(key);

  /// Phonemes for one token, or `null` when no rule knows it.
  ///
  /// [alias] replaces the text for lookup (`2` read as `to`); [currency] is a
  /// preceding `$`, `£` or `€`; [isHead] is false for every subtoken after
  /// the first of a word group, which changes how bare digits are read.
  String? lookup(
    String text, {
    required G2pContext context,
    required SpelledSink onSpelled,
    String? tag,
    String? alias,
    String? currency,
    bool isHead = true,
  }) {
    final word = alias ?? text;
    final lower = word.toLowerCase();
    final num? capitalStress = word == lower
        ? null
        : (word == word.toUpperCase() ? 2 : 0.5);
    final lexical = _getWord(word, tag, capitalStress, context);
    if (lexical != null) {
      return _appendCurrency(lexical, currency);
    }
    final time = _getTime(word, onSpelled);
    if (time != null) {
      return time;
    }
    if (_isNumber(word, isHead)) {
      return _getNumber(
        word,
        currency: currency,
        isHead: isHead,
        onSpelled: onSpelled,
      );
    }
    return null;
  }

  /// Buddy's reading of an unknown word with an apostrophe: the part before
  /// the last apostrophe plus the pack's clitic entry (`'ll`, `'d`, `'s`), or
  /// the full word for `'ve`/`'re`, which the pack lacks.
  String? lookupContraction(
    String word, {
    required G2pContext context,
    required SpelledSink onSpelled,
  }) {
    final split = word.lastIndexOf("'");
    if (split <= 0 || split == word.length - 1) {
      return null;
    }
    final head = lookup(
      word.substring(0, split),
      context: context,
      onSpelled: onSpelled,
    );
    if (head == null) {
      return null;
    }
    final clitic = word.substring(split).toLowerCase();
    final attached = _lexicon[clitic];
    if (attached != null) {
      return '$head$attached';
    }
    final expansion = _cliticExpansions[clitic.substring(1)];
    final expanded = expansion == null ? null : _lexicon[expansion];
    return expanded == null ? null : '$head $expanded';
  }

  /// Buddy's reading of an otherwise unknown word as a compound of two or
  /// three pack words (Riverpod -> river + pod), as `(text, phonemes)` parts,
  /// or `null` when no split qualifies. A plural or possessive of a compound
  /// (plugins, Deepgram's) inflects its last part.
  ///
  /// Fewest parts win, then the longest first part, except that a first part
  /// ending in a plural `s` gives it to the next part when that split also
  /// works (pub + spec, not pubs + pec). Parts are pack words of at least
  /// three letters (four in a three-part split, where short pack entries are
  /// mostly fragments: fin + ali + zer) or a common two-letter word (in, on,
  /// up); a part the pack only reads as letter names (ai, pdf) is rejected,
  /// so a split never spells.
  List<(String, String)>? compoundParts(String word) {
    final lower = word.toLowerCase();
    final whole = _split(lower);
    if (whole != null) {
      return whole;
    }
    final suffix = lower.endsWith("'s")
        ? "'s"
        : (lower.endsWith('s') && !lower.endsWith('ss') ? 's' : null);
    if (suffix == null) {
      return null;
    }
    final parts = _split(lower.substring(0, lower.length - suffix.length));
    if (parts == null) {
      return null;
    }
    final (text, phonemes) = parts.last;
    final inflected = appendS(phonemes);
    if (inflected == null) {
      return null;
    }
    parts[parts.length - 1] = ('$text$suffix', inflected);
    return parts;
  }

  List<(String, String)>? _split(String lower) {
    final length = lower.length;
    if (length < 4 || length > _maxCompoundLength || !_isAsciiLetters(lower)) {
      return null;
    }
    final parts = <int, String?>{};
    String? part(int start, int end) => parts.putIfAbsent(
      start * (_maxCompoundLength + 1) + end,
      () => _compoundPart(lower.substring(start, end)),
    );
    bool splitsAt(int cut) => part(0, cut) != null && part(cut, length) != null;
    (String, String) entry(int start, int end) =>
        (lower.substring(start, end), part(start, end)!);

    for (var cut = length - 2; cut >= 2; cut--) {
      if (!splitsAt(cut)) {
        continue;
      }
      if (lower.codeUnitAt(cut - 1) == 0x73 && cut > 2 && splitsAt(cut - 1)) {
        cut--;
      }
      return <(String, String)>[entry(0, cut), entry(cut, length)];
    }
    String? longPart(int start, int end) =>
        end - start == 3 ? null : part(start, end);
    for (var first = length - 4; first >= 2; first--) {
      if (longPart(0, first) == null) {
        continue;
      }
      for (var second = length - 2; second >= first + 2; second--) {
        if (longPart(first, second) != null &&
            longPart(second, length) != null) {
          return <(String, String)>[
            entry(0, first),
            entry(first, second),
            entry(second, length),
          ];
        }
      }
    }
    return null;
  }

  String? _compoundPart(String part) {
    if (part.length == 2 && !_twoLetterWords.contains(part)) {
      return null;
    }
    if (!_lexicon.containsKey(part)) {
      return null;
    }
    final phonemes = _lexicon[part]!;
    final letters = _getNnp(part);
    if (letters != null && _unstressed(letters) == _unstressed(phonemes)) {
      return null;
    }
    return phonemes;
  }

  /// Letter-by-letter reading of [word] (Buddy's last resort): letters the
  /// pack has no name for are skipped, so the result may be empty.
  String spellLetters(String word) => _letters(word, skipUnknown: true) ?? '';

  String? _getNnp(String word) => _letters(word, skipUnknown: false);

  String? _letters(String word, {required bool skipUnknown}) {
    final buffer = StringBuffer();
    for (final rune in word.runes) {
      if (!_isLetter(rune)) {
        continue;
      }
      final letter = _lexicon.entry(String.fromCharCode(rune).toUpperCase());
      if (letter == null) {
        if (skipUnknown) {
          continue;
        }
        return null;
      }
      buffer.write(letter);
    }
    final result = applyStress(buffer.toString(), 0);
    if (result.isEmpty) {
      return skipUnknown ? '' : null;
    }
    final last = result.lastIndexOf(secondaryStress);
    if (last < 0) {
      return result;
    }
    return '${result.substring(0, last)}$primaryStress'
        '${result.substring(last + 1)}';
  }

  String? _getSpecialCase(
    String word,
    String? tag,
    num? stress,
    G2pContext context,
  ) {
    if (tag == 'ADD' && _additionalSymbols.containsKey(word)) {
      return _lookupRaw(_additionalSymbols[word]!, null, -0.5);
    }
    final symbol = _symbols[word];
    if (symbol != null) {
      return _lookupRaw(symbol, null, null);
    }
    if (_isDottedInitialism(word)) {
      return _getNnp(word);
    }
    if (word == 'a' || word == 'A') {
      return tag == 'DT' ? 'ɐ' : 'ˈA';
    }
    if (word == 'am' || word == 'Am' || word == 'AM') {
      if (tag?.startsWith('NN') ?? false) {
        return _getNnp(word);
      }
      if (context.futureVowel == null || word != 'am' || (stress ?? 0) > 0) {
        return _lexicon['am'] ?? 'ɐm';
      }
      return 'ɐm';
    }
    if (word == 'an' || word == 'An' || word == 'AN') {
      if (word == 'AN' && (tag?.startsWith('NN') ?? false)) {
        return _getNnp(word);
      }
      return 'ɐn';
    }
    if (word == 'I' && tag == 'PRP') {
      return 'ˌI';
    }
    if (word == 'to' ||
        word == 'To' ||
        (word == 'TO' && (tag == 'TO' || tag == 'IN'))) {
      return switch (context.futureVowel) {
        null => _lexicon['to'] ?? 'tə',
        false => 'tə',
        true => 'tʊ',
      };
    }
    if (word == 'in' || word == 'In' || (word == 'IN' && tag != 'NNP')) {
      final prefix = context.futureVowel == null || tag != 'IN'
          ? primaryStress
          : '';
      return '$prefixɪn';
    }
    if (word == 'the' || word == 'The' || (word == 'THE' && tag == 'DT')) {
      return context.futureVowel == true ? 'ði' : 'ðə';
    }
    if (tag == 'IN' && _isVersus(word)) {
      return _lookupRaw('versus', null, null);
    }
    if (word == 'used' || word == 'Used' || word == 'USED') {
      final used = _lexicon['used'];
      if (used != null &&
          (tag == 'VBD' || tag == 'JJ') &&
          context.futureTo &&
          used.endsWith('zd')) {
        return '${used.substring(0, used.length - 2)}st';
      }
      return used;
    }
    return null;
  }

  String? _lookupRaw(String source, String? tag, num? stress) {
    var word = source;
    var isNnp = false;
    if (word == word.toUpperCase() && !_lexicon.hasEntry(word)) {
      word = word.toLowerCase();
      isNnp = tag == 'NNP';
    }
    final phonemes = _lexicon.entry(word);
    if (phonemes == null || (isNnp && !phonemes.contains(primaryStress))) {
      final nnp = _getNnp(word);
      if (nnp != null) {
        return nnp;
      }
    }
    return phonemes == null ? null : applyStress(phonemes, stress);
  }

  String? _getWord(
    String source,
    String? tag,
    num? stress,
    G2pContext context,
  ) {
    final special = _getSpecialCase(source, tag, stress, context);
    if (special != null) {
      return special;
    }
    var word = source;
    final lower = word.toLowerCase();
    if (word.length > 1 &&
        _isAlphabetic(word.replaceAll("'", '')) &&
        word != lower &&
        (tag != 'NNP' || word.length > 7) &&
        !_lexicon.hasEntry(word) &&
        (word == word.toUpperCase() ||
            word.substring(1) == word.substring(1).toLowerCase()) &&
        (_lexicon.hasEntry(lower) ||
            _stemS(lower, tag, stress) != null ||
            _stemEd(lower, tag, stress) != null ||
            _stemIng(lower, tag, stress) != null)) {
      word = lower;
    }
    if (_isKnown(word)) {
      return _lookupRaw(word, tag, stress);
    }
    if (word.endsWith("s'")) {
      final possessive = "${word.substring(0, word.length - 2)}'s";
      if (_isKnown(possessive)) {
        return _lookupRaw(possessive, tag, stress);
      }
    }
    if (word.endsWith("'") && word.length > 1) {
      // Misaki only retries a known stem; Buddy also lets the stem inflect
      // (`workflows'`).
      return _getWord(word.substring(0, word.length - 1), tag, stress, context);
    }
    return _stemS(word, tag, stress) ??
        _stemEd(word, tag, stress) ??
        _stemIng(word, tag, stress ?? 0.5);
  }

  bool _isKnown(String word) {
    if (_lexicon.hasEntry(word) || _symbols.containsKey(word)) {
      return true;
    }
    if (!_isAsciiLetters(word)) {
      return false;
    }
    if (word.length == 1) {
      return true;
    }
    if (word == word.toUpperCase() && _lexicon.hasEntry(word.toLowerCase())) {
      return true;
    }
    final tail = word.substring(1);
    return tail == tail.toUpperCase();
  }

  String? _stemS(String word, String? tag, num? stress) {
    if (word.length < 3 || !word.endsWith('s')) {
      return null;
    }
    String? stem;
    if (!word.endsWith('ss') && _isKnown(word.substring(0, word.length - 1))) {
      stem = word.substring(0, word.length - 1);
    } else if ((word.endsWith("'s") ||
            (word.length > 4 &&
                word.endsWith('es') &&
                !word.endsWith('ies'))) &&
        _isKnown(word.substring(0, word.length - 2))) {
      stem = word.substring(0, word.length - 2);
    } else if (word.length > 4 && word.endsWith('ies')) {
      final candidate = '${word.substring(0, word.length - 3)}y';
      if (_isKnown(candidate)) {
        stem = candidate;
      }
    }
    if (stem == null) {
      return null;
    }
    return appendS(_lookupRaw(stem, tag, stress));
  }

  String? _stemEd(String word, String? tag, num? stress) {
    if (word.length < 4 || !word.endsWith('d')) {
      return null;
    }
    String? stem;
    if (!word.endsWith('dd') && _isKnown(word.substring(0, word.length - 1))) {
      stem = word.substring(0, word.length - 1);
    } else if (word.length > 4 &&
        word.endsWith('ed') &&
        !word.endsWith('eed') &&
        _isKnown(word.substring(0, word.length - 2))) {
      stem = word.substring(0, word.length - 2);
    } else if (word.length > 4 && word.endsWith('ied')) {
      // Buddy: verified -> verify (misaki relied on eSpeak for these).
      final candidate = '${word.substring(0, word.length - 3)}y';
      if (_isKnown(candidate)) {
        stem = candidate;
      }
    } else if (word.length > 5 &&
        _doubledEd.hasMatch(word) &&
        _isKnown(word.substring(0, word.length - 3))) {
      // Buddy: chatted -> chat, as misaki's -ing rule does for chatting.
      stem = word.substring(0, word.length - 3);
    }
    if (stem == null) {
      return null;
    }
    return appendEd(_lookupRaw(stem, tag, stress));
  }

  String? _stemIng(String word, String? tag, num? stress) {
    if (word.length < 5 || !word.endsWith('ing')) {
      return null;
    }
    String? stem;
    if (word.length > 5 && _isKnown(word.substring(0, word.length - 3))) {
      stem = word.substring(0, word.length - 3);
    } else {
      final withE = '${word.substring(0, word.length - 3)}e';
      if (_isKnown(withE)) {
        stem = withE;
      } else if (word.length > 5 &&
          _doubledIng.hasMatch(word) &&
          _isKnown(word.substring(0, word.length - 4))) {
        stem = word.substring(0, word.length - 4);
      }
    }
    if (stem == null) {
      return null;
    }
    return appendIng(_lookupRaw(stem, tag, stress));
  }

  String? _getNumber(
    String source, {
    required String? currency,
    required bool isHead,
    required SpelledSink onSpelled,
  }) {
    var word = source;
    final suffix = _numberSuffix.firstMatch(word)?.group(0);
    if (suffix != null) {
      word = word.substring(0, word.length - suffix.length);
    }
    final parts = <String>[];
    if (word.startsWith('-')) {
      parts.add(_required('minus', null, onSpelled));
      word = word.substring(1);
    }

    void extendWords(List<String> words) {
      for (final item in words) {
        if (item != 'and') {
          parts.add(_required(item, item == 'point' ? -2 : null, onSpelled));
        }
      }
    }

    void extendInteger(String digits) =>
        extendWords(_speller.cardinal(_integer(digits)));

    void extendDigits(String digits) {
      for (final unit in digits.codeUnits) {
        extendInteger(String.fromCharCode(unit));
      }
    }

    if (_isAsciiDigits(word) && _ordinals.contains(suffix)) {
      extendWords(_speller.ordinal(_integer(word)));
    } else if (parts.isEmpty &&
        word.length == 4 &&
        !_currencies.containsKey(currency) &&
        _isAsciiDigits(word)) {
      extendWords(_speller.year(_integer(word)));
    } else if (!isHead && !word.contains('.')) {
      final number = word.replaceAll(',', '');
      if (number.startsWith('0') || number.length > 3) {
        extendDigits(number);
      } else if (number.length == 3 && !number.endsWith('00')) {
        extendInteger(number[0]);
        if (number[1] == '0') {
          parts.add(_required('O', -2, onSpelled));
          extendInteger(number[2]);
        } else {
          extendInteger(number.substring(1));
        }
      } else {
        extendInteger(number);
      }
    } else if (_count(word, '.') > 1 || !isHead) {
      for (final number in word.replaceAll(',', '').split('.')) {
        if (number.isEmpty) {
          continue;
        }
        if (number.startsWith('0') ||
            (number.length != 2 &&
                number.substring(1).codeUnits.any((unit) => unit != 0x30))) {
          extendDigits(number);
        } else {
          extendInteger(number);
        }
      }
    } else if (_currencies.containsKey(currency) &&
        _isCurrencyNumber(word) &&
        _currencies[currency]!.length == 1) {
      // Yen has no minor unit in use: ¥151.50 reads as 151.50 yen.
      final number = word.replaceAll(',', '');
      extendWords(
        number.contains('.')
            ? (number.startsWith('.')
                  ? <String>['point', ..._speller.digits(number.substring(1))]
                  : _speller.decimal(number))
            : _speller.cardinal(_integer(number)),
      );
      parts.add(_required(_currencies[currency]!.single, null, onSpelled));
    } else if (_currencies.containsKey(currency) && _isCurrencyNumber(word)) {
      final units = _currencies[currency]!;
      final numbers = word.replaceAll(',', '').split('.');
      if (numbers.length == 2 && numbers[1].length == 1) {
        numbers[1] = '${numbers[1]}0';
      }
      var pairs = <(BigInt, String)>[
        for (
          var index = 0;
          index < numbers.length && index < units.length;
          index++
        )
          (
            numbers[index].isEmpty ? BigInt.zero : _integer(numbers[index]),
            units[index],
          ),
      ];
      if (pairs.length > 1) {
        if (pairs[1].$1 == BigInt.zero) {
          pairs = pairs.sublist(0, 1);
        } else if (pairs[0].$1 == BigInt.zero) {
          pairs = pairs.sublist(1);
        }
      }
      for (var index = 0; index < pairs.length; index++) {
        final (number, unit) = pairs[index];
        if (index > 0) {
          parts.add(_required('and', null, onSpelled));
        }
        extendWords(_speller.cardinal(number));
        if (number.abs() != BigInt.one && !_invariantUnits.contains(unit)) {
          parts.add(
            _stemS('${unit}s', null, null) ??
                _required('${unit}s', null, onSpelled),
          );
        } else {
          parts.add(_required(unit, null, onSpelled));
        }
      }
    } else {
      List<String> words;
      if (_isAsciiDigits(word)) {
        words = _speller.cardinal(_integer(word));
      } else if (!word.contains('.')) {
        final integer = _integer(word.replaceAll(',', ''));
        words = _ordinals.contains(suffix)
            ? _speller.ordinal(integer)
            : _speller.cardinal(integer);
      } else {
        final normalized = word.replaceAll(',', '');
        words = normalized.startsWith('.')
            ? <String>['point', ..._speller.digits(normalized.substring(1))]
            : _speller.decimal(normalized);
      }
      extendWords(words);
    }

    final phonemes = parts.where((part) => part.isNotEmpty).join(' ');
    if (phonemes.isEmpty) {
      return null;
    }
    return switch (suffix) {
      's' || "'s" => appendS(phonemes),
      'ed' || "'d" => appendEd(phonemes),
      'ing' => appendIng(phonemes),
      _ => phonemes,
    };
  }

  /// Buddy's clock reading: 3:30 "three thirty", 3:05 "three oh five",
  /// 3:00 "three o'clock", 15:00 "fifteen hundred".
  String? _getTime(String word, SpelledSink onSpelled) {
    final match = _timePattern.firstMatch(word);
    if (match == null) {
      return null;
    }
    final parts = <String>[];
    void addWords(List<String> words) {
      for (final item in words) {
        if (item != 'and') {
          parts.add(_required(item, null, onSpelled));
        }
      }
    }

    void addTwoDigits(String digits) {
      if (digits[0] != '0') {
        addWords(_speller.cardinal(_integer(digits)));
        return;
      }
      parts.add(_required('O', -2, onSpelled));
      if (digits[1] == '0') {
        parts.add(_required('O', -2, onSpelled));
      } else {
        addWords(_speller.cardinal(_integer(digits[1])));
      }
    }

    final hour = int.parse(match.group(1)!);
    addWords(_speller.cardinal(BigInt.from(hour)));
    final minutes = match.group(2)!;
    final seconds = match.group(3);
    if (minutes == '00' && seconds == null) {
      parts.add(
        _required(
          hour >= 1 && hour <= 12 ? "o'clock" : 'hundred',
          null,
          onSpelled,
        ),
      );
    } else {
      addTwoDigits(minutes);
      if (seconds != null) {
        addTwoDigits(seconds);
      }
    }
    return parts.where((part) => part.isNotEmpty).join(' ');
  }

  String _appendCurrency(String phonemes, String? currency) {
    final units = _currencies[currency];
    if (units == null) {
      return phonemes;
    }
    final unit = units.first;
    final plural = _invariantUnits.contains(unit)
        ? _lookupRaw(unit, null, null)
        : _stemS('${unit}s', null, null);
    return plural == null ? phonemes : '$phonemes $plural';
  }

  /// A number or clock word; spelled (and reported) if the pack lacks it.
  String _required(String word, num? stress, SpelledSink onSpelled) {
    if (!_lexicon.hasEntry(word)) {
      onSpelled(word);
    }
    return _lookupRaw(word, null, stress) ?? '';
  }
}

const NumberSpeller _speller = NumberSpeller();

BigInt _integer(String digits) => BigInt.tryParse(digits) ?? BigInt.zero;

bool _isDottedInitialism(String word) {
  final stripped = word
      .replaceFirst(RegExp(r'^\.+'), '')
      .replaceFirst(RegExp(r'\.+$'), '');
  if (!stripped.contains('.') || !_isAlphabetic(word.replaceAll('.', ''))) {
    return false;
  }
  var longest = 0;
  for (final part in word.split('.')) {
    if (part.length > longest) {
      longest = part.length;
    }
  }
  return longest < 3;
}

bool _isVersus(String word) {
  final lower = word.toLowerCase();
  return lower == 'vs' || lower == 'vs.';
}

final RegExp _letterPattern = RegExp(r'^\p{L}$', unicode: true);

bool _isLetter(int rune) =>
    (rune >= 0x61 && rune <= 0x7a) ||
    (rune >= 0x41 && rune <= 0x5a) ||
    (rune > 0x7f && _letterPattern.hasMatch(String.fromCharCode(rune)));

bool _isAlphabetic(String word) =>
    word.isNotEmpty && word.runes.every(_isLetter);

bool _isAsciiLetters(String word) =>
    word.isNotEmpty &&
    word.codeUnits.every(
      (unit) =>
          (unit >= 0x61 && unit <= 0x7a) || (unit >= 0x41 && unit <= 0x5a),
    );

bool _isAsciiDigits(String value) =>
    value.isNotEmpty &&
    value.codeUnits.every((unit) => unit >= 0x30 && unit <= 0x39);

int _count(String value, String character) =>
    character.allMatches(value).length;

bool _isCurrencyNumber(String word) {
  if (!word.contains('.')) {
    return true;
  }
  if (_count(word, '.') > 1) {
    return false;
  }
  return word.split('.')[1].length < 3;
}

bool _isNumber(String source, bool isHead) {
  if (!source.codeUnits.any((unit) => unit >= 0x30 && unit <= 0x39)) {
    return false;
  }
  var word = source;
  for (final suffix in _numberSuffixes) {
    if (word.endsWith(suffix)) {
      word = word.substring(0, word.length - suffix.length);
      break;
    }
  }
  for (var index = 0; index < word.length; index++) {
    final unit = word.codeUnitAt(index);
    if ((unit >= 0x30 && unit <= 0x39) || unit == 0x2c || unit == 0x2e) {
      continue;
    }
    if (isHead && index == 0 && unit == 0x2d) {
      continue;
    }
    return false;
  }
  return true;
}

final RegExp _doubledIng = RegExp(r'([bcdgklmnprstvxz])\1ing$|cking$');
final RegExp _doubledEd = RegExp(r'([bcdgklmnprstvz])\1ed$');
final RegExp _numberSuffix = RegExp(r"[a-z']+$");
final RegExp _timePattern = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$');

const Set<String> _ordinals = <String>{'st', 'nd', 'rd', 'th'};
const List<String> _numberSuffixes = <String>[
  'ing',
  "'d",
  'ed',
  "'s",
  'st',
  'nd',
  'rd',
  'th',
  's',
];
const Map<String, String> _additionalSymbols = <String, String>{
  '.': 'dot',
  '/': 'slash',
};
const Map<String, String> _symbols = <String, String>{
  '%': 'percent',
  '&': 'and',
  '+': 'plus',
  '@': 'at',
};
const Map<String?, List<String>> _currencies = <String?, List<String>>{
  r'$': <String>['dollar', 'cent'],
  '£': <String>['pound', 'pence'],
  '€': <String>['euro', 'cent'],
  // Buddy additions.
  '¥': <String>['yen'],
  '₹': <String>['rupee', 'paise'],
};

/// Currency units whose plural is the same word (two yen, fifty pence).
const Set<String> _invariantUnits = <String>{'pence', 'paise', 'yen'};
const Map<String, String> _cliticExpansions = <String, String>{
  've': 'have',
  're': 'are',
  'll': 'will',
  'd': 'would',
  's': 'is',
  'm': 'am',
};

/// Longest word [LexiconRules.compoundParts] tries to split.
const int _maxCompoundLength = 32;

/// Two-letter words a compound may contain (inline, upload, setup).
const Set<String> _twoLetterWords = <String>{
  'am',
  'an',
  'as',
  'at',
  'be',
  'by',
  'do',
  'go',
  'he',
  'if',
  'in',
  'is',
  'it',
  'me',
  'my',
  'no',
  'of',
  'on',
  'or',
  'so',
  'to',
  'up',
  'us',
  'we',
};

String _unstressed(String phonemes) =>
    phonemes.replaceAll(primaryStress, '').replaceAll(secondaryStress, '');
