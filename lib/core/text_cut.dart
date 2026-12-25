import 'package:characters/characters.dart';

/// The first [end] UTF-16 units of [text] (all of it when shorter), one
/// fewer when the cut would fall between the two halves of a surrogate pair
/// (an emoji, a CJK Extension B character). A lone half is not valid text:
/// Flutter draws a whole span holding one as a single "�", and a provider
/// can refuse a request that carries one.
String prefixKeepingPairs(String text, int end) {
  if (end >= text.length) return text;
  if (end <= 0) return '';
  final last = text.codeUnitAt(end - 1);
  return text.substring(0, last >= 0xD800 && last <= 0xDBFF ? end - 1 : end);
}

/// Upper bound for one drawable character, including combining marks.
/// Ordinary emoji sequences fit comfortably; hostile clusters do not.
const maxDrawableCharacterUnits = 64;

/// A whole-character prefix bounded in total units and individual character
/// size. Stops before an oversized cluster, so rendering never shapes it.
String drawablePrefix(String text, int maxUnits) {
  var units = 0;
  for (final character in text.characters) {
    if (character.length > maxDrawableCharacterUnits ||
        units + character.length > maxUnits) {
      break;
    }
    units += character.length;
  }
  return units == text.length ? text : text.substring(0, units);
}

/// A saved name as a list draws it: up to its first character too complex
/// to display safely, then "…", as an import preview draws one; [text]
/// itself when it has none (owner, 2026-11-18, AGT-48 A).
String drawableName(String text) => hasOversizedCharacter(text)
    ? '${drawablePrefix(text, text.length)}…'
    : text;

/// Whether a character of [text] is over the drawable safety bound.
bool hasOversizedCharacter(String text) =>
    text.length > maxDrawableCharacterUnits &&
    _hasLongRun(text) &&
    text.characters.any((c) => c.length > maxDrawableCharacterUnits);

/// Whether [text] has a run of half [maxDrawableCharacterUnits] code units
/// none of which is [_single]: an oversized character holds at most one
/// of those, so it has such a run. Text without one, nearly all text, skips
/// walking its characters, which instructions of megabytes, checked too
/// since AGT-48 A, would make cost seconds.
bool _hasLongRun(String text) {
  var run = 0;
  for (var i = 0; i < text.length; i++) {
    if (_single(text.codeUnitAt(i))) {
      run = 0;
    } else if (++run >= maxDrawableCharacterUnits ~/ 2) {
      return true;
    }
  }
  return false;
}

/// ASCII, curly quotes, CJK punctuation, kana, ideographs, Hangul
/// syllables and fullwidth forms: each is a character's base or a control,
/// never a mark joined to another (UAX #29), so no character has two.
bool _single(int unit) =>
    unit < 0x80 ||
    (unit >= 0x4E00 && unit <= 0x9FFF) ||
    (unit >= 0x3400 && unit <= 0x4DBF) ||
    (unit >= 0xAC00 && unit <= 0xD7A3) ||
    (unit >= 0x3041 && unit <= 0x3096) ||
    (unit >= 0x309B && unit <= 0x30FF) ||
    (unit >= 0x3000 && unit <= 0x3029) ||
    (unit >= 0xFF01 && unit <= 0xFF5E) ||
    (unit >= 0x2018 && unit <= 0x201F);
