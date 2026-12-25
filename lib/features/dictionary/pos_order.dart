/// Canonical part-of-speech ordering + parsing for dictionary meanings.
///
/// Youdao/Collins give English senses a structured `pos` ("n.", "v.", …), but
/// the Chinese `ec.trs` gloss lines bake the POS into the text (e.g. "n. 猫").
/// These helpers (a) pull that leading POS out so both languages render the POS
/// as the same styled tag, and (b) sort meanings into a stable, familiar order
/// (noun, verb, adjective, …) regardless of the source's ordering.
library;

/// Canonical display order for POS abbreviations. Lower index = earlier.
/// Abbreviations match [_abbrevPos] in youdao_dictionary_service.dart.
const List<String> kPosOrder = [
  'n.',
  'v.',
  'vt.',
  'vi.',
  'adj.',
  'adv.',
  'pron.',
  'prep.',
  'conj.',
  'interj.',
  'excl.',
  'det.',
  'art.',
  'num.',
  'aux.',
  'modal',
  'abbr.',
];

/// Normalized lookup: strip a trailing dot and lowercase, so "N."/"n"/"n."
/// all map to the same rank.
String _posKey(String pos) {
  var p = pos.trim().toLowerCase();
  while (p.endsWith('.')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

final Map<String, int> _posRank = {
  for (var i = 0; i < kPosOrder.length; i++) _posKey(kPosOrder[i]): i,
};

/// Sort rank for a POS tag; unknown/empty tags sort AFTER all known ones
/// (stable within the same rank when used with a stable sort).
int posOrderIndex(String? pos) {
  if (pos == null || pos.trim().isEmpty) return kPosOrder.length + 1;
  return _posRank[_posKey(pos)] ?? kPosOrder.length;
}

/// Recognized leading POS tokens in a raw gloss string, longest first so
/// "adj." matches before "ad", etc. Includes the dotted abbreviations plus a
/// couple of common variants seen in `ec.trs` lines.
const List<String> _posTokens = [
  'interj.',
  'modal',
  'pron.',
  'prep.',
  'conj.',
  'excl.',
  'abbr.',
  'adj.',
  'adv.',
  'aux.',
  'art.',
  'det.',
  'num.',
  'vt.',
  'vi.',
  'n.',
  'v.',
];

/// Splits a leading POS token off [text], returning `(pos, rest)`.
///
/// If [text] starts with a known POS abbreviation (e.g. "n. 猫；家猫"), returns
/// `('n.', '猫；家猫')`. Otherwise returns `(null, text.trim())`. Used to give the
/// Chinese fallback gloss lines the same structured POS tag as English senses.
(String?, String) parsePosPrefix(String text) {
  final t = text.trimLeft();
  for (final tok in _posTokens) {
    if (t.length <= tok.length) continue;
    if (t.substring(0, tok.length).toLowerCase() == tok) {
      // Must be followed by whitespace (avoid matching "n." inside a word).
      final after = t.substring(tok.length);
      if (after.isNotEmpty && (after[0] == ' ' || after[0] == '\t')) {
        return (tok, after.trim());
      }
    }
  }
  return (null, text.trim());
}
