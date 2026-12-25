/// Markdown-structural segmentation for text-to-speech.
///
/// Splits an assistant reply (markdown) into natural speech units instead of
/// blind fixed-width cuts, so the synthesizer pauses at real boundaries
/// (headings, list items, paragraph sentences) and cleanly SKIPS things that
/// shouldn't be read aloud (fenced code, tables). Each returned segment is a
/// self-contained, speakable string capped at [maxSegmentChars]; the caller
/// synthesizes them one at a time (with prefetch) so playback starts after the
/// first segment instead of after the whole reply.
///
/// Pure Dart, no native/plugin deps — unit-tested in
/// `test/services/speech/tts_segmenter_test.dart`.
library;

import 'dart:collection';

/// Default cap for a single synthesized segment. A long sentence beyond this is
/// hard-wrapped at word boundaries so no single synth call is unbounded.
const int kDefaultMaxSegmentChars = 240;

/// Splits [raw] markdown into ordered, speakable segments.
///
/// Structure handling:
/// - Fenced code blocks (``` ... ```) and Markdown tables (pipe rows with a
///   `---|---` separator) are dropped entirely — not read aloud.
/// - ATX headings (`## Title`) become their own segment (a natural pause).
/// - List items (`- `, `* `, `1. `) each become their own segment.
/// - Blockquote markers (`>`) are stripped; the quoted text is spoken.
/// - Ordinary paragraphs are sentence-split, then sentences are packed greedily
///   up to [maxSegmentChars].
/// - Inline markup (emphasis, inline code, formulas, links/images, bare URLs,
///   emoji, table pipes) is stripped from the spoken text.
///
/// Segments containing no letters/digits (pure punctuation) are dropped so the
/// synthesizer never reads a lone "." as "dot".
List<String> segmentForSpeech(
  String raw, {
  int maxSegmentChars = kDefaultMaxSegmentChars,
  String? language,
}) {
  if (maxSegmentChars <= 0) {
    throw ArgumentError.value(
      maxSegmentChars,
      'maxSegmentChars',
      'must be greater than zero',
    );
  }
  final blocks = _splitBlocks(raw);
  final segments = <String>[];
  for (final block in blocks) {
    switch (block.kind) {
      case _BlockKind.skip:
        continue;
      case _BlockKind.atom:
        // Heading / list item: one unit when it fits. An oversized one is
        // SENTENCE-split (not blind-wrapped) — a long bullet used to be cut
        // mid-clause, which is audible as a gap between two adjacent words,
        // since each segment is its own synth request and audio clip.
        final clean = sanitizeForSpeech(block.text);
        if (!hasSpeakable(clean)) continue;
        if (clean.length >= maxSegmentChars) {
          _packParagraph(clean, maxSegmentChars, segments);
        } else {
          segments.add(clean);
        }
      case _BlockKind.paragraph:
        _packParagraph(block.text, maxSegmentChars, segments);
    }
  }
  if (language == 'en') {
    for (var i = 0; i < segments.length; i++) {
      segments[i] = segments[i].replaceAll(' × ', ' times ');
    }
  }
  return segments;
}

enum _BlockKind { paragraph, atom, skip }

class _Block {
  const _Block(this.kind, this.text);
  final _BlockKind kind;
  final String text;
}

/// Splits [raw] into structural blocks, classifying each so the caller can skip
/// code/tables, keep headings/list-items as atoms, and sentence-pack the rest.
List<_Block> _splitBlocks(String raw) {
  final lines = raw.replaceAll('\r\n', '\n').split('\n');
  final blocks = <_Block>[];
  final para = StringBuffer();

  void flushPara() {
    final t = para.toString().trim();
    if (t.isNotEmpty) blocks.add(_Block(_BlockKind.paragraph, t));
    para.clear();
  }

  // The open fenced code block's fence, while inside one.
  String? fence;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();

    // Fenced code block, as Chat reads one: drop its lines, fences included.
    if (fence != null) {
      if (_closesFence(trimmed, fence)) fence = null;
      continue; // skip everything inside the fence
    }
    final open = _fenceOpen.firstMatch(trimmed);
    if (open != null) {
      flushPara();
      fence = open[1];
      continue;
    }

    // Blank line ends the current paragraph.
    if (trimmed.isEmpty) {
      flushPara();
      continue;
    }

    // Table row: part of a table if this line and its neighbours look like a
    // pipe table (a `---|---` separator anywhere in the run). Drop the whole run.
    if (_isTableRow(trimmed)) {
      flushPara();
      // Consume the contiguous run of table-ish lines.
      while (i < lines.length && _isTableRow(lines[i].trim())) {
        i++;
      }
      i--; // step back; the for-loop will advance
      continue;
    }

    // ATX heading → its own atom.
    if (RegExp(r'^#{1,6}\s+').hasMatch(trimmed)) {
      flushPara();
      blocks.add(_Block(_BlockKind.atom, trimmed));
      continue;
    }

    // List item (unordered or ordered) → its own atom.
    if (RegExp(r'^([-*+]|\d+[.)])\s+').hasMatch(trimmed)) {
      flushPara();
      blocks.add(_Block(_BlockKind.atom, trimmed));
      continue;
    }

    // Otherwise accumulate into the current paragraph.
    if (para.isNotEmpty) para.write(' ');
    para.write(trimmed);
  }
  flushPara();
  return blocks;
}

/// A trimmed line opening a fenced code block, as Chat's parser reads one
/// (CommonMark; `markdownLines` in markdown_patch.dart): three or more
/// backticks or tildes, its fence in group 1. A backtick fence's info string
/// may not hold a backtick, so `` ```npm install``` `` on one line is inline
/// code with the lines after it, not a fence (SPEECH-52 line 3).
final _fenceOpen = RegExp(r'^(`{3,}(?=[^`]*$)|~{3,})');

/// Whether the trimmed line [trimmed] closes the block [fence] opened: a run
/// of the same character at least as long, and nothing else. So a ```bash
/// line inside a block opened with four backticks is the block's text, as
/// it is in Chat.
bool _closesFence(String trimmed, String fence) {
  final close = _fenceClose.firstMatch(trimmed);
  return close != null &&
      close[1]![0] == fence[0] &&
      close[1]!.length >= fence.length;
}

final _fenceClose = RegExp(r'^(`{3,}|~{3,})$');

/// Whether [trimmed] looks like a Markdown table row: contains a pipe and is
/// either a separator row (`---|:--:`) or a normal `| a | b |` content row.
bool _isTableRow(String trimmed) {
  if (!trimmed.contains('|')) return false;
  // Separator row: only pipes, dashes, colons, spaces.
  if (RegExp(r'^\|?[\s:|-]+\|[\s:|-]+$').hasMatch(trimmed) &&
      trimmed.contains('-')) {
    return true;
  }
  // Content row: starts or ends with a pipe (typical GFM table).
  return trimmed.startsWith('|') || trimmed.endsWith('|');
}

/// Splits [text] into sentences, WITHOUT breaking after an abbreviation.
///
/// A bare `(?<=[.!?])\s+` split treats every period as a terminator, so
/// "…has cost the U.S. at least $37.5 billion…" broke after "U.S." and the
/// remainder was spoken as a separate clip — an audible gap mid-sentence. A real
/// break therefore also requires the next chunk to LOOK like a sentence start
/// ([_sentenceStart]: a capital in any script, a letter of a script without
/// case, a digit, or a quote before one), and known abbreviations and initials
/// are excluded.
///
/// Sentence ends never used in abbreviations ([_unambiguousEnd]: CJK 。！？,
/// the Devanagari danda, the Arabic question mark, the Urdu full stop…) always
/// split. Thai has no sentence punctuation; it is left to the word wrap.
List<String> _splitSentences(String text) {
  final out = <String>[];
  final buf = StringBuffer();
  // Split on candidate boundaries, then re-join the false ones.
  final parts = text.split(_sentenceBreak);
  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    if (part.trim().isEmpty) continue;
    buf.write(buf.isEmpty ? part : ' $part');
    final next = i + 1 < parts.length ? parts[i + 1].trim() : '';
    if (next.isEmpty) continue; // nothing follows → end of text
    if (!isSentenceBreak(part, next)) continue;
    out.add(buf.toString().trim());
    buf.clear();
  }
  final tail = buf.toString().trim();
  if (tail.isNotEmpty) out.add(tail);
  return out.where((s) => s.isNotEmpty).toList();
}

/// Whether a sentence ends after [text], at a sentence end followed by
/// whitespace and then [next], as [segmentForSpeech] splits sentences: always
/// after an end no abbreviation uses ([_unambiguousEnd]), and otherwise only
/// when the word before isn't an abbreviation or an initial ("p.m.", "Dr.",
/// "e.g.", "J.") and [next] looks like a sentence start. Call reads a reply
/// while it streams in, piece by piece, and cuts it only here.
bool isSentenceBreak(String text, String next) {
  final trimmed = text.trimRight();
  // Sentence ends that no abbreviation uses are unambiguous.
  if (_unambiguousEnd.hasMatch(trimmed)) return true;
  // The word right before the period, lowercased and de-punctuated.
  final lastWord = trimmed
      .replaceAll(RegExp(r'[)\]"”’]+$'), '')
      .split(RegExp(r'[\s(\["“‘]'))
      .last
      .toLowerCase();
  final stem = lastWord.endsWith('.')
      ? lastWord.substring(0, lastWord.length - 1)
      : lastWord;
  // Abbreviation, a single letter ("J. Smith", "А. С. Пушкин", "डॉ.",
  // "स्व.") or letters joined by dots ("कि.मी.", "ई.पू.", "أ.د.")
  // → not a real break.
  if (_abbreviations.contains(stem) ||
      _singleLetter.hasMatch(stem) ||
      _dottedLetters.hasMatch(stem)) {
    return false;
  }
  // The next chunk must look like a sentence start.
  return _sentenceStart.hasMatch(next);
}

/// Common abbreviations that end in a period mid-sentence. Matched
/// case-insensitively against the token immediately before the period.
const _abbreviations = <String>{
  'u.s',
  'u.k',
  'u.n',
  'e.u',
  'a.m',
  'p.m',
  'i.e',
  'e.g',
  'etc',
  'vs',
  'mr',
  'mrs',
  'ms',
  'dr',
  'prof',
  'st',
  'jr',
  'sr',
  'no',
  'vol',
  'fig',
  'jan',
  'feb',
  'mar',
  'apr',
  'jun',
  'jul',
  'aug',
  'sep',
  'sept',
  'oct',
  'nov',
  'dec',
  'mon',
  'tue',
  'wed',
  'thu',
  'fri',
  'sat',
  'sun',
  'inc',
  'ltd',
  'co',
  'corp',
  'approx',
  'est',
  'dept',
  'gov',
  'min',
  'max',
  // Russian, Ukrainian, Greek and Hindi ones that come before a name, a
  // place or a number (and Russian word origins: «от англ. Smartphone»).
  'ул',
  'пр',
  'просп',
  'пер',
  'пл',
  'им',
  'проф',
  'акад',
  'доц',
  'св',
  'тов',
  'т.е',
  'т.к',
  'т.н',
  'т.д',
  'т.п',
  'др',
  'напр',
  'см',
  'рис',
  'стр',
  'тел',
  'оз',
  'ген',
  'пос',
  'дер',
  'наб',
  'обл',
  'гор',
  'кн',
  'гр',
  'гг',
  'вв',
  'ст',
  'табл',
  'гл',
  'пгт',
  'англ',
  'лат',
  'нем',
  'франц',
  'греч',
  'млн',
  'млрд',
  'тыс',
  'вул',
  'ім',
  'див',
  'смт',
  'δρ',
  'αγ',
  'καθ',
  'प्रो',
};

/// Candidate sentence breaks: whitespace after `.`, `!`, `?`, after `;` that
/// follows a Greek letter (Greek's question mark; Greek writes its semicolon as
/// `·`), or after one of the script sentence ends of [_unambiguousEnd]; and the
/// point right after a CJK end, which needs no space after it.
final _sentenceBreak = RegExp(
  r'(?<=[.!?\u0964\u0965\u061F\u06D4\u0589\u1362\u1367\u104B\u17D4\u037E]'
  r'|\p{Script=Greek};)\s+|(?<=[。！？])\s*',
  unicode: true,
);

/// Sentence ends that no abbreviation uses, so a break after one is always
/// real: CJK 。！？, the Devanagari danda and double danda (U+0964, U+0965),
/// the Arabic question mark (U+061F), the Urdu full stop (U+06D4), the Armenian
/// full stop (U+0589), the Ethiopic full stop and question mark (U+1362,
/// U+1367), the Myanmar and Khmer full stops (U+104B, U+17D4) and the Greek
/// question mark (U+037E).
final _unambiguousEnd = RegExp(
  r'[。！？\u0964\u0965\u061F\u06D4\u0589\u1362\u1367\u104B\u17D4\u037E]$',
);

/// How a sentence after `.`, `!`, `?` or a Greek `;` starts: an optional
/// opening quote, bracket or Spanish `¿`/`¡`, then an uppercase or titlecase
/// letter in any script, a letter of a script without case (Devanagari,
/// Arabic, Hebrew, CJK…; Georgian too, which Unicode files as lowercase), or a
/// decimal digit. A lowercase word after a period continues the sentence.
final _sentenceStart = RegExp(
  r'''^["“'‘«„¿¡(\[]?[\p{Lu}\p{Lt}\p{Lo}\p{Script=Georgian}\p{Nd}]''',
  unicode: true,
);

/// One letter with its combining marks: an initial ("J.", "А."), or a
/// one-syllable abbreviation in an Indic script ("डॉ.", "रु.", "स्व.", a
/// conjunct joined by a virama). A single Han, kana or Hangul character is a
/// word ("use 你."), not an initial.
final _singleLetter = RegExp('^(?!$_cjkLetter)$_akshara\$', unicode: true);

/// Letters or syllables of one or two letters joined by dots, as in "u.s",
/// "ph.d", "कि.मी" (km), "पी.एच.डी" (PhD) or "أ.د" (Prof. Dr.): an
/// abbreviation in every script, so a caseless script never breaks after one.
final _dottedLetters = RegExp(
  '^(?:(?!$_cjkLetter)$_akshara){1,2}'
  '(?:\\.(?:(?!$_cjkLetter)$_akshara){1,2})+\$',
  unicode: true,
);

/// A letter with its combining marks, continued after a virama (प्र, स्व).
const _akshara =
    r'\p{L}\p{M}*(?:(?<=[\u094D\u09CD\u0A4D\u0ACD\u0B4D\u0BCD\u0C4D\u0CCD'
    r'\u0D4D])\p{L}\p{M}*)*';

const _cjkLetter =
    r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}'
    r'\p{Script=Hangul}\u30FC]';

/// A sentence that ends at one of [_splitSentences]' sentence ends, optionally
/// followed by a closing quote or bracket.
final _terminated = RegExp(
  r'(?:[.!?。！？\u0964\u0965\u061F\u06D4\u0589\u1362\u1367\u104B\u17D4\u037E]'
  r'|\p{Script=Greek};)["”’»)\]]?$',
  unicode: true,
);

/// Sentence-splits a paragraph and packs sentences greedily up to [max],
/// appending the resulting segments to [out].
void _packParagraph(String paragraph, int max, List<String> out) {
  final clean = sanitizeForSpeech(paragraph);
  if (!hasSpeakable(clean)) return;

  final sentences = _splitSentences(clean);

  var buf = StringBuffer();
  void flush() {
    final s = buf.toString().trim();
    if (s.isNotEmpty && hasSpeakable(s)) out.add(s);
    buf = StringBuffer();
  }

  for (final sentence in sentences) {
    if (!hasSpeakable(sentence)) continue; // skip punctuation-only sentences
    if (sentence.length >= max) {
      // Keep a real sentence WHOLE rather than hard-wrapping it. Every segment
      // is its own synth request + audio clip, so a mid-sentence cut is audible
      // as a gap between two adjacent words ("…the true cost is much ⟨gap⟩
      // higher."). A single long synth call is slower to start but sounds right.
      //
      // Text with NO sentence terminator (run-on prose, stripped tables, pasted
      // logs) is the exception: it has no natural seam and would otherwise be
      // one unbounded call, so it still wraps at the caller's [max].
      flush();
      final terminated = _terminated.hasMatch(sentence);
      if (terminated && sentence.length <= _kNeverWrapBelow) {
        out.add(sentence);
      } else {
        out.addAll(_hardWrap(sentence, max));
      }
      continue;
    }
    if (buf.length + sentence.length + 1 > max) flush();
    if (buf.isNotEmpty) buf.write(' ');
    buf.write(sentence);
  }
  flush();
}

/// Upper bound past which even a single "sentence" is hard-wrapped.
///
/// A real sentence is kept whole so the synthesizer never cuts mid-clause, but
/// text with no sentence terminator at all (a run-on paragraph, a stripped
/// table, pasted logs) would otherwise become one unbounded synth call that
/// stalls playback for many seconds. This is the safety valve: generous enough
/// that ordinary prose sentences pass through intact, low enough to bound the
/// worst case.
const int _kNeverWrapBelow = 1200;

/// Longest single whitespace-delimited token we'll hand to a voice. A longer
/// "word" is almost always a surviving URL fragment / base64 / hash: Kokoro's
/// G2P would spell most of it out letter by letter (`EnglishPhonemes.spelled`)
/// and a cloud voice would read it as noise — drop it.
const int _kMaxTokenChars = 200;

/// Removes from [s] what no voice can read, before a segment reaches Kokoro's
/// G2P (`english_g2p.dart`) or a cloud read-aloud request.
///
/// This began as the crash guard for the native eSpeak NG phonemizer, whose
/// UTF-8 normalization threw a C++ exception (an uncatchable process `abort()`
/// across FFI) on ill-formed input; hence the name. sherpa-onnx 2.0 dropped
/// eSpeak NG, and Kokoro now receives only phonemes Buddy computes in Dart, so
/// that crash is gone. The cleaning still matters: these code units are not
/// readable text, and a cloud request would otherwise carry them to the
/// provider.
///
/// It removes:
///  - **Unpaired UTF-16 surrogates** (U+D800..U+DFFF not in a valid pair) —
///    Dart strings can hold these; they have no well-formed UTF-8 encoding.
///  - **C0/C1 control chars** except tab/newline/CR (incl. NUL).
///  - **Unicode noncharacters** (U+FDD0..U+FDEF and U+FFFE/U+FFFF on every plane).
///  - **Over-long tokens** (> [_kMaxTokenChars]).
///
/// Returns the cleaned string (possibly empty). Callers should then check
/// [hasSpeakable] and SKIP synthesis when it's false.
String hardenForEspeak(String s) => _withoutLongTokens(_withoutUnreadable(s));

/// [s] without the code units [hardenForEspeak] removes, its whitespace runs
/// each one space, trimmed.
String _withoutUnreadable(String s) {
  final units = s.codeUnits;
  final out = StringBuffer();
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    // High surrogate: keep ONLY if immediately followed by a low surrogate.
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (i + 1 < units.length &&
          units[i + 1] >= 0xDC00 &&
          units[i + 1] <= 0xDFFF) {
        final cp = 0x10000 + ((u - 0xD800) << 10) + (units[i + 1] - 0xDC00);
        if (!_isNoncharacter(cp)) {
          out.writeCharCode(u);
          out.writeCharCode(units[i + 1]);
        }
        i++; // consume the low surrogate
      }
      // else: unpaired high surrogate → drop.
      continue;
    }
    // Unpaired low surrogate → drop.
    if (u >= 0xDC00 && u <= 0xDFFF) continue;
    // C0/C1 controls except \t \n \r.
    if ((u <= 0x08) ||
        (u == 0x0B || u == 0x0C) ||
        (u >= 0x0E && u <= 0x1F) ||
        (u >= 0x7F && u <= 0x9F)) {
      // Preserve a space so word boundaries survive control removal.
      out.write(' ');
      continue;
    }
    // BMP noncharacters.
    if (_isNoncharacter(u)) continue;
    out.writeCharCode(u);
  }
  return out.toString().split(RegExp(r'\s+')).join(' ').trim();
}

/// Drops pathologically long tokens (surviving URLs / base64 / hashes) — but
/// ONLY when they aren't real prose. Scripts that don't use spaces (CJK, kana,
/// Thai…) form a single enormous "token" for a whitespace split, so a blanket
/// length cap deleted entire Chinese messages: 720 chars of unspaced Han came
/// back as the empty string, and read-aloud then spoke nothing at all. A token
/// is only noise if it has no speakable letters/ideographs, so URLs, base64
/// and hex digests still go while prose survives (the segmenter bounds its
/// length later anyway).
String _withoutLongTokens(String s) => s
    .split(RegExp(r'\s+'))
    .where((w) => w.length <= _kMaxTokenChars || _isUnspacedScript(w))
    .join(' ')
    .replaceAll(RegExp(r'[ \t]+'), ' ')
    .trim();

/// Whether an over-long whitespace-free run is legitimate prose in a script
/// that doesn't separate words, rather than machine noise.
///
/// Requires a majority of the token to be unspaced-script characters, so a long
/// URL that merely contains one CJK character is still dropped.
bool _isUnspacedScript(String token) {
  var script = 0;
  for (final rune in token.runes) {
    if (
    // CJK ideographs (+ extension A) and compatibility forms.
    (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        // Hiragana / katakana.
        (rune >= 0x3040 && rune <= 0x30FF) ||
        // Hangul syllables.
        (rune >= 0xAC00 && rune <= 0xD7A3) ||
        // Thai, Lao, Khmer, Myanmar — also written without spaces.
        (rune >= 0x0E00 && rune <= 0x0EFF) ||
        (rune >= 0x1000 && rune <= 0x109F) ||
        (rune >= 0x1780 && rune <= 0x17FF) ||
        // CJK punctuation that appears inside such runs.
        (rune >= 0x3000 && rune <= 0x303F) ||
        (rune >= 0xFF00 && rune <= 0xFFEF)) {
      script++;
    }
  }
  return script * 2 > token.runes.length;
}

/// Whether [cp] is a Unicode noncharacter (permanently unassigned; can trip
/// UTF-8 validators). Covers U+FDD0..U+FDEF and U+xFFFE/U+xFFFF on all planes.
bool _isNoncharacter(int cp) {
  if (cp >= 0xFDD0 && cp <= 0xFDEF) return true;
  final low = cp & 0xFFFF;
  return low == 0xFFFE || low == 0xFFFF;
}

/// Whether [s] contains at least one letter or digit, in any script. Used to
/// drop punctuation- and emoji-only fragments that TTS would read literally
/// (e.g. "dot") and to skip synthesis of unspeakable segments. Which scripts a
/// voice can pronounce is checked by the backend (Kokoro gates each segment
/// with `SupportedScripts`), not here: a cloud voice reads them all. Public
/// for reuse/testing.
bool hasSpeakable(String s) => _speakable.hasMatch(s);

final _speakable = RegExp(r'[\p{L}\p{Nd}]', unicode: true);

/// What Chat draws as a formula: what `_LatexSyntax`'s pattern in
/// `lib/ui/widgets/app_markdown.dart` matches, which must stay the same.
/// Block `$$…$$`, or inline `$…$` by KaTeX's currency rule, so prose money is
/// never one: no space or digit after the opening `$`, no space before the
/// closing one and no digit after it.
///
/// Its inline content, `(?:\\.|[^\$])*?` there, is spelled out here a run of
/// backslashes at a time, finding the same matches: there a backslash can be
/// taken alone or with the next character, so a run of them can be split in
/// exponentially many ways, all tried before a match fails ("$env:Path" and
/// sixteen "\\" took 12 s). A run here is taken whole, with the "$" after it
/// escaped or closing in the order that pattern tries them: after an odd run
/// escaped first, after an even one closing first.
final _formula = RegExp(
  r'(\$\$[\s\S]+?\$\$)|(\$(?![\s\d])'
  r'(?:[^\$\\]|(?:\\\\)*\\\$|\\(?:\\\\)*(?=\$)|\\(?:\\\\)*(?![\\$])'
  r'|(?:\\\\)+(?!\\)|\\(?:\\\\)*\\\$)*?'
  r'(?<!\s)\$(?!\d))',
);

/// [_formula] after Markdown's escapes, which Chat's parser takes first: a
/// backslash before ASCII punctuation makes it text, so a "$" after a
/// backslash is a dollar sign and opens no formula, while one after an
/// escaped backslash ("\\") still may.
final _escapeOrFormula = RegExp(r'\\[!-/:-@\[-`{-~]|' + _formula.pattern);

/// Inline code, from a backtick no backslash escapes, as Chat reads it.
final _inlineCode = RegExp(r'(?<!(?:^|[^\\])(?:\\\\)*\\)`[^`]*`');

/// [t] with a * between numbers read as multiplication: " × ", read
/// "times" in English (owner, 2026-11-18, SPEECH-41.2 A).
String _withTimes(String t) {
  t = t.replaceAll(RegExp(r'(?<=\d)\s*\*\s*(?=\d)'), ' × ');
  // A * after a number is multiplication before a signed number, an amount
  // or a bracket too, and so is a × between digits ("2×4"). Spaced on both
  // sides or on neither: a star on a number with a space after it is a
  // footnote's ("$50* (excludes tax)").
  t = t.replaceAll(
    RegExp(r'(?<=\d)(?:\s+\*\s+|\*)(?=[-+\u2212]?\p{Sc}?\d|\()', unicode: true),
    ' × ',
  );
  return t.replaceAll(RegExp(r'(?<=\d)\s*×\s*(?=\d)'), ' × ');
}

/// The marks dropped once pairs are stripped: a run of * that is not inside
/// a word, and any _ left, those inside a word being read as spaces before.
/// A run opens a word's inside only after a letter or digit, with any marks
/// on it: a mark alone, as the VS16 that ends a colour emoji, doesn't
/// ("❤️*a"; SPEECH-43 line 1). That test looks back from the run's first *,
/// so it is made at a * only, never at each of a long run of marks.
final _loneMarks = RegExp(
  r'\*(?<!(?:[\p{L}\p{N}]\p{M}*|\*)\*)\**'
  r'|(?<!\*)\*+(?![\p{L}\p{M}\p{N}*])|_+',
  unicode: true,
);

/// A link or an image, its label (alt text) in group 1. The address may hold
/// balanced parentheses, as CommonMark, which Chat follows, reads it
/// ("wiki/Mercury_(planet)"): ending it at the first ")" read the rest of
/// the address after the label (SPEECH-50 line 1). One with an unbalanced
/// "(" is still taken up to its first ")", as before.
final _link = RegExp(r'!?\[([^\]]*)\]\((?:(?:[^()]|\([^()]*\))*|[^)]*)\)');

/// A bare address as read-aloud skips it: up to whitespace, a "<", a
/// Chinese, Japanese or Korean letter or full-width mark, which Chat shows
/// as the words after it ("官网https://…/，下载…"), or a mark prose joins to
/// the next word, which no address holds unencoded: an en or em dash, an
/// ellipsis, a curly quote or a guillemet ("https://example.com—it is
/// free"; SPEECH-51 line 4). [_withoutBareUrls] then gives back the
/// punctuation after it.
final _bareUrl = RegExp(
  r'https?://[^\s<\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}'
  r'\p{Script=Hangul}\u3000-\u303F\u30FB\u30FC\uFF00-\uFFEF'
  r'\u2013\u2014\u2026\u2018-\u201D\u00AB\u00BB]*',
  unicode: true,
);

/// Marks are a bare address's own only inside it: at its end they are the
/// sentence's, as GFM's autolinks give them back.
const _urlTrailing = '?!.,:;*_~';

/// Replaces each bare address with [mark], leaving the full stop, comma,
/// closing bracket or bold after it, so a sentence end or the words Chat
/// shows after an address are read (SPEECH-48). A ")" stays with the
/// address only when it closes a "(" inside it ("wiki/Mercury_(planet)").
String _withoutBareUrls(String text, String mark) =>
    text.replaceAllMapped(_bareUrl, (m) {
      final found = m[0]!;
      final start = found.indexOf('://') + 3;
      final opened = '('.allMatches(found).length;
      var closed = ')'.allMatches(found).length;
      var end = found.length;
      while (end > start) {
        final last = found[end - 1];
        if (last == ')' && closed > opened) {
          closed--;
        } else if (!_urlTrailing.contains(last)) {
          break;
        }
        end--;
      }
      // Nothing but marks after the scheme: no address to skip.
      if (end == start) return found;
      return '$mark${found.substring(end)}';
    });

/// Removes non-speakable markup and characters so the synthesizer doesn't read
/// out "#", "asterisk", stray symbols, formulas or URLs, and drops what no
/// voice can read ([hardenForEspeak]): its code units first, its over-long
/// tokens once links are their labels. Exposed for reuse/testing.
String sanitizeForSpeech(String raw) {
  // The long-token cap waits until links and URLs are reduced: a link's
  // address would count in its token, and its label, or a whole paragraph
  // of Chinese around it, would go with the address (SPEECH-44).
  var t = _withoutUnreadable(raw);
  // Fenced code blocks -> drop entirely (in case a fragment slips through).
  t = t.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  // Inline code, bare URLs and formulas leave a mark of their own until
  // emphasis is stripped, so bold around them ("**`npm install`**") still
  // pairs up, and read as a space after. Noncharacters: none is left past
  // hardenForEspeak.
  const code = '\uFDD0';
  const url = '\uFDD1';
  const formula = '\uFDD2';
  // Markdown's escapes ("\*", "\_", "\[", "1\.", "\$"): Chat shows the mark
  // without its backslash, as text, never as markup (SPEECH-45 line 1). Each
  // leaves this mark until the markup is stripped, then is its mark again,
  // read as that mark is in text: "5 \* 3" as "5 × 3", "snake\_case" as
  // "snake case", a lone "\*" not at all. Nothing in between drops a mark.
  const escape = '\uFDD3';
  final escaped = <String>[];
  t = t.replaceAll(_inlineCode, code);
  // Images/links: keep the link/alt text, drop the URL + markup.
  t = t.replaceAllMapped(_link, (m) => m.group(1) ?? '');
  // Citation indices the model inlines from web search, e.g. "[2]", "[5, 9]",
  // "[3-5]" — brackets containing ONLY digits/commas/spaces/hyphens. Dropped so
  // TTS doesn't read "bracket two". (Runs AFTER link handling so "[text](url)"
  // link labels are preserved.) A space keeps word spacing (" foo [2]." → " foo .").
  t = t.replaceAll(RegExp(r'\[\s*\d[\d,\s-]*\]'), '');
  // Bare URLs, short of the punctuation or the * that may close bold after
  // one.
  t = _withoutBareUrls(t, url);
  t = _withoutLongTokens(t);
  // What Chat draws as a formula is left out, as code and tables are: its
  // TeX source is no reading of it (owner, 2026-11-18, SPEECH-41.1 A). A
  // lone "$$" is drawn as text, and stays.
  t = t.replaceAllMapped(_escapeOrFormula, (m) {
    final match = m[0]!;
    if (match.startsWith(r'\')) {
      escaped.add(match.substring(1));
      return escape;
    }
    return match == r'$$' ? match : formula;
  });
  // Heading/blockquote/list markers at line starts.
  t = t.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '');
  t = t.replaceAll(RegExp(r'^\s{0,3}>\s?', multiLine: true), '');
  t = t.replaceAll(RegExp(r'^\s{0,3}([-*+]|\d+[.)])\s+', multiLine: true), '');
  // Preserve multiplication and identifiers, stripping only paired emphasis
  // that opens at a word's start. A * pair may close inside a word
  // ("**API**s"), a _ pair only at a word's end: "a*b", "snake_case" and
  // "имя_файла" are words. For _, a letter of any script is a word's.
  t = _withTimes(t);
  t = stripEmphasisPairs(t);
  t = t.replaceAllMapped(RegExp(r'~~(.+?)~~'), (m) => m.group(1)!);
  if (escaped.isNotEmpty) {
    var next = 0;
    t = t.replaceAllMapped(
      escape,
      (_) => next < escaped.length ? escaped[next++] : '',
    );
    t = _withTimes(t);
  }
  t = t.replaceAll(
    RegExp(r'(?<=[\p{L}\p{M}\p{N}_])_(?=[\p{L}\p{M}\p{N}_])', unicode: true),
    ' ',
  );
  // A * or _ no pair took (a footnote's star, unfinished bold, "a * b") is
  // dropped, as Kokoro drops it: a voice saying "asterisk" is never what a
  // reply meant. A * inside a word ("a*b", "2*x") stays as before (owner,
  // 2026-11-18, SPEECH-41.3 A). Read as a space, which keeps the words
  // beside it apart as Kokoro does; a * a URL ended with goes with it, as
  // before.
  t = t.replaceAll(_loneMarks, ' ');
  t = t.replaceAll(RegExp('[$code$url$formula]'), ' ');
  // Table pipes.
  t = t.replaceAll('|', ' ');
  // Emoji + pictographic symbols + misc dingbats.
  t = t.replaceAll(
    RegExp(
      r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2190}-\u{21FF}\u{2B00}-\u{2BFF}\u{FE00}-\u{FE0F}\u{1F1E6}-\u{1F1FF}]',
      unicode: true,
    ),
    '',
  );
  // Collapse whitespace.
  t = t.replaceAll(RegExp(r'[ \t]+'), ' ');
  t = t.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  // Clean up dangling punctuation left by stripped inline elements (e.g. an
  // inline `code` removed from "Then run `x`." leaves "Then run ." — the space
  // before the period makes TTS read "dot"). Remove spaces before terminators,
  // collapse repeats, and drop orphaned punctuation runs.
  t = t.replaceAllMapped(RegExp(r'\s+([.,;:!?])'), (m) => m.group(1)!);
  t = t.replaceAllMapped(RegExp(r'([.,;:!?])\1+'), (m) => m.group(1)!);
  t = t.replaceAllMapped(
    RegExp(r'(^|[\n ])[.,;:]+(?=[\n ]|$)'),
    (m) => m.group(1)!,
  );
  t = t.replaceAll(RegExp(r'[ \t]+'), ' ');
  return t.trim();
}

/// [text] with its paired emphasis stripped, as [sanitizeForSpeech] reads
/// it: each match of this pattern (unicode) left as its group 2 or 4, again
/// and again until nothing changes. Public for testing.
///
/// ```
/// (?<![\w*])(\*\*\*|\*\*|\*)(?=\S)(.+?)
///   (?:(?<=\w)\1(?!\*)|(?<=\S)\1(?![\w*]))
/// |(?<![\p{L}\p{M}\p{N}_*])(___|__|_)(?=\S)(.+?)(?<=\S)\3
///   (?![\p{L}\p{M}\p{N}_*])
/// ```
///
/// Applied as a pattern, it took quadratic time: a mark nothing closed
/// searched the rest of its line again on every pass ("é*b " 10,000 times
/// took 27 s), and each nested pair took a pass of its own. A pair never
/// spans lines, so each line is stripped alone here: it keeps where a run of
/// one, two or three marks may open a pair and where it may close one, a
/// pass takes its pairs from them, and stripping a pair changes only what
/// lies beside its marks.
String stripEmphasisPairs(String text) {
  if (!text.contains('*') && !text.contains('_')) return text;
  final classes = <int, int>{};
  final out = StringBuffer();
  var start = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    // What "." doesn't match: the line terminators.
    if (unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029) {
      out
        ..write(_EmphasisLine(text.substring(start, i), classes).stripped())
        ..writeCharCode(unit);
      start = i + 1;
    }
  }
  out.write(_EmphasisLine(text.substring(start), classes).stripped());
  return out.toString();
}

/// A character's classes in [stripEmphasisPairs]'s pattern: `\s`, `\w`, and
/// `[\p{L}\p{M}\p{N}_*]`.
const _space = 1, _word = 2, _letter = 4;

final _spaceChar = RegExp(r'\s', unicode: true);
final _wordChar = RegExp(r'\w', unicode: true);
final _letterChar = RegExp(r'[\p{L}\p{M}\p{N}_*]', unicode: true);

int _classesOf(int codePoint) {
  final char = String.fromCharCode(codePoint);
  return (_spaceChar.hasMatch(char) ? _space : 0) |
      (_wordChar.hasMatch(char) ? _word : 0) |
      (_letterChar.hasMatch(char) ? _letter : 0);
}

final _asciiClasses = [for (var c = 0; c < 0x80; c++) _classesOf(c)];

/// One line of [stripEmphasisPairs]'s text, stripped pass by pass.
class _EmphasisLine {
  _EmphasisLine(this.text, this._classes);

  final String text;

  /// [_classesOf] the text's characters past ASCII, as found.
  final Map<int, int> _classes;

  /// The characters left, linked by index; -1 ends the line.
  late final List<int> _next;
  late final List<int> _previous;
  var _first = 0;
  late final List<bool> _gone;

  /// Per character, bit 3k + n - 1 when a run of n marks k (0 is *, 1 is _)
  /// may open a pair there, and that bit + 6 when it may close one.
  late final List<int> _can;

  /// The characters with each bit of [_can], as keys.
  late final _at = List.generate(12, (_) => SplayTreeMap<int, void>());

  String stripped() {
    if (!text.contains('*') && !text.contains('_')) return text;
    final length = text.length;
    _next = [for (var i = 1; i <= length; i++) i < length ? i : -1];
    _previous = [for (var i = 0; i < length; i++) i - 1];
    _gone = List.filled(length, false);
    _can = List.filled(length, 0);
    for (var i = 0; i < length; i++) {
      _update(i);
    }
    while (true) {
      // One pass: from the start, the first pair, then the first after it.
      // Every pair is found in the line as the pass found it.
      final pairs = <(int, int, int)>[];
      for (var from = _first; from >= 0;) {
        final pair = _pairFrom(from);
        if (pair == null) break;
        pairs.add(pair);
        from = _after(pair.$3, pair.$2);
      }
      if (pairs.isEmpty) break;
      final cuts = <int>[];
      for (final (opener, marks, closer) in pairs) {
        cuts
          ..add(_cut(opener, marks))
          ..add(_cut(closer, marks));
      }
      // A run's bits read at most two characters before it and four from
      // its start.
      for (final cut in cuts) {
        var before = cut;
        while (before >= 0 && _gone[before]) {
          before = _previous[before];
        }
        var after = cut;
        while (after >= 0 && _gone[after]) {
          after = _next[after];
        }
        for (var i = 0; before >= 0 && i < 5; i++) {
          _update(before);
          before = _previous[before];
        }
        for (var i = 0; after >= 0 && i < 5; i++) {
          _update(after);
          after = _next[after];
        }
      }
    }
    final out = <int>[];
    for (var i = _first; i >= 0; i = _next[i]) {
      out.add(text.codeUnitAt(i));
    }
    return String.fromCharCodes(out);
  }

  /// The first pair the pattern matches from [from]: its opening run, the
  /// run's length and its closing run.
  (int, int, int)? _pairFrom(int from) {
    // Where a run may open a pair, the pair closes at the first place after
    // the run's next character where a run as long may close one. So, of
    // one mark and length, the runs that open a pair are the first ones.
    var opener = -1;
    for (var bit = 0; bit < 6; bit++) {
      final at = _at[bit].firstKeyAfter(from - 1);
      if (at == null || (opener >= 0 && at >= opener)) continue;
      final closers = _at[bit + 6];
      if (closers.isNotEmpty && closers.lastKey()! > _after(at, bit % 3 + 1)) {
        opener = at;
      }
    }
    if (opener < 0) return null;
    final mark = text.codeUnitAt(opener) == 0x2A ? 0 : 1;
    for (var marks = 3; marks >= 1; marks--) {
      final bit = 3 * mark + marks - 1;
      if (_can[opener] & (1 << bit) == 0) continue;
      final closer = _at[bit + 6].firstKeyAfter(_after(opener, marks));
      if (closer != null) return (opener, marks, closer);
    }
    return null;
  }

  /// The character [count] after [at], or -1.
  int _after(int at, int count) {
    var i = at;
    for (var n = 0; n < count && i >= 0; n++) {
      i = _next[i];
    }
    return i;
  }

  /// Takes out the [count] characters from [at], and returns [at].
  int _cut(int at, int count) {
    var i = at;
    for (var n = 0; n < count; n++) {
      final next = _next[i];
      final previous = _previous[i];
      if (previous >= 0) {
        _next[previous] = next;
      } else {
        _first = next;
      }
      if (next >= 0) _previous[next] = previous;
      _gone[i] = true;
      _set(i, 0);
      i = next;
    }
    return at;
  }

  /// Reads [at]'s bits again from the characters around it.
  void _update(int at) {
    final mark = switch (text.codeUnitAt(at)) {
      0x2A => 0,
      0x5F => 1,
      _ => -1,
    };
    if (mark < 0) return;
    var bits = 0;
    final before = _codePointBefore(at);
    final previous = before < 0 ? 0 : _classOf(before);
    var last = at;
    for (var marks = 1; marks <= 3; marks++) {
      if (marks > 1) {
        last = _next[last];
        if (last < 0 || text.codeUnitAt(last) != text.codeUnitAt(at)) break;
      }
      final after = _next[last];
      // A line's end reads as the line terminator after it: a space.
      final following = after < 0 ? _space : _classOf(_codePointAt(after));
      final opens =
          (before < 0 ||
              (mark == 0
                  ? (previous & _word) == 0 && before != 0x2A
                  : (previous & _letter) == 0)) &&
          (following & _space) == 0;
      final closes =
          before >= 0 &&
          (mark == 0
              ? (after < 0 || text.codeUnitAt(after) != 0x2A) &&
                    ((previous & _word) != 0 ||
                        (previous & _space) == 0 && (following & _word) == 0)
              : (previous & _space) == 0 && (following & _letter) == 0);
      if (opens) bits |= 1 << (3 * mark + marks - 1);
      if (closes) bits |= 1 << (6 + 3 * mark + marks - 1);
    }
    _set(at, bits);
  }

  void _set(int at, int bits) {
    final changed = _can[at] ^ bits;
    if (changed == 0) return;
    for (var bit = 0; bit < 12; bit++) {
      if (changed & (1 << bit) == 0) continue;
      if (bits & (1 << bit) != 0) {
        _at[bit][at] = null;
      } else {
        _at[bit].remove(at);
      }
    }
    _can[at] = bits;
  }

  int _classOf(int codePoint) => codePoint < 0x80
      ? _asciiClasses[codePoint]
      : (_classes[codePoint] ??= _classesOf(codePoint));

  /// The code point before [at] as the pattern reads it, or -1.
  int _codePointBefore(int at) {
    final i = _previous[at];
    if (i < 0) return -1;
    final unit = text.codeUnitAt(i);
    final j = _previous[i];
    if (unit >= 0xDC00 && unit <= 0xDFFF && j >= 0) {
      final lead = text.codeUnitAt(j);
      if (lead >= 0xD800 && lead <= 0xDBFF) {
        return 0x10000 + ((lead - 0xD800) << 10) + (unit - 0xDC00);
      }
    }
    return unit;
  }

  /// The code point at [at] as the pattern reads it.
  int _codePointAt(int at) {
    final unit = text.codeUnitAt(at);
    final i = _next[at];
    if (unit >= 0xD800 && unit <= 0xDBFF && i >= 0) {
      final trail = text.codeUnitAt(i);
      if (trail >= 0xDC00 && trail <= 0xDFFF) {
        return 0x10000 + ((unit - 0xD800) << 10) + (trail - 0xDC00);
      }
    }
    return unit;
  }
}

/// Splits [s] into bounded pieces, preferring word boundaries. Oversized
/// unspaced CJK text is rune-wrapped without cutting surrogate pairs.
/// Hard-wraps [s] at word boundaries. This is now only a SAFETY VALVE for text
/// with no sentence terminator at all (run-on paragraphs, stripped tables,
/// pasted logs) — real sentences are kept whole by the callers, because a
/// mid-sentence cut is audible as a gap between two adjacent words.
List<String> _hardWrap(String s, int max) {
  final out = <String>[];
  final words = s.split(' ');
  var buf = StringBuffer();

  void flush() {
    final value = buf.toString().trim();
    if (value.isNotEmpty) out.add(value);
    buf = StringBuffer();
  }

  Iterable<String> boundedPieces(String word) sync* {
    if (word.length <= max) {
      yield word;
      return;
    }
    var piece = StringBuffer();
    for (final rune in word.runes) {
      final character = String.fromCharCode(rune);
      if (piece.isNotEmpty && piece.length + character.length > max) {
        yield piece.toString();
        piece = StringBuffer();
      }
      piece.write(character);
    }
    if (piece.isNotEmpty) yield piece.toString();
  }

  for (final w in words) {
    for (final piece in boundedPieces(w)) {
      final separator = buf.isEmpty ? 0 : 1;
      if (buf.isNotEmpty && buf.length + separator + piece.length > max) {
        flush();
      }
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(piece);
      if (buf.length == max) flush();
    }
  }
  flush();
  return out;
}
