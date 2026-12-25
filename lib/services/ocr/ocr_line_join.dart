import 'ocr_text_role.dart';

/// Joins a unit's source lines back into one string, undoing soft
/// hyphenation and omitting the space Chinese and Japanese never had.
String joinOcrLines(List<String> lines) {
  if (lines.isEmpty) return '';
  var result = lines.first.trim();
  for (final raw in lines.skip(1)) {
    final next = raw.trim();
    if (next.isEmpty) continue;
    if (_trailingSoftHyphen.hasMatch(result) &&
        _leadingLowercase.hasMatch(next)) {
      result = result.replaceFirst(_hyphenSuffix, '') + next;
    } else if (_needsSpace(result, next)) {
      result = '$result $next';
    } else {
      result += next;
    }
  }
  return result.trim();
}

bool _needsSpace(String left, String right) {
  if (left.isEmpty || right.isEmpty) return false;
  return !_setTight(left.runes.last) && !_setTight(right.runes.first);
}

/// Whether a wrap beside [c] is joined with no space: Han and Kana, and the
/// CJK punctuation and full-width forms set with them. Hangul is written
/// with spaces between words, so its wraps take one (review 2026-11-23).
bool _setTight(int c) =>
    (isOcrCjkRune(c) && !(c >= 0xac00 && c <= 0xd7af)) ||
    (c >= 0x3000 && c <= 0x303f) ||
    (c >= 0xff00 && c <= 0xffef);

final _trailingSoftHyphen = RegExp(r'\p{L}\s*[-­]$', unicode: true);
final _leadingLowercase = RegExp(r'^\p{Ll}', unicode: true);
final _hyphenSuffix = RegExp(r'[-­]\s*$');
