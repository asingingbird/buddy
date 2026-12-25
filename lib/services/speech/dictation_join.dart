/// How dictated text joins the text before it: with a space between words of
/// scripts written with spaces (Latin, Hangul, Cyrillic, …), and with none
/// next to Chinese or Japanese, which are written without spaces.
library;

/// The separator to put between [before] and dictated [after]: none when
/// [before] is empty or ends in whitespace, when [after] starts with
/// whitespace, or when the character on either side is Han, kana or CJK
/// punctuation ("我想问一下，" + "明天"); otherwise one space. [after] may be
/// empty (nothing heard yet): the separator then depends on [before] alone.
String dictationSeparator(String before, String after) {
  if (before.isEmpty || _space.hasMatch(before[before.length - 1])) return '';
  if (after.isNotEmpty && _space.hasMatch(after[0])) return '';
  if (_isUnspaced(before.runes.last)) return '';
  if (after.isNotEmpty && _isUnspaced(after.runes.first)) return '';
  return ' ';
}

/// [parts] (recognized chunks of one utterance) joined with
/// [dictationSeparator].
String joinDictation(Iterable<String> parts) {
  var joined = '';
  for (final part in parts) {
    joined += dictationSeparator(joined, part) + part;
  }
  return joined;
}

final _space = RegExp(r'\s');

/// Han ideographs, kana and the CJK and full-width punctuation written with
/// them (、。「」，！？).
bool _isUnspaced(int rune) =>
    (rune >= 0x3000 && rune <= 0x30FF) || // CJK punctuation, kana
    (rune >= 0x31F0 && rune <= 0x31FF) || // katakana extensions
    (rune >= 0x3400 && rune <= 0x4DBF) || // CJK extension A
    (rune >= 0x4E00 && rune <= 0x9FFF) || // CJK unified
    (rune >= 0xF900 && rune <= 0xFAFF) || // CJK compatibility
    (rune >= 0xFF00 && rune <= 0xFFEF) || // full-width forms, half-width kana
    (rune >= 0x20000 && rune <= 0x2FA1F); // CJK extension B+
