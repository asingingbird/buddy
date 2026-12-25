// Dart adaptation of the English 510-phoneme waterfall in `KPipeline`
// (`en_tokenize`, `waterfall_last`, `tokens_to_ps`) in
// hexgrad/kokoro/kokoro/pipeline.py at dfb907a02bba8152ca444717ca5d78747ccb4bec
// (Kokoro 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/core/kokoro_frontend.dart (Apache-2.0).
//
// Modifications: works on Buddy's rendered phoneme pieces; a piece longer
// than the limit is split at its spaces (or hard-split) instead of
// truncated, so no phoneme is ever lost.

/// Kokoro's per-inference phoneme limit.
const int maxPhonemeCodePoints = 510;

/// One rendered token: phonemes plus whether a space follows.
typedef PhonemePiece = ({String phonemes, bool space});

/// Groups [pieces] into chunks of at most [maxPhonemeCodePoints] code points,
/// splitting at the last sentence punctuation, then `:`/`;`, then `,`/`—`
/// that leaves a short enough remainder, else before the overflowing piece.
List<String> chunkPieces(List<PhonemePiece> pieces) {
  final output = <String>[];
  var pending = <PhonemePiece>[];
  var count = 0;
  for (final piece in _withinLimit(pieces)) {
    var next = _render(piece);
    final nextCount = count + _length(next.trimRight());
    if (nextCount > maxPhonemeCodePoints) {
      final splitAt = _waterfallLast(pending, nextCount);
      _append(output, pending.sublist(0, splitAt));
      pending = pending.sublist(splitAt);
      count = _length(_join(pending));
      if (pending.isEmpty) {
        next = next.trimLeft();
      }
    }
    pending.add(piece);
    count += _length(next);
  }
  if (pending.isNotEmpty) {
    _append(output, pending);
  }
  return output;
}

int _waterfallLast(List<PhonemePiece> pending, int nextCount) {
  for (final boundaries in _waterfall) {
    int? boundary;
    for (var index = pending.length - 1; index >= 0; index--) {
      if (boundaries.contains(pending[index].phonemes)) {
        boundary = index;
        break;
      }
    }
    if (boundary == null) {
      continue;
    }
    var splitAt = boundary + 1;
    if (splitAt < pending.length &&
        _bumps.contains(pending[splitAt].phonemes)) {
      splitAt++;
    }
    final prefix = _length(_join(pending.sublist(0, splitAt)));
    if (nextCount - prefix <= maxPhonemeCodePoints) {
      return splitAt;
    }
  }
  return pending.length;
}

void _append(List<String> output, List<PhonemePiece> pieces) {
  final phonemes = _join(pieces);
  if (phonemes.isEmpty) {
    return;
  }
  // Counting above is Kokoro's approximation; guarantee the hard limit.
  final runes = phonemes.runes.toList(growable: false);
  for (var start = 0; start < runes.length; start += maxPhonemeCodePoints) {
    final end = start + maxPhonemeCodePoints < runes.length
        ? start + maxPhonemeCodePoints
        : runes.length;
    final chunk = String.fromCharCodes(runes, start, end).trim();
    if (chunk.isNotEmpty) {
      output.add(chunk);
    }
  }
}

/// Splits any piece over the limit at its spaces, hard-splitting a single
/// over-long word.
Iterable<PhonemePiece> _withinLimit(List<PhonemePiece> pieces) sync* {
  for (final piece in pieces) {
    if (_length(piece.phonemes) <= maxPhonemeCodePoints) {
      yield piece;
      continue;
    }
    final words = piece.phonemes.split(' ');
    for (var index = 0; index < words.length; index++) {
      final runes = words[index].runes.toList(growable: false);
      final last = index == words.length - 1;
      for (var start = 0; start < runes.length; start += maxPhonemeCodePoints) {
        final end = start + maxPhonemeCodePoints < runes.length
            ? start + maxPhonemeCodePoints
            : runes.length;
        yield (
          phonemes: String.fromCharCodes(runes, start, end),
          space: end == runes.length && (!last || piece.space),
        );
      }
    }
  }
}

String _render(PhonemePiece piece) =>
    piece.space ? '${piece.phonemes} ' : piece.phonemes;

String _join(List<PhonemePiece> pieces) => pieces.map(_render).join().trim();

int _length(String value) => value.runes.length;

const List<Set<String>> _waterfall = <Set<String>>[
  <String>{'!', '.', '?', '…'},
  <String>{':', ';'},
  <String>{',', '—'},
];
const Set<String> _bumps = <String>{')', '”'};
