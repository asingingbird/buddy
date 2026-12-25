import 'ocr_document.dart';

/// The semantic kind of a translation group. Drives translation instructions and
/// overlay typography, so it is deliberately small, stable and exhaustive.
enum OcrTextRole {
  /// Short UI text that names something: menu entries, field labels, tabs.
  label,

  /// A short, isolated, tightly-bounded control caption.
  button,

  /// Sentence-like prose, usually wrapped across several source lines.
  paragraph,

  /// Machine-shaped values: times, dates, sizes, counts, percentages.
  metadata,

  /// URLs, filesystem paths and source code, which must survive verbatim.
  code,
}

/// Everything the classifier is allowed to look at. Locale-specific vocabulary
/// is deliberately absent: only geometry, text shape and layout structure.
class OcrRoleInput {
  const OcrRoleInput({
    required this.text,
    required this.lines,
    required this.region,
    required this.regionLineCount,
  });

  /// The group's joined source text.
  final String text;

  /// The group's source lines, in reading order.
  final List<OcrTextLine> lines;

  /// The layout region the group came from.
  final OcrLayoutRegion region;

  /// How many lines the region holds in total, so a group that owns its whole
  /// region can be told apart from one sibling among many.
  final int regionLineCount;
}

/// Conservative, deterministic role for one translation group. Order matters:
/// verbatim-critical shapes win over prose, and prose wins over UI controls, so
/// a misread never turns code into a sentence.
OcrTextRole classifyOcrTextRole(OcrRoleInput input) {
  if (isOcrCodeText(input.text)) return OcrTextRole.code;
  if (isOcrMetadataText(input.text)) return OcrTextRole.metadata;
  if (_isProseLike(input.text)) return OcrTextRole.paragraph;
  if (_isButtonLike(input)) return OcrTextRole.button;
  if (input.lines.length >= 2) return OcrTextRole.paragraph;
  return OcrTextRole.label;
}

/// True for URLs, filesystem paths and code-shaped text. Matches on structural
/// punctuation only, never on words.
bool isOcrCodeText(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  if (_ordinaryArrowPhrase.hasMatch(t)) return false;
  if (_urlPrefix.hasMatch(t) || t.contains('://')) return true;
  if (_windowsPath.hasMatch(t)) return true;
  if (_memberCall.hasMatch(t)) return true;
  final spaceless = !_whitespace.hasMatch(t);
  // Digits between slashes are a date or a fraction, not a path (review
  // 2026-11-23).
  if (spaceless && t.contains('/') && !_digitsAndSlashes.hasMatch(t)) {
    final slashes = t.split('/').length - 1;
    if (slashes >= 2 || _fileExtension.hasMatch(t)) return true;
    if (t.startsWith('/') || t.startsWith('~/')) return true;
  }
  return _codeCueCount(t) >= 2;
}

/// True for machine-shaped values: clock times, dates, byte/rate/duration
/// magnitudes, percentages, ratios, plain numbers and numeric key/value pairs.
bool isOcrMetadataText(String text) {
  final t = text.trim();
  if (t.isEmpty || t.runes.length > 24) return false;
  if (_numericPatterns.any((p) => p.hasMatch(t))) return true;
  final pair = _keyValue.firstMatch(t);
  return pair != null &&
      _numericPatterns.any((p) => p.hasMatch(pair.group(1)!.trim()));
}

/// Prose is either explicitly terminated and long enough to be a sentence, or
/// long enough that no UI control would carry it.
bool _isProseLike(String text) {
  final t = text.trim();
  final words = _wordCount(t);
  final cjk = _cjkRuneCount(t);
  if (words >= 8 || cjk >= 20) return true;
  return _endsSentence(t) && (words >= 5 || cjk >= 12);
}

/// A button owns its whole region, sits in a single tight row barely wider than
/// its own text, and carries no sentence.
bool _isButtonLike(OcrRoleInput input) {
  if (input.regionLineCount != input.lines.length) return false;
  final region = input.region;
  if (input.lines.any((line) => line.w > _buttonMaxLineWidth)) return false;
  if (region.w > _buttonMaxRegionWidth) return false;
  final lineHeight = input.lines
      .map((line) => line.h)
      .reduce((a, b) => a > b ? a : b);
  if (region.h > lineHeight * _buttonMaxRegionRows * input.lines.length) {
    return false;
  }
  final t = input.text.trim();
  if (_endsSentence(t)) return false;
  return _wordCount(t) <= 2 || _cjkRuneCount(t) <= 6;
}

/// Line width above which text is too wide to be a control caption.
const _buttonMaxLineWidth = 0.20;

/// Region width above which the region is a layout column, not a control.
const _buttonMaxRegionWidth = 0.25;

/// A control's region may not be taller than this many text rows.
const _buttonMaxRegionRows = 2.4;

int _wordCount(String s) =>
    s.split(_whitespace).where((w) => w.isNotEmpty).length;

int _cjkRuneCount(String s) => s.runes.where(isOcrCjkRune).length;

/// True for a Han, Kana or Hangul rune, whose scripts write without spaces.
bool isOcrCjkRune(int c) =>
    (c >= 0x3400 && c <= 0x9fff) ||
    (c >= 0x3040 && c <= 0x30ff) ||
    (c >= 0xac00 && c <= 0xd7af);

/// How many distinct classes of code punctuation appear in [t].
int _codeCueCount(String t) {
  var cues = 0;
  for (final cue in _codeCues) {
    if (cue.hasMatch(t)) cues++;
  }
  return cues;
}

final _whitespace = RegExp(r'\s+');
final _digitsAndSlashes = RegExp(r'^[\d/.\-]+$');
final _urlPrefix = RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*://|www\.)');
final _windowsPath = RegExp(r'^[A-Za-z]:[\\/]');
final _fileExtension = RegExp(r'\.[A-Za-z][A-Za-z0-9]{0,5}$');
final _memberCall = RegExp(r'^[_A-Za-z]\w*(?:\.[_A-Za-z]\w*)+\([^\n]*\)$');
final _ordinaryArrowPhrase = RegExp(
  r'^\p{L}+(?:\s+\p{L}+)*\s*=>\s*\p{L}+(?:\s+\p{L}+)*$',
  unicode: true,
);
final _endsSentenceRe = RegExp(r'[.!?。！？；;]["”’』」】)]?$');

bool _endsSentence(String s) => _endsSentenceRe.hasMatch(s);

final _codeCues = <RegExp>[
  RegExp(r'[{}]'),
  RegExp(r';\s*$'),
  RegExp(r'[^=!<>]=[^=]'),
  RegExp(r'\w\('),
  RegExp(r'=>|->|::|&&|\|\||</|/>'),
  // A variable, not an amount: "$3.50" is money (review 2026-11-23).
  RegExp(r'\$\{|\$[A-Za-z_]'),
];

final _numericPatterns = <RegExp>[
  // Clock time, optional seconds and meridiem marker.
  RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?\s*(?:[AaPp]\.?[Mm]\.?)?$'),
  // ISO-like and day-first dates.
  RegExp(r'^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}$'),
  RegExp(r'^\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}$'),
  // Magnitude with a unit symbol.
  RegExp(
    r'^[+-]?\d+(?:[.,]\d+)?\s*'
    r'(?:[KMGTP]?i?B|[bB]ps|[KMG][bB]ps|ms|[nµu]s|s|min|h|d|'
    r'px|pt|dp|em|fps|[kMG]?Hz|[kMG]?W|°[CF])$',
  ),
  // Percentage.
  RegExp(r'^[+-]?\d+(?:[.,]\d+)?\s*%$'),
  // Ratio or progress count.
  RegExp(r'^\d+\s*[/／]\s*\d+$'),
  // Grouped or plain number, optionally signed.
  RegExp(r'^[+-]?\d{1,3}(?:,\d{3})+(?:\.\d+)?$'),
  RegExp(r'^[+-]?\d+(?:\.\d+)?$'),
  // Currency amount.
  RegExp(
    r'^[¥$€£₩₹]\s?\d{1,3}(?:(?:,\d{3})+|(?: \d{3})+)?(?:\.\d+)?$'
    r'|^\d{1,3}(?:(?:,\d{3})+|(?: \d{3})+)?(?:\.\d+)?\s*'
    r'(?:USD|EUR|GBP|JPY|CNY|KRW|INR)$',
    caseSensitive: false,
  ),
];

final _keyValue = RegExp(r'^[^\s:：]{1,16}\s*[:：]\s*(.{1,16})$');
