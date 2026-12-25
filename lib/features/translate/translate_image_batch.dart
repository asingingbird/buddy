import 'dart:convert';
import 'dart:math' as math;

import '../../services/ocr/ocr_document.dart';
import '../../services/ocr/ocr_text_group.dart';
import '../../services/ocr/ocr_text_role.dart' show isOcrCjkRune;

// Only standalone blocks: tag-like text inside a JSON translation is content.
final _inlineThinking = RegExp(
  r'(^|\n)\s*<think>.*?</think>',
  dotAll: true,
  caseSensitive: false,
);

// The wire format of one image-translation batch (design §5.11): blocks of
// OCR lines go out, each line under its own id; units of consecutive lines of
// one block come back. Ids, never array positions, map a reply back, so a
// dropped, renamed or reordered unit costs only its own lines.

/// The role's name in saved image history (`OcrBox.toJson`). Written out
/// explicitly (not `.name`), so renaming a Dart enum value cannot change
/// what history already holds.
String ocrTextRoleWire(OcrTextRole role) => switch (role) {
  OcrTextRole.label => 'label',
  OcrTextRole.button => 'button',
  OcrTextRole.paragraph => 'paragraph',
  OcrTextRole.metadata => 'metadata',
  OcrTextRole.code => 'code',
};

/// Lines OCR reads with less confidence keep their original text: they are
/// neither translated nor painted over (IMG-4 A, owner, 2026-11-21). Lines
/// read correctly measured at least 0.966; junk from tiny or turned text at
/// most 0.64.
const double kOcrSureConfidence = 0.8;

/// Output tokens an image batch asks for when the picked model sets no output
/// limit. Batches ask for no reasoning (IMG-2, owner, 2026-11-21), which
/// lowers Buddy's own default from 8,192 to 4,096 tokens; a batch of long CJK
/// paragraphs needs more than that. A limit the model sets wins.
const int kImageBatchOutputTokens = 8192;

/// Default cap on how many OCR lines travel in one translation request.
///
/// A screenshot with many small labels can hold far more lines than one
/// request should carry: past a certain count the model's attention per line
/// degrades, and one bad reply costs more. A batch that fails or replies
/// badly costs only its own lines, not the whole image.
const int kMaxTranslationLinesPerBatch = 40;

/// Default cap on the characters of line text one translation request
/// carries, whatever its line count: a few long lines can outgrow a token
/// budget too. Chosen to fit an on-device model's small context window
/// alongside the system prompt and the reply.
const int kMaxTranslationCharsPerBatch = 4000;

/// The caps one image request takes for a model with [contextWindow] and
/// [maxOutputTokens] tokens, each 0 when unknown (review 2026-11-23): the
/// default [kMaxTranslationLinesPerBatch] lines and
/// [kMaxTranslationCharsPerBatch] characters, scaled down where the reply
/// would not fit in half the output limit (8,192 tokens when the model sets
/// none), or the system prompt, the request and the reply in three quarters
/// of the context window; never under 8 lines and 600 characters. A model
/// with room for more gets no more: smaller requests come back sooner, the
/// picture shows each as it comes, and one that fails costs fewer lines.
///
/// In tokens, a request's line text is taken as a quarter of its
/// [requestCharsOf] count, with 8 more a line for its id; the reply's text
/// as twice that, with 12 more a unit for its keys; the system prompt as
/// 600.
({int lines, int chars}) imageBatchLimits({
  int contextWindow = 0,
  int maxOutputTokens = 0,
}) {
  const lines = kMaxTranslationLinesPerBatch;
  const chars = kMaxTranslationCharsPerBatch;
  const reply = chars / 2 + 12 * lines;
  const request = chars / 4 + 8 * lines;
  final output = maxOutputTokens > 0
      ? maxOutputTokens
      : kImageBatchOutputTokens;
  var scale = math.min(1.0, output / 2 / reply);
  if (contextWindow > 0) {
    scale = math.min(scale, (contextWindow * 0.75 - 600) / (request + reply));
  }
  return (
    lines: math.max(8, (lines * scale).floor()),
    chars: math.max(600, (chars * scale).floor()),
  );
}

/// One unit of a chain's translation (design §5.11): consecutive [lines] of
/// [chain] that the model read as one sentence, item or label, its
/// translation [text], and whether the model marked it a [heading]
/// (IMG-12 B). Its first and last lines are lines OCR is sure of; a line
/// between them may be one it is unsure of, sent with no text, whose place
/// the translation covers but whose text never counts as the unit's.
typedef TranslatedUnit = ({
  OcrTextGroup chain,
  List<OcrTextLine> lines,
  String text,
  bool heading,
});

/// Whether OCR is sure enough of [line] to send its text (IMG-4 A).
bool isSureOcrLine(OcrTextLine line) => line.confidence >= kOcrSureConfidence;

/// The request for [chains]: each a block of its lines, top to bottom, as
/// `[id, text]`; a line OCR is unsure of as `[id, null]`, its place kept so
/// the sentence around it is not cut in two, its text never sent (IMG-4 A;
/// review 2026-11-23).
String encodeTranslationChains(List<OcrTextGroup> chains) => jsonEncode([
  for (final chain in chains)
    {
      'block': chain.id,
      'lines': [
        for (final line in chain.lines)
          [line.id, isSureOcrLine(line) ? line.text : null],
      ],
    },
]);

/// [chains] split where one holds more than [maxLines] lines, so that no
/// batch outgrows its cap; the pieces keep the chain's region and gain
/// `-2`, `-3` … ids. Each piece ends at the last sentence end among its
/// last eight lines, where there is one (review 2026-11-23): the pieces go
/// in different requests, so a cut mid-sentence left the model half of it
/// in each.
List<OcrTextGroup> splitLongChains(
  List<OcrTextGroup> chains, {
  int maxLines = kMaxTranslationLinesPerBatch,
}) {
  final out = <OcrTextGroup>[];
  for (final chain in chains) {
    if (chain.lines.length <= maxLines) {
      out.add(chain);
      continue;
    }
    var start = 0, piece = 1;
    while (start < chain.lines.length) {
      final end = _pieceEnd(chain.lines, start, maxLines);
      out.add(
        OcrTextGroup(
          id: piece == 1 ? chain.id : '${chain.id}-$piece',
          regionId: chain.regionId,
          role: chain.role,
          lines: chain.lines.sublist(start, end),
          regionRect: chain.regionRect,
        ),
      );
      start = end;
      piece++;
    }
  }
  return out;
}

/// Where the piece of [lines] from [start] ends: at most [maxLines] on, at
/// the last line among its last eight that ends a sentence, else at the
/// cap.
int _pieceEnd(List<OcrTextLine> lines, int start, int maxLines) {
  final cap = start + maxLines;
  if (cap >= lines.length) return lines.length;
  for (var end = cap; end > cap - 8 && end > start + 1; end--) {
    if (_endsSentence.hasMatch(lines[end - 1].text.trimRight())) return end;
  }
  return cap;
}

final _endsSentence = RegExp(r'[.!?。！？…；;：:]["”’»」』)）]*$');

/// Whether [b] lies under [a], overlapping it side to side.
bool _under(OcrTextLine a, OcrTextLine b) =>
    b.y >= a.y + a.h / 2 && math.min(a.right, b.right) > math.max(a.x, b.x);

/// What [line] costs a request against [kMaxTranslationCharsPerBatch]: the
/// text sent (a placeholder's none), each Han, Kana or Hangul character
/// counting three, since such text takes a token or more a character where
/// English takes one for about four (review 2026-11-23).
int requestCharsOf(OcrTextLine line) {
  if (!isSureOcrLine(line)) return 0;
  var n = 0;
  for (final rune in line.text.runes) {
    n += isOcrCjkRune(rune) ? 3 : 1;
  }
  return n;
}

/// [chains] in batches of at most [maxLines] lines and [maxChars] characters
/// of line text as [requestCharsOf] counts them, whichever fills first;
/// chains are never split here (see
/// [splitLongChains]), and a chain over [maxChars] alone gets a batch of its
/// own. Order is kept within and across batches.
List<List<OcrTextGroup>> batchChainsByLimits(
  List<OcrTextGroup> chains, {
  int maxLines = kMaxTranslationLinesPerBatch,
  int maxChars = kMaxTranslationCharsPerBatch,
}) {
  final batches = <List<OcrTextGroup>>[];
  var current = <OcrTextGroup>[];
  var lines = 0, chars = 0;
  for (final chain in chains) {
    final n = chain.lines.length;
    final c = chain.lines.fold(0, (sum, l) => sum + requestCharsOf(l));
    if (current.isNotEmpty && (lines + n > maxLines || chars + c > maxChars)) {
      batches.add(current);
      current = [];
      lines = chars = 0;
    }
    current.add(chain);
    lines += n;
    chars += c;
  }
  if (current.isNotEmpty) batches.add(current);
  return batches;
}

/// What a reply to [encodeTranslationChains] gave: its usable [units], in
/// the reply's order, and how many lines OCR is sure of they cover. A line
/// no usable unit covers keeps its original text in the picture.
typedef ChainTranslationResult = ({
  List<TranslatedUnit> units,
  int translatedLines,
});

/// Maps a `[{"ids":[…],"t":"…"}]` reply onto [chains]. A unit is used only
/// when its ids are lines of one chain, in order, consecutive but for lines
/// OCR is unsure of, none of them in an earlier unit, at least one of them
/// sure, and its translation is text: anything else is skipped alone, so
/// one bad unit never moves a translation onto other lines. It may run on
/// from a chain's last line into the first of the next chain of its
/// region, under it in its column, where geometry cut a sentence. Complete standalone reasoning blocks are removed, and fences or
/// prose around the array are tolerated, as for the old format.
///
/// What a model writes differently is read too (review 2026-11-23): units
/// nested in a reply shaped like the request's blocks, `"text"` or
/// `"translation"` for `"t"`, a translation given as a list of lines, and a
/// single id given as a string. A reply that is not valid JSON (cut off at
/// the output limit, a stray quote or comma, a note after it with a "]")
/// still gives each complete unit it holds.
ChainTranslationResult parseChainTranslations(
  String raw,
  List<OcrTextGroup> chains,
) {
  raw = raw.replaceAll(_inlineThinking, '');
  final where = <String, (int, int)>{
    for (final (c, chain) in chains.indexed)
      for (final (k, line) in chain.lines.indexed) line.id: (c, k),
  };
  final used = <String>{};
  final units = <TranslatedUnit>[];
  var translatedLines = 0;
  for (final o in _replyUnits(raw)) {
    final rawIds = o['ids'];
    final ids = rawIds is String ? [rawIds] : rawIds;
    final t = _translationOf(o);
    if (ids is! List || ids.isEmpty || t == null) continue;
    final first = ids.first;
    if (first is! String || where[first] == null) continue;
    final (c, k) = where[first]!;
    // In order and consecutive but for lines OCR is unsure of, which a unit
    // may step over or name (review 2026-11-23), in one chain, or running
    // on from the end of one into the start of the next of its region, in
    // its column, where geometry cut a sentence in two (review 2026-11-23).
    var ok = true;
    var chain = c, from = k, last = k - 1;
    final spans = <(int, int, int)>[];
    bool unsureFrom(int ch, int a, int b) => [
      for (var i = a; i < b; i++) chains[ch].lines[i],
    ].every((l) => !isSureOcrLine(l));
    for (final id in ids) {
      final at = id is String && !used.contains(id) ? where[id] : null;
      if (at == null) {
        ok = false;
        break;
      }
      if (at.$1 == chain + 1 &&
          chains[at.$1].regionId == chains[chain].regionId &&
          last >= from &&
          unsureFrom(chain, last + 1, chains[chain].lines.length) &&
          unsureFrom(at.$1, 0, at.$2) &&
          _under(chains[chain].lines[last], chains[at.$1].lines[at.$2])) {
        spans.add((chain, from, last));
        chain = at.$1;
        from = at.$2;
        last = at.$2;
        continue;
      }
      if (at.$1 != chain ||
          at.$2 <= last ||
          !unsureFrom(chain, last + 1, at.$2)) {
        ok = false;
        break;
      }
      last = at.$2;
    }
    if (!ok) continue;
    spans.add((chain, from, last));
    // The unit runs from the first line OCR is sure of that it names to the
    // last: an unsure line between them is part of its sentence, covered by
    // its translation; one before or after them keeps its original text.
    final named = [
      for (final (ch, a, b) in spans) ...chains[ch].lines.sublist(a, b + 1),
    ];
    final firstSure = named.indexWhere(isSureOcrLine);
    if (firstSure < 0) continue;
    final lines = named.sublist(
      firstSure,
      named.lastIndexWhere(isSureOcrLine) + 1,
    );
    used.addAll(ids.cast<String>());
    units.add((
      chain: chains[c],
      lines: lines,
      text: t,
      heading: o['h'] == true,
    ));
    translatedLines += lines.where(isSureOcrLine).length;
  }
  return (units: units, translatedLines: translatedLines);
}

/// A unit's translation: its `t`, `text` or `translation`, a string or a
/// list of lines; null when it has none with text.
String? _translationOf(Map<dynamic, dynamic> unit) {
  final t = unit['t'] ?? unit['text'] ?? unit['translation'];
  final text = switch (t) {
    final String s => s,
    final List<dynamic> lines when lines.every((l) => l is String) =>
      lines.cast<String>().join('\n'),
    _ => null,
  };
  final trimmed = text?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// Whether [o] is a unit: ids and a translation under any of its names.
bool _isUnit(Map<dynamic, dynamic> o) =>
    o.containsKey('ids') &&
    (o.containsKey('t') ||
        o.containsKey('text') ||
        o.containsKey('translation'));

/// Every unit in [node], at any depth, in order.
List<Map<dynamic, dynamic>> _unitsIn(Object? node) => switch (node) {
  final Map<dynamic, dynamic> o when _isUnit(o) => [o],
  final Map<dynamic, dynamic> o => [for (final v in o.values) ..._unitsIn(v)],
  final List<dynamic> list => [for (final v in list) ..._unitsIn(v)],
  _ => const [],
};

/// The units of [raw]: of its array when that is valid JSON, else of each
/// complete object it holds, innermost first.
List<Map<dynamic, dynamic>> _replyUnits(String raw) {
  final start = raw.indexOf('[');
  final end = raw.lastIndexOf(']');
  if (start >= 0 && end > start) {
    try {
      return _unitsIn(jsonDecode(raw.substring(start, end + 1)));
    } on FormatException {
      // Salvaged below.
    }
  }
  return [
    for (final piece in _completeObjects(raw))
      if (_decodeOrNull(piece) case final Map<dynamic, dynamic> o
          when _isUnit(o))
        o,
  ];
}

Object? _decodeOrNull(String json) {
  try {
    return jsonDecode(json);
  } on FormatException {
    return null;
  }
}

/// Each `{…}` of [raw] whose braces close, outside JSON strings, in the
/// order they close.
Iterable<String> _completeObjects(String raw) sync* {
  final opens = <int>[];
  var inString = false;
  var escaped = false;
  for (var i = 0; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (c == 0x5c) {
        escaped = true;
      } else if (c == 0x22) {
        inString = false;
      }
    } else if (c == 0x22) {
      inString = true;
    } else if (c == 0x7b) {
      opens.add(i);
    } else if (c == 0x7d && opens.isNotEmpty) {
      yield raw.substring(opens.removeLast(), i + 1);
    }
  }
}

/// The lines of [batch] OCR is sure of that no unit of [units] covers, one
/// chain for each run of them in a chain (unsure lines between them kept as
/// placeholders), each keeping its chain's region and role: what is sent
/// once more when a reply left lines out or was cut off (review
/// 2026-11-23).
List<OcrTextGroup> uncoveredChains(
  List<OcrTextGroup> batch,
  Iterable<TranslatedUnit> units,
) {
  final covered = {
    for (final unit in units)
      for (final line in unit.lines) line.id,
  };
  final out = <OcrTextGroup>[];
  for (final chain in batch) {
    var run = <OcrTextLine>[];
    void flush() {
      while (run.isNotEmpty && !isSureOcrLine(run.last)) {
        run.removeLast();
      }
      if (run.isEmpty) return;
      out.add(
        OcrTextGroup(
          id: '${chain.id}.${out.length}',
          regionId: chain.regionId,
          role: chain.role,
          lines: run,
          regionRect: chain.regionRect,
        ),
      );
      run = <OcrTextLine>[];
    }

    for (final line in chain.lines) {
      if (covered.contains(line.id)) {
        flush();
      } else if (isSureOcrLine(line) || run.isNotEmpty) {
        run.add(line);
      }
    }
    flush();
  }
  return out;
}

/// Whether [units] tell only lines of [batch]: units kept from an earlier
/// run are reused only for the batch they were told for (a model whose
/// limits changed batches a picture anew).
bool unitsWithinBatch(
  Iterable<TranslatedUnit> units,
  List<OcrTextGroup> batch,
) {
  final ids = {
    for (final chain in batch)
      for (final line in chain.lines) line.id,
  };
  return units.every((u) => u.lines.every((l) => ids.contains(l.id)));
}

/// Whether [units] tell the lines of [batch] OCR is sure of, every one,
/// and no other line: units kept from an earlier run are reused only for
/// the same lines (a model whose limits changed batches a picture anew).
bool unitsTellBatch(Iterable<TranslatedUnit> units, List<OcrTextGroup> batch) =>
    unitsWithinBatch(units, batch) && uncoveredChains(batch, units).isEmpty;

/// [units] in [batch]'s reading order: by chain, then line.
List<TranslatedUnit> unitsInReadingOrder(
  List<OcrTextGroup> batch,
  Iterable<TranslatedUnit> units,
) {
  final at = <String, (int, int)>{
    for (final (c, chain) in batch.indexed)
      for (final (k, line) in chain.lines.indexed) line.id: (c, k),
  };
  int order(TranslatedUnit u) {
    final (c, k) = at[u.lines.first.id] ?? (batch.length, 0);
    return c * 1000000 + k;
  }

  return [...units]..sort((a, b) => order(a).compareTo(order(b)));
}
