// Buddy's English tokenizer for Kokoro G2P (it replaces spaCy).
//
// [subtokenize] is a Dart adaptation of the `subtokenize` regex in
// hexgrad/misaki/misaki/en.py at fba1236595f2d2bf21d414ba6e57d25256afada3
// (Misaki 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/languages/en/subtokenizer.dart (Apache-2.0); the punctuation and
// currency handling follows misaki's `retokenize`.
//
// Modifications: runs on whole whitespace-delimited words of plain text
// (there are no spaCy tokens), so apostrophe words keep every letter
// (we'll, O'Neill); clock times (3:30) stay one number; an acronym run before
// a capitalised word is split (HTMLParser -> HTML Parser) unless it is a
// plural (APIs); only ASCII digits count as digits. Buddy additions: a dotted
// abbreviation stays one subtoken, and common ones the pack lacks are
// expanded (St., Nov., Inc, 6 ft); a number keeps its 's (1990's), a lone
// capital its sharp (C#) and a currency symbol its minus ($-5); yen and
// rupees are currencies; ligatures (ﬁ) are folded.

/// One piece of a word group; the resolver fills [phonemes].
final class G2pSub {
  G2pSub(this.text, {required this.isHead});

  final String text;

  /// False for every subtoken after the first of its word group.
  final bool isHead;

  /// Heuristic stand-in for the spaCy tag misaki's rules test.
  String? tag;

  /// `$`, `£` or `€` read after this number.
  String? currency;

  /// Replacement text for lookup (`2` between letters reads `to`).
  String? alias;

  String? phonemes;
  bool precededBySpace = false;
}

sealed class G2pItem {
  const G2pItem();
}

/// Kokoro punctuation: one of `, . ! ? ; : — … ( ) “ ”`.
final class G2pMark extends G2pItem {
  const G2pMark(this.mark);

  final String mark;
}

/// A run of subtokens with no whitespace between them.
final class G2pWord extends G2pItem {
  G2pWord(this.subs);

  final List<G2pSub> subs;

  /// A domain or e-mail address: `.` reads `dot`, parts are spaced.
  bool address = false;

  String phonemes = '';

  String get text => subs.map((sub) => sub.text).join();
}

/// Splits [text] into punctuation marks and word groups with heuristic tags.
///
/// [hasKey] answers whether a lowercase key exists in the pack lexicon (for
/// `'cause`-style words and abbreviations such as `dr.` and `etc.`).
List<G2pItem> tokenizeEnglish(
  String text, {
  required bool Function(String key) hasKey,
}) {
  final cps = _normalize(text);
  final n = cps.length;
  int at(int index) => index >= 0 && index < n ? cps[index] : -1;
  final items = <G2pItem>[];
  String? currency;
  var i = 0;
  while (i < n) {
    final c = cps[i];
    if (c == _space) {
      i++;
      continue;
    }
    if (_startsRun(cps, i, hasKey)) {
      var end = _runEnd(cps, i);
      final run = String.fromCharCodes(cps, i, end);
      var sentenceDot = false;
      // An abbreviation is one subtoken: split at its dot, it was taken for
      // a domain and read "vees dot" (vs.).
      var whole = false;
      String? alias;
      if (at(end) == _dot) {
        final lower = '${run.toLowerCase()}.';
        final initialism = _isDottedInitialism(lower);
        final expansion = initialism
            ? null
            : _dottedExpansion(run, items, cps, end + 1);
        final title = _titles.contains(lower) || (expansion?.title ?? false);
        final abbreviation =
            initialism ||
            expansion != null ||
            lower == 'vs.' ||
            (_abbreviations.contains(lower) &&
                hasKey(lower) &&
                (lower != 'no.' || _digitFollows(cps, end + 1)));
        if (abbreviation) {
          whole = !initialism;
          alias = expansion?.text;
          end++;
          sentenceDot =
              _onlySpacesFrom(cps, end) ||
              (!title && _capitalFollows(cps, end));
        }
      } else {
        alias = _undottedExpansion(run, items);
        whole = alias != null;
      }
      final text = String.fromCharCodes(cps, i, end);
      final subs = whole ? <String>[text] : subtokenize(text);
      if (subs.isNotEmpty) {
        final word = G2pWord(<G2pSub>[
          for (var index = 0; index < subs.length; index++)
            G2pSub(subs[index], isHead: index == 0),
        ]);
        word.subs.first.alias = alias;
        if (currency != null && _isBareNumber(word)) {
          word.subs.single.currency = currency;
        }
        items.add(word);
      }
      if (sentenceDot) {
        items.add(const G2pMark('.'));
      }
      currency = null;
      i = end;
      continue;
    }

    currency = null;
    if (c == _dot) {
      var end = i + 1;
      while (at(end) == _dot) {
        end++;
      }
      items.add(G2pMark(end - i >= 3 ? '…' : '.'));
      i = end;
      continue;
    }
    if (c == _hyphen) {
      var end = i + 1;
      while (at(end) == _hyphen) {
        end++;
      }
      final standalone =
          (i == 0 || at(i - 1) == _space) && (end == n || at(end) == _space);
      if (end - i >= 2 || standalone) {
        items.add(const G2pMark('—'));
      }
      i = end;
      continue;
    }
    final mark = _marks[c];
    if (mark != null) {
      items.add(G2pMark(mark));
    } else if (c == _quote) {
      final previous = at(i - 1);
      final opening =
          previous == -1 || previous == _space || _openers.contains(previous);
      items.add(G2pMark(opening ? '“' : '”'));
    } else if (_currencySymbols.contains(c)) {
      var next = i + 1;
      while (at(next) == _space) {
        next++;
      }
      final symbol = String.fromCharCode(c);
      if (_isDigit(at(next)) ||
          ((at(next) == _dot || at(next) == _hyphen) &&
              _isDigit(at(next + 1)))) {
        currency = symbol;
      } else if (items.isNotEmpty) {
        final last = items.last;
        if (last is G2pWord &&
            _isBareNumber(last) &&
            last.subs.single.currency == null) {
          last.subs.single.currency = symbol;
        }
      }
    } else if (_symbolWords.contains(c)) {
      items.add(
        G2pWord(<G2pSub>[G2pSub(String.fromCharCode(c), isHead: true)]),
      );
    }
    // Anything else (other symbols, stray apostrophes, underscores) is
    // dropped.
    i++;
  }
  _moveCurrencyToScaleWords(items);
  _tag(items);
  return items;
}

/// Port of misaki's subtokenizer for one word (see the file header).
List<String> subtokenize(String word) {
  final cps = word.runes.toList(growable: false);
  final result = <String>[];
  var position = 0;
  while (position < cps.length) {
    final end = _matchAt(cps, position);
    if (end == null) {
      position++;
      continue;
    }
    _addSplitCapitals(result, cps, position, end);
    position = end;
  }
  return result;
}

int? _matchAt(List<int> cps, int start) {
  // ^'+
  if (start == 0 && cps[0] == _apostrophe) {
    return _apostropheRunEnd(cps, start);
  }
  // \p{Lu}(?=\p{Lu}\p{Ll})
  if (start + 2 < cps.length &&
      _isUpper(cps[start]) &&
      _isUpper(cps[start + 1]) &&
      _isLower(cps[start + 2])) {
    return start + 1;
  }
  // (?:^-)?(?:\d?[,.]?\d)+ plus Buddy's h:mm(:ss)
  final numericEnd = _numericEnd(cps, start);
  if (numericEnd != null) {
    return numericEnd;
  }
  // [-_]+
  if (cps[start] == _hyphen || cps[start] == _underscore) {
    var end = start + 1;
    while (end < cps.length &&
        (cps[end] == _hyphen || cps[end] == _underscore)) {
      end++;
    }
    return end;
  }
  // '{2,}
  if (cps[start] == _apostrophe) {
    final end = _apostropheRunEnd(cps, start);
    if (end - start >= 2) {
      return end;
    }
  }
  // \p{L}*?(?:'\p{L})*?\p{Ll}(?=\p{Lu})
  final mixedCaseEnd = _mixedCaseBoundaryEnd(cps, start);
  if (mixedCaseEnd != null) {
    return mixedCaseEnd;
  }
  // \p{L}+(?:'\p{L}+)*
  if (_isLetter(cps[start])) {
    var end = start + 1;
    while (true) {
      while (end < cps.length && _isLetter(cps[end])) {
        end++;
      }
      if (end + 1 < cps.length &&
          cps[end] == _apostrophe &&
          _isLetter(cps[end + 1])) {
        end++;
        continue;
      }
      return end;
    }
  }
  // [^-_\p{L}'\d]
  final scalar = cps[start];
  if (scalar != _apostrophe && !_isDigit(scalar)) {
    return start + 1;
  }
  // '+$
  if (scalar == _apostrophe) {
    final end = _apostropheRunEnd(cps, start);
    if (end == cps.length) {
      return end;
    }
  }
  return null;
}

int? _numericEnd(List<int> cps, int start) {
  var position = start;
  if (start == 0 && cps[position] == _hyphen) {
    position++;
  }
  if (position >= cps.length) {
    return null;
  }
  final digitsStart = position;
  if (_isNumericSeparator(cps[position])) {
    if (position + 1 >= cps.length || !_isDigit(cps[position + 1])) {
      return null;
    }
    position += 2;
  } else if (_isDigit(cps[position])) {
    position++;
  } else {
    return null;
  }
  while (position < cps.length) {
    if (_isDigit(cps[position])) {
      position++;
      continue;
    }
    if (_isNumericSeparator(cps[position]) &&
        position + 1 < cps.length &&
        _isDigit(cps[position + 1])) {
      position += 2;
      continue;
    }
    break;
  }
  final hourDigits = position - digitsStart;
  if (hourDigits <= 2 && _allDigits(cps, digitsStart, position)) {
    var groups = 0;
    while (groups < 2 && _isTimeColon(cps, position)) {
      position += 3;
      groups++;
    }
  }
  return position;
}

int? _mixedCaseBoundaryEnd(List<int> cps, int start) {
  var letterPrefixEnd = start;
  while (true) {
    var position = letterPrefixEnd;
    while (true) {
      if (position + 1 < cps.length &&
          _isLower(cps[position]) &&
          _isUpper(cps[position + 1])) {
        return position + 1;
      }
      if (position + 1 < cps.length &&
          cps[position] == _apostrophe &&
          _isLetter(cps[position + 1])) {
        position += 2;
        continue;
      }
      break;
    }
    if (letterPrefixEnd < cps.length && _isLetter(cps[letterPrefixEnd])) {
      letterPrefixEnd++;
      continue;
    }
    return null;
  }
}

int _apostropheRunEnd(List<int> cps, int start) {
  var end = start + 1;
  while (end < cps.length && cps[end] == _apostrophe) {
    end++;
  }
  return end;
}

/// Adds `cps[start, end)`, split before the last capital of an acronym run
/// that starts a capitalised word (HTMLParser -> HTML, Parser) unless the
/// lowercase tail is a plural `s` (APIs).
void _addSplitCapitals(List<String> out, List<int> cps, int start, int end) {
  var pieceStart = start;
  for (var index = start + 1; index + 1 < end; index++) {
    if (index > pieceStart &&
        _isUpper(cps[index]) &&
        _isUpper(cps[index - 1]) &&
        _isLower(cps[index + 1]) &&
        !(index + 2 == end && cps[index + 1] == _lowerS)) {
      out.add(String.fromCharCodes(cps, pieceStart, index));
      pieceStart = index;
    }
  }
  out.add(String.fromCharCodes(cps, pieceStart, end));
}

bool _startsRun(List<int> cps, int i, bool Function(String key) hasKey) {
  final c = cps[i];
  if (_isAlnum(c)) {
    return true;
  }
  final next = i + 1 < cps.length ? cps[i + 1] : -1;
  final previous = i > 0 ? cps[i - 1] : -1;
  final boundary =
      previous == -1 || previous == _space || _openers.contains(previous);
  if (c == _apostrophe) {
    if (_isDigit(next)) {
      return true;
    }
    var end = i + 1;
    while (end < cps.length && _isLetter(cps[end])) {
      end++;
    }
    return end > i + 1 &&
        hasKey(String.fromCharCodes(cps, i, end).toLowerCase());
  }
  if (c == _hyphen || c == _dot || c == _plus) {
    // A sign right after a currency symbol starts the number ($-5).
    return (boundary || _currencySymbols.contains(previous)) && _isDigit(next);
  }
  if (c == _hash || c == _at) {
    return _isAlnum(next);
  }
  return false;
}

int _runEnd(List<int> cps, int start) {
  final n = cps.length;
  var j = start;
  if (!_isAlnum(cps[j])) {
    j++;
  }
  while (j < n) {
    final c = cps[j];
    if (_isAlnum(c)) {
      j++;
      continue;
    }
    final previous = cps[j - 1];
    final next = j + 1 < n ? cps[j + 1] : -1;
    switch (c) {
      case _apostrophe:
        if (_isLetter(previous) && _isLetter(next)) {
          j++;
          continue;
        }
        if ((previous == _lowerS || previous == _upperS) && !_isAlnum(next)) {
          return j + 1;
        }
        // A plural number keeps its 's (1990's, 80's).
        if (_isDigit(previous) &&
            next == _lowerS &&
            (j + 2 >= n || !_isAlnum(cps[j + 2]))) {
          return j + 2;
        }
        return j;
      case _hash:
        // A sharp after a lone capital (C#, F#).
        if (j == start + 1 && _isUpper(previous) && !_isAlnum(next)) {
          return j + 1;
        }
        return j;
      case _hyphen || _underscore:
        if (_isAlnum(next)) {
          j++;
          continue;
        }
        return j;
      case _dot:
        if (_isAlnum(previous) && _isAlnum(next)) {
          j++;
          continue;
        }
        return j;
      case _comma:
        if (_isDigit(previous) && _isDigit(next)) {
          j++;
          continue;
        }
        return j;
      case _percent:
        if (_isDigit(previous)) {
          j++;
          continue;
        }
        return j;
      case _colon:
        if (_isTimeColon(cps, j) && _clockDigitsBefore(cps, j)) {
          j += 3;
          continue;
        }
        return j;
      case _ampersand || _at || _slash || _plus:
        if (_isAlnum(previous) && _isAlnum(next)) {
          j++;
          continue;
        }
        if (c == _plus && (_isAlnum(previous) || previous == _plus)) {
          j++;
          continue;
        }
        return j;
      default:
        return j;
    }
  }
  return j;
}

/// `:` followed by exactly two digits (a clock's minutes or seconds).
bool _isTimeColon(List<int> cps, int index) =>
    index + 2 < cps.length &&
    cps[index] == _colon &&
    _isDigit(cps[index + 1]) &&
    _isDigit(cps[index + 2]) &&
    (index + 3 >= cps.length || !_isDigit(cps[index + 3]));

bool _allDigits(List<int> cps, int start, int end) {
  for (var index = start; index < end; index++) {
    if (!_isDigit(cps[index])) {
      return false;
    }
  }
  return end > start;
}

/// A single number subtoken (`5`, `1,250`, `3.5`, `-5`).
bool _isBareNumber(G2pWord word) {
  if (word.subs.length != 1) {
    return false;
  }
  final text = word.subs.single.text;
  var digits = false;
  for (final (index, unit) in text.codeUnits.indexed) {
    if (_isDigit(unit)) {
      digits = true;
    } else if (unit != _comma &&
        unit != _dot &&
        (unit != _hyphen || index > 0)) {
      return false;
    }
  }
  return digits;
}

bool _isDottedInitialism(String word) {
  final stripped = word
      .replaceFirst(RegExp(r'^\.+'), '')
      .replaceFirst(RegExp(r'\.+$'), '');
  if (!stripped.contains('.')) {
    return false;
  }
  for (final part in word.split('.')) {
    if (part.length > 2 || !part.runes.every(_isLetter)) {
      return false;
    }
  }
  return true;
}

/// One or two digits right before [index] (an hour, or minutes before
/// seconds).
bool _clockDigitsBefore(List<int> cps, int index) {
  var start = index;
  while (start > 0 && _isDigit(cps[start - 1])) {
    start--;
  }
  final digits = index - start;
  return digits >= 1 && digits <= 2;
}

bool _digitFollows(List<int> cps, int index) {
  var position = index;
  while (position < cps.length && cps[position] == _space) {
    position++;
  }
  return position < cps.length && _isDigit(cps[position]);
}

bool _capitalFollows(List<int> cps, int index) {
  var position = index;
  while (position < cps.length && cps[position] == _space) {
    position++;
  }
  return position > index && position < cps.length && _isUpper(cps[position]);
}

bool _onlySpacesFrom(List<int> cps, int index) {
  for (var position = index; position < cps.length; position++) {
    if (cps[position] != _space) {
      return false;
    }
  }
  return true;
}

/// Buddy's reading of a dotted abbreviation the pack lacks (St., Jr., Nov.),
/// with whether it precedes a name or number, so a capital after it does not
/// start a sentence; `null` when [word] is not one. [after] indexes [cps]
/// just past the dot.
({String text, bool title})? _dottedExpansion(
  String word,
  List<G2pItem> before,
  List<int> cps,
  int after,
) {
  if (word == 'St') {
    final saint = _isSaint(before, cps, after);
    return (text: saint ? 'Saint' : 'Street', title: saint);
  }
  if (_datesOnlyBeforeNumber.contains(word) && !_digitFollows(cps, after)) {
    return null;
  }
  final text = _dottedExpansions[word] ?? _unitAfterNumber(word, before);
  return text == null
      ? null
      : (text: text, title: _titleExpansions.contains(text));
}

/// Buddy's reading of an undotted name suffix after a name (Acme Inc, King
/// Jr) or of a unit after a number (6 ft); `null` otherwise.
String? _undottedExpansion(String word, List<G2pItem> before) {
  final suffix = _nameSuffixes[word];
  if (suffix != null) {
    final last = before.lastOrNull;
    final previous = last is G2pMark && last.mark == ',' && before.length > 1
        ? before[before.length - 2]
        : last;
    return previous is G2pWord && _isUpper(previous.text.runes.first)
        ? suffix
        : null;
  }
  return _unitAfterNumber(word, before);
}

String? _unitAfterNumber(String unit, List<G2pItem> before) {
  final previous = before.lastOrNull;
  return previous is G2pWord && _isBareNumber(previous)
      ? _unitAfter(previous.text, unit)
      : null;
}

/// [unit] read after [number]: singular after exactly one.
String? _unitAfter(String number, String unit) {
  final forms = _units[unit];
  if (forms == null) {
    return null;
  }
  return number == '1' ? forms.singular : forms.plural;
}

/// "St." is Saint before a name (St. Louis) and Street after one or after a
/// number (Main St., 5th St.). The capital of a word that starts the sentence
/// is no evidence of a name ("Visit St. Louis"), nor is "I".
bool _isSaint(List<G2pItem> before, List<int> cps, int after) {
  final index = before.length - 1;
  final previous = index >= 0 ? before[index] : null;
  if (previous is G2pWord) {
    final text = previous.text;
    if (text.runes.any(_isDigit)) {
      return false;
    }
    final name = _isUpper(text.runes.first) && text.runes.any(_isLower);
    final startsSentence =
        index == 0 ||
        switch (before[index - 1]) {
          G2pMark(:final mark) => _sentenceOpeners.contains(mark),
          G2pWord() => false,
        };
    if (name && !startsSentence) {
      return false;
    }
  }
  return _capitalFollows(cps, after);
}

bool _isNumeral(String text) =>
    text.codeUnits.any(_isDigit) &&
    text.codeUnits.every(
      (unit) => _isDigit(unit) || unit == _comma || unit == _dot,
    );

/// Currency read before a number moves to a following scale word
/// (`$3.5 billion` -> three point five billion dollars), as misaki attaches it
/// to the last number token.
void _moveCurrencyToScaleWords(List<G2pItem> items) {
  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    if (item is! G2pWord || item.subs.length != 1) {
      continue;
    }
    final currency = item.subs.single.currency;
    if (currency == null) {
      continue;
    }
    var target = item.subs.single;
    for (var next = index + 1; next < items.length; next++) {
      final candidate = items[next];
      if (candidate is! G2pWord ||
          candidate.subs.length != 1 ||
          !_scaleWords.contains(candidate.subs.single.text.toLowerCase())) {
        break;
      }
      target = candidate.subs.single;
    }
    if (!identical(target, item.subs.single)) {
      item.subs.single.currency = null;
      target.currency = currency;
    }
  }
}

/// Heuristic stand-ins for the spaCy tags misaki's special cases test.
void _tag(List<G2pItem> items) {
  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    if (item is! G2pWord) {
      continue;
    }
    final previous = index > 0 ? items[index - 1] : null;
    final next = index + 1 < items.length ? items[index + 1] : null;
    final afterDeterminer =
        previous is G2pWord &&
        previous.subs.length == 1 &&
        _determiners.contains(previous.subs.single.text.toLowerCase());
    if (item.subs.length > 1) {
      if (_isAddress(item)) {
        item.address = true;
        for (final sub in item.subs) {
          sub.tag = 'ADD';
        }
      } else {
        for (final sub in item.subs) {
          if (afterDeterminer && _isAllCaps(sub.text)) {
            sub.tag = 'NNP';
          }
        }
        // Misaki reads `2` between letters as `to` (B2B).
        for (var k = 1; k + 1 < item.subs.length; k++) {
          if (item.subs[k].text == '2' &&
              _isLetter(item.subs[k - 1].text.runes.last) &&
              _isLetter(item.subs[k + 1].text.runes.first)) {
            item.subs[k].alias = 'to';
          }
        }
        // A unit, "am" or a sharp written onto what it follows (6ft, 10am,
        // C#).
        final last = item.subs.last;
        final before = item.subs[item.subs.length - 2].text;
        if (_isDigit(before.codeUnitAt(before.length - 1))) {
          if (last.text == 'am' || last.text == 'Am' || last.text == 'AM') {
            last.tag = 'NN';
          } else if (_isNumeral(before)) {
            last.alias ??= _unitAfter(before, last.text);
          }
        } else if (last.text == '#' &&
            item.subs.length == 2 &&
            before.runes.length == 1 &&
            _isUpper(before.runes.single)) {
          last.alias = 'sharp';
        }
      }
      continue;
    }
    final sub = item.subs.single;
    final text = sub.text;
    sub.tag = switch (text) {
      'a' => 'DT',
      // An initial capital A before a word is the article; elsewhere
      // ("Plan A", "an A.") it is the letter.
      'A' =>
        (previous == null || (previous is G2pMark && previous.mark != ',')) &&
                next is G2pWord
            ? 'DT'
            : null,
      'I' => 'PRP',
      'the' || 'The' || 'THE' => 'DT',
      'to' || 'To' || 'TO' => 'TO',
      'in' || 'In' => 'IN',
      'IN' => afterDeterminer ? 'NNP' : 'IN',
      'vs' || 'Vs' || 'VS' || 'vs.' || 'Vs.' || 'VS.' => 'IN',
      'used' || 'Used' || 'USED' => 'VBD',
      'am' ||
      'Am' ||
      'AM' when previous is G2pWord && _endsWithNumber(previous) => 'NN',
      _ => afterDeterminer && _isAllCaps(text) ? 'NNP' : null,
    };
  }
}

bool _endsWithNumber(G2pWord word) {
  final text = word.subs.last.text;
  return text.isNotEmpty && _isDigit(text.codeUnitAt(text.length - 1));
}

bool _isAddress(G2pWord word) {
  final subs = word.subs;
  if (!subs.any((sub) => sub.text == '.' || sub.text == '@')) {
    return false;
  }
  if (!subs.any((sub) => sub.text.runes.any(_isLetter))) {
    return false;
  }
  return !_isDottedInitialism(word.text.toLowerCase());
}

bool _isAllCaps(String text) {
  var letters = 0;
  for (final rune in text.runes) {
    if (_isLetter(rune)) {
      if (!_isUpper(rune)) {
        return false;
      }
      letters++;
    }
  }
  return letters >= 2;
}

/// Maps `text` to code points: whitespace to spaces, curly quotes and
/// apostrophes to ASCII, dashes and ellipses to Kokoro's symbols, fullwidth
/// forms to ASCII, Latin diacritics and ligatures (ﬁ, as PDFs copy it)
/// folded; zero-width characters and combining marks removed.
List<int> _normalize(String text) {
  final source = text.runes.toList(growable: false);
  final out = <int>[];
  for (var index = 0; index < source.length; index++) {
    var c = source[index];
    if (c >= 0xff01 && c <= 0xff5e) {
      c -= 0xfee0;
    }
    if (_isSpace(c)) {
      out.add(_space);
      continue;
    }
    if ((c >= 0x200b && c <= 0x200d) ||
        c == 0x2060 ||
        c == 0xfeff ||
        c == 0x00ad ||
        (c >= 0x0300 && c <= 0x036f) ||
        (c >= 0xfe00 && c <= 0xfe0f)) {
      continue;
    }
    if (c == 0x2013) {
      final previous = index > 0 ? source[index - 1] : -1;
      final next = index + 1 < source.length ? source[index + 1] : -1;
      out.add(_isAlnum(previous) && _isAlnum(next) ? _hyphen : _emDash);
      continue;
    }
    final mapped = _characterMap[c];
    if (mapped != null) {
      out.add(mapped);
      continue;
    }
    var folded = _fold(c);
    // Æsir and Œuvre read as Aesir and Oeuvre; an all-caps ÆON stays AEON.
    if ((c == 0xc6 || c == 0x152) &&
        index + 1 < source.length &&
        _isLower(source[index + 1])) {
      folded = c == 0xc6 ? 'Ae' : 'Oe';
    }
    if (folded != null) {
      out.addAll(folded.codeUnits);
      continue;
    }
    out.add(c);
  }
  return out;
}

String? _fold(int c) {
  if (c >= 0xc0 && c <= 0xff) {
    final special = _latin1Specials[c];
    if (special != null) {
      return special;
    }
    final base = _latin1Fold.codeUnitAt(c - 0xc0);
    return base == 0x2a ? null : String.fromCharCode(base);
  }
  if (c >= 0x100 && c <= 0x17f) {
    return switch (c) {
      0x132 => 'IJ',
      0x133 => 'ij',
      0x152 => 'OE',
      0x153 => 'oe',
      _ => _latinExtendedAFold[c - 0x100],
    };
  }
  if (c >= 0xfb00 && c <= 0xfb06) {
    return const <String>['ff', 'fi', 'fl', 'ffi', 'ffl', 'st', 'st'][c -
        0xfb00];
  }
  return null;
}

// '*' marks a code point that is not folded (× ÷) or is in [_latin1Specials].
const String _latin1Fold =
    'AAAAAA*CEEEEIIIIDNOOOOO*OUUUUY**aaaaaa*ceeeeiiiidnooooo*ouuuuy*y';
const Map<int, String> _latin1Specials = <int, String>{
  0xc6: 'AE',
  0xde: 'Th',
  0xdf: 'ss',
  0xe6: 'ae',
  0xfe: 'th',
};
const String _latinExtendedAFold =
    'AaAaAaCcCcCcCcDdDdEeEeEeEeEeGgGgGgGgHhHhIiIiIiIiIiIiJjKkkLlLlLlLlLlNnNnNn'
    'nNnOoOoOoOoRrRrRrSsSsSsSsTtTtTtUuUuUuUuUuUuWwYyYZzZzZzs';

bool _isSpace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0d) ||
    c == 0x85 ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000;

final RegExp _letterPattern = RegExp(r'^\p{L}$', unicode: true);
final RegExp _upperPattern = RegExp(r'^\p{Lu}$', unicode: true);
final RegExp _lowerPattern = RegExp(r'^\p{Ll}$', unicode: true);

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

bool _isLetter(int c) =>
    (c >= 0x61 && c <= 0x7a) ||
    (c >= 0x41 && c <= 0x5a) ||
    (c > 0x7f && _letterPattern.hasMatch(String.fromCharCode(c)));

bool _isUpper(int c) =>
    (c >= 0x41 && c <= 0x5a) ||
    (c > 0x7f && _upperPattern.hasMatch(String.fromCharCode(c)));

bool _isLower(int c) =>
    (c >= 0x61 && c <= 0x7a) ||
    (c > 0x7f && _lowerPattern.hasMatch(String.fromCharCode(c)));

bool _isAlnum(int c) => _isDigit(c) || _isLetter(c);

bool _isNumericSeparator(int c) => c == _comma || c == _dot;

const int _space = 0x20;
const int _quote = 0x22;
const int _hash = 0x23;
const int _percent = 0x25;
const int _ampersand = 0x26;
const int _apostrophe = 0x27;
const int _plus = 0x2b;
const int _comma = 0x2c;
const int _hyphen = 0x2d;
const int _dot = 0x2e;
const int _slash = 0x2f;
const int _colon = 0x3a;
const int _at = 0x40;
const int _upperS = 0x53;
const int _underscore = 0x5f;
const int _lowerS = 0x73;
const int _emDash = 0x2014;

const Map<int, String> _marks = <int, String>{
  0x2c: ',',
  0x3b: ';',
  0x3a: ':',
  0x21: '!',
  0x3f: '?',
  0x2014: '—',
  0x2026: '…',
  0x28: '(',
  0x5b: '(',
  0x7b: '(',
  0x29: ')',
  0x5d: ')',
  0x7d: ')',
};

/// Characters after which a straight double quote opens a quotation.
const Set<int> _openers = <int>{0x28, 0x5b, 0x7b, _emDash, _hyphen, _quote};

/// `$`, `£`, `€`, `¥` and `₹`; the lexicon rules name their units.
const Set<int> _currencySymbols = <int>{0x24, 0xa3, 0x20ac, 0xa5, 0x20b9};
const Set<int> _symbolWords = <int>{_ampersand, _plus, _at, _percent};

const Map<int, int> _characterMap = <int, int>{
  0x2018: _apostrophe,
  0x2019: _apostrophe,
  0x201a: _apostrophe,
  0x201b: _apostrophe,
  0x02bc: _apostrophe,
  0x2032: _apostrophe,
  0x201c: _quote,
  0x201d: _quote,
  0x201e: _quote,
  0x201f: _quote,
  0x00ab: _quote,
  0x00bb: _quote,
  0x2033: _quote,
  0x2010: _hyphen,
  0x2011: _hyphen,
  0x2012: _hyphen,
  0x2212: _hyphen,
  0x2015: _emDash,
  0x2e3a: _emDash,
  0x2e3b: _emDash,
  0x3001: _comma,
  0x3002: _dot,
};

const Set<String> _abbreviations = <String>{
  'dr.',
  'mr.',
  'mrs.',
  'ms.',
  'esq.',
  'etc.',
  'no.',
};

/// Abbreviations that precede a name or number, so a capital after them does
/// not start a sentence.
const Set<String> _titles = <String>{'dr.', 'mr.', 'mrs.', 'ms.', 'no.', 'vs.'};

/// Buddy's dotted abbreviations the pack lacks; a day or month only with its
/// dot, so "sun", "sat", "wed" and "mar" stay words ("may" needs no entry).
const Map<String, String> _dottedExpansions = <String, String>{
  'Ave': 'Avenue',
  'Rd': 'Road',
  'Dept': 'Department',
  'Mt': 'Mount',
  'Vol': 'Volume',
  'vol': 'volume',
  'Jr': 'Junior',
  'Inc': 'Incorporated',
  'Jan': 'January',
  'Feb': 'February',
  'Mar': 'March',
  'Apr': 'April',
  'Jun': 'June',
  'Jul': 'July',
  'Aug': 'August',
  'Sep': 'September',
  'Sept': 'September',
  'Oct': 'October',
  'Nov': 'November',
  'Dec': 'December',
  'Mon': 'Monday',
  'Tue': 'Tuesday',
  'Tues': 'Tuesday',
  'Wed': 'Wednesday',
  'Thu': 'Thursday',
  'Thur': 'Thursday',
  'Thurs': 'Thursday',
  'Fri': 'Friday',
  'Sat': 'Saturday',
  'Sun': 'Sunday',
};

/// Expansions that precede a name or number (Mt. Everest, Vol. II).
const Set<String> _titleExpansions = <String>{'Mount', 'Volume', 'volume'};

/// Abbreviations that are also a name or a word written with a capital
/// ("Thanks, Jan.", "It orbits the Sun."): dates only before a number.
const Set<String> _datesOnlyBeforeNumber = <String>{'Jan', 'Jun', 'Sun'};

/// Name suffixes also written without their dot (Acme Inc, King Jr).
const Map<String, String> _nameSuffixes = <String, String>{
  'Inc': 'Incorporated',
  'Jr': 'Junior',
};

/// Units read after a number, with or without their dot.
const Map<String, ({String singular, String plural})> _units =
    <String, ({String singular, String plural})>{
      'ft': (singular: 'foot', plural: 'feet'),
      'lb': (singular: 'pound', plural: 'pounds'),
      'lbs': (singular: 'pounds', plural: 'pounds'),
      'oz': (singular: 'ounce', plural: 'ounces'),
    };

/// Marks after which a capital starts a sentence rather than marking a name.
const Set<String> _sentenceOpeners = <String>{
  '.',
  '!',
  '?',
  '…',
  ':',
  '(',
  '“',
  '—',
};

const Set<String> _scaleWords = <String>{
  'hundred',
  'thousand',
  'million',
  'billion',
  'trillion',
};

const Set<String> _determiners = <String>{
  'the',
  'a',
  'an',
  'this',
  'that',
  'these',
  'those',
  'my',
  'our',
  'your',
  'their',
  'his',
  'her',
  'its',
};
