// Dart adaptation of the suffix rules (`_s`, `_ed`, `_ing`) of `Lexicon` in
// hexgrad/misaki/misaki/en.py at fba1236595f2d2bf21d414ba6e57d25256afada3
// (Misaki 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/languages/en/morphology.dart (EnglishInflectionRules, Apache-2.0).
//
// Modifications: American rules only (misaki's British mode is dropped), as
// top-level functions over code points.

/// Appends plural/possessive/third-person `s` to [stem].
String? appendS(String? stem) {
  if (stem == null || stem.isEmpty) {
    return null;
  }
  final last = stem.runes.last;
  if (_voicelessPluralEnds.contains(last)) {
    return '${stem}s';
  }
  if (_sibilantEnds.contains(last)) {
    return '$stemᵻz';
  }
  return '${stem}z';
}

/// Appends past-tense `ed` to [stem], flapping a final `t` after a vowel.
String? appendEd(String? stem) {
  if (stem == null || stem.isEmpty) {
    return null;
  }
  final runes = stem.runes.toList(growable: false);
  final last = runes.last;
  if (_voicelessPastEnds.contains(last)) {
    return '${stem}t';
  }
  if (last == _d) {
    return '$stemᵻd';
  }
  if (last != _t) {
    return '${stem}d';
  }
  if (runes.length < 2) {
    return '$stemɪd';
  }
  if (_flapPredecessors.contains(runes[runes.length - 2])) {
    return '${String.fromCharCodes(runes, 0, runes.length - 1)}ɾᵻd';
  }
  return '$stemᵻd';
}

/// Appends present-participle `ing` to [stem], flapping a final `t` after a
/// vowel.
String? appendIng(String? stem) {
  if (stem == null || stem.isEmpty) {
    return null;
  }
  final runes = stem.runes.toList(growable: false);
  if (runes.length > 1 &&
      runes.last == _t &&
      _flapPredecessors.contains(runes[runes.length - 2])) {
    return '${String.fromCharCodes(runes, 0, runes.length - 1)}ɾɪŋ';
  }
  return '$stemɪŋ';
}

final int _d = 'd'.codeUnitAt(0);
final int _t = 't'.codeUnitAt(0);
final Set<int> _voicelessPluralEnds = 'ptkfθ'.runes.toSet();
final Set<int> _sibilantEnds = 'szʃʒʧʤ'.runes.toSet();
final Set<int> _voicelessPastEnds = 'pkfθʃsʧ'.runes.toSet();
final Set<int> _flapPredecessors = 'AIOWYiuæɑəɛɪɹʊʌ'.runes.toSet();
