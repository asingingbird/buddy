import 'dart:math' as math;

/// Lightweight fuzzy matching for in-app search (model picker, etc.).
///
/// Returns a relevance score for [query] against [target]:
/// - higher is better; `null` means no match.
/// - exact/substring matches score highest, then subsequence matches where
///   the query characters appear in order (e.g. "gpt4o" ~ "gpt-4o",
///   "dpsk" ~ "deepseek"). Contiguous runs and earlier matches score higher.
///
/// The three kinds keep apart for a query of any length: exact is 1000, a
/// substring 400 to 800 and a subsequence below 400, so a pasted model id
/// lists that model before one it only matches with a gap (UNC-398).
int? fuzzyScore(String query, String target) {
  if (query.isEmpty) return 0;
  if (query != _query) {
    _foldedQuery = foldForSearch(query);
    _query = query;
  }
  final q = _foldedQuery;
  final t = foldForSearch(target);

  // Strong signals first.
  if (t == q) return 1000;
  final idx = t.indexOf(q);
  if (idx >= 0) {
    // Substring; earlier = better.
    return math.max(800 - idx, _substringFloor);
  }

  // Subsequence match: every char of q appears in t in order.
  var score = 0;
  var ti = 0;
  var lastMatch = -2;
  var matched = 0;
  for (var qi = 0; qi < q.length; qi++) {
    final ch = q[qi];
    var found = -1;
    for (; ti < t.length; ti++) {
      if (t[ti] == ch) {
        found = ti;
        break;
      }
    }
    if (found < 0) return null; // a query char couldn't be placed in order
    matched++;
    score += 10;
    if (found == lastMatch + 1) score += 15; // contiguous run bonus
    if (found == 0) score += 10; // start-of-string bonus
    lastMatch = found;
    ti = found + 1;
  }
  // Reward matching a larger fraction of the target (less "noise").
  score += ((matched / t.length) * 50).round();
  // At most 20 for the first character, 25 for each next one and 50 for
  // the share of the target. A query long enough to pass that ceiling has
  // its scores scaled under the substring band; one query scales every
  // target alike, so the order among subsequence matches stays.
  final most = 25 * q.length + 45;
  if (most >= _substringFloor) {
    score = score * (_substringFloor - 1) ~/ most;
  }
  return score;
}

/// The lowest substring score; every subsequence scores below it.
const _substringFloor = 400;

/// The last query and its fold: a search scores every target with one
/// query, so it is folded once, not once per target.
String? _query;
var _foldedQuery = '';

/// True if [query] fuzzy-matches [target] at all.
bool fuzzyMatches(String query, String target) =>
    fuzzyScore(query, target) != null;

/// [text] as search reads it: lowercased, every accented Latin letter read
/// as its base letter, the way Unicode breaks letters apart ("Café" reads
/// "cafe", "nǚ" "nu", "Phở" "pho"), an accent mark written on its own after
/// a Latin letter read as nothing (e and a separate acute read "e"), the
/// apostrophe forms folded, and CJK characters as they are (owner,
/// 2026-12-01, XC-73.15 A). The pickers' [fuzzyScore] and the lists' word
/// search (list_search.dart) share it. Every folded character lies between
/// [_foldFirst] and [_foldLast], so text with none there (English, Chinese)
/// is only lowercased: each keystroke scores every picker row (REG-303 line
/// 15).
String foldForSearch(String text) {
  final lower = text.toLowerCase();
  StringBuffer? folded;
  // A run of accent marks goes or stays by the letter before its first.
  var markAt = -2;
  var dropMarks = false;
  for (var i = 0; i < lower.length; i++) {
    final unit = lower.codeUnitAt(i);
    var replacement = unit < _foldFirst || unit > _foldLast
        ? null
        : _folds[unit];
    if (replacement == '') {
      if (markAt != i - 1) {
        dropMarks = i > 0 && _isLatin(lower.codeUnitAt(i - 1));
      }
      markAt = i;
      if (!dropMarks) replacement = null;
    }
    if (replacement != null) {
      (folded ??= StringBuffer(lower.substring(0, i))).write(replacement);
    } else {
      folded?.writeCharCode(unit);
    }
  }
  return folded?.toString() ?? lower;
}

/// Each foldable UTF-16 code unit and what it reads as. Every lowercase
/// Latin letter Unicode breaks into a base letter and accent marks (its
/// canonical decomposition) reads as that base, as do đ, ħ, ı, ŀ, ł, ø and
/// ŧ, which Unicode keeps whole; the long s reads as s, its capital being
/// S; ß, æ and œ read as two letters; the okina and the other apostrophe
/// forms read as "'": Tongan paʻanga is typed pa'anga. An accent mark of
/// Unicode's combining blocks ([_marks]) reads as nothing after a Latin
/// letter ([_isLatin]).
final Map<int, String> _folds = {
  for (final (letters, folded) in const [
    ('àáâãäåāăąǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ', 'a'),
    ('ḃḅḇ', 'b'),
    ('çćĉċčḉ', 'c'),
    ('ďđḋḍḏḑḓ', 'd'),
    ('èéêëēĕėęěȅȇȩḕḗḙḛḝẹẻẽếềểễệ', 'e'),
    ('ḟ', 'f'),
    ('ĝğġģǧǵḡ', 'g'),
    ('ĥħȟḣḥḧḩḫẖ', 'h'),
    ('ìíîïĩīĭįıǐȉȋḭḯỉị', 'i'),
    ('ĵǰ', 'j'),
    ('ķǩḱḳḵ', 'k'),
    ('ĺļľŀłḷḹḻḽ', 'l'),
    ('ḿṁṃ', 'm'),
    ('ñńņňǹṅṇṉṋ', 'n'),
    ('òóôõöøōŏőơǒǫǭǿȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ', 'o'),
    ('ṕṗ', 'p'),
    ('ŕŗřȑȓṙṛṝṟ', 'r'),
    ('śŝşšſșṡṣṥṧṩẛ', 's'),
    ('ţťŧțṫṭṯṱẗ', 't'),
    ('ùúûüũūŭůűųưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự', 'u'),
    ('ṽṿ', 'v'),
    ('ŵẁẃẅẇẉẘ', 'w'),
    ('ẋẍ', 'x'),
    ('ýÿŷȳẏẙỳỵỷỹ', 'y'),
    ('źżžẑẓẕ', 'z'),
    ('ǯ', 'ʒ'),
    ('ß', 'ss'),
    ('æǣǽ', 'ae'),
    ('œ', 'oe'),
    ('ʻʼ‘’', "'"),
  ])
    for (final unit in letters.codeUnits) unit: folded,
  for (final (first, last) in _marks)
    for (var unit = first; unit <= last; unit++) unit: '',
};
final int _foldFirst = _folds.keys.reduce(math.min);
final int _foldLast = _folds.keys.reduce(math.max);

/// Unicode's combining diacritical marks: the block, its Extended and its
/// Supplement.
const _marks = [(0x0300, 0x036F), (0x1AB0, 0x1AFF), (0x1DC0, 0x1DFF)];

/// Whether [unit], lowercased, is a Latin letter, after which an accent
/// mark goes: a–z, Latin-1's letters, Latin Extended-A and -B, the IPA
/// letters or Latin Extended Additional. After a Greek, Cyrillic or other
/// letter a mark stays, as their accented letters do.
bool _isLatin(int unit) =>
    (unit >= 0x61 && unit <= 0x7A) ||
    (unit >= 0xDF && unit <= 0x2AF && unit != 0xF7) ||
    (unit >= 0x1E00 && unit <= 0x1EFF);
