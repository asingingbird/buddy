import 'dart:math' as math;

import 'ocr_document.dart';

/// Conservative, fully local cleanup of PP-OCRv6 output for dense UI
/// screenshots. It removes only detections that carry no translatable content:
///
/// * duplicate detections of the *same* on-screen text (identical normalized
///   text plus strong geometric overlap), and
/// * isolated tiny single-glyph detections that are decorative icons.
///
/// Everything else is preserved byte-for-byte: raw text, ids, geometry, reading
/// order and region structure. There is no spelling correction, no dictionary
/// substitution, no fuzzy text matching and no confidence thresholding, so URLs,
/// paths, code, numbers, currency, punctuation and CJK always survive.
class UiOcrCleanup {
  const UiOcrCleanup._();

  /// Minimum intersection-over-union for two identical texts to be one
  /// detection rather than two repetitions of the same label on screen.
  static const _duplicateIou = 0.5;

  /// A smaller box almost entirely inside a larger one with identical text is
  /// the same detection even when the union makes the IoU look modest.
  static const _duplicateContainment = 0.85;

  /// A glyph may only be considered icon noise when its area is far below the
  /// document's median line area.
  static const _iconAreaRatio = 0.35;

  /// Neighborhood, in multiples of the glyph's own longest side, searched for
  /// related text before treating a glyph as isolated.
  static const _iconIsolationMargin = 2.0;

  /// Any letter, digit or CJK rune makes a detection translatable content.
  static final _meaningfulRune = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Returns a cleaned copy of [document]. The input is never mutated.
  static OcrDocument clean(OcrDocument document) {
    if (document.lines.isEmpty) return document;

    final dropped = <String>{..._duplicateIds(document.lines)};
    final afterDuplicates = [
      for (final line in document.lines)
        if (!dropped.contains(line.id)) line,
    ];
    dropped.addAll(_iconNoiseIds(afterDuplicates));

    final kept = [
      for (final line in document.lines)
        if (!dropped.contains(line.id)) line,
    ];

    // One invariant, always: every region references exactly the kept lines it
    // listed, and a region left with no lines is omitted.
    final keptIds = {for (final line in kept) line.id};
    final regions = <OcrLayoutRegion>[];
    for (final region in document.regions) {
      final ids = [
        for (final id in region.lineIds)
          if (keptIds.contains(id)) id,
      ];
      if (ids.isEmpty) continue;
      regions.add(
        OcrLayoutRegion(
          id: region.id,
          kind: region.kind,
          rect: region.rect,
          lineIds: List.unmodifiable(ids),
          readingOrder: region.readingOrder,
        ),
      );
    }

    return OcrDocument(
      width: document.width,
      height: document.height,
      lines: List.unmodifiable(kept),
      regions: List.unmodifiable(regions),
      rules: document.rules,
      timings: document.timings,
    );
  }

  /// Ids of lines that repeat another line's text over the same pixels.
  static Set<String> _duplicateIds(List<OcrTextLine> lines) {
    final byText = <String, List<OcrTextLine>>{};
    for (final line in lines) {
      final key = _normalizeText(line.text);
      if (key.isEmpty) continue;
      byText.putIfAbsent(key, () => <OcrTextLine>[]).add(line);
    }

    final dropped = <String>{};
    for (final candidates in byText.values) {
      if (candidates.length < 2) continue;
      final winners = <OcrTextLine>[];
      for (final candidate in candidates) {
        var replaced = false;
        for (var i = 0; i < winners.length; i++) {
          if (!_isSameDetection(winners[i], candidate)) continue;
          if (_isBetter(candidate, winners[i])) {
            dropped.add(winners[i].id);
            winners[i] = candidate;
          } else {
            dropped.add(candidate.id);
          }
          replaced = true;
          break;
        }
        if (!replaced) winners.add(candidate);
      }
    }
    return dropped;
  }

  /// Ids of isolated tiny decorative glyphs among already-deduplicated [lines].
  static Set<String> _iconNoiseIds(List<OcrTextLine> lines) {
    final areas = [for (final line in lines) _area(line.rect)]..sort();
    final medianArea = areas[areas.length ~/ 2];
    if (medianArea <= 0) return const {};
    final threshold = medianArea * _iconAreaRatio;

    final dropped = <String>{};
    for (final line in lines) {
      if (!_isDecorativeGlyph(line.text)) continue;
      if (_area(line.rect) >= threshold) continue;
      if (!_isIsolated(line, lines)) continue;
      dropped.add(line.id);
    }
    return dropped;
  }

  /// True when [text] is a single rune that is a decorative icon: it carries no
  /// letter, digit or CJK rune, is not punctuation, and is not a currency, math
  /// or otherwise meaningful symbol.
  static bool _isDecorativeGlyph(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final runes = trimmed.runes.toList();
    if (runes.length != 1) return false;
    if (_meaningfulRune.hasMatch(trimmed)) return false;
    return _isIconRune(runes.single);
  }

  /// Icon-font and pictograph blocks. Deliberately excludes arrows, currency,
  /// math and punctuation blocks, which routinely appear in real UI labels.
  static bool _isIconRune(int rune) =>
      (rune >= 0x2500 && rune <= 0x25ff) || // box drawing, blocks, shapes
      (rune >= 0x2600 && rune <= 0x27bf) || // misc symbols, dingbats
      (rune >= 0x2b00 && rune <= 0x2bff) || // misc symbols and shapes
      (rune >= 0xe000 && rune <= 0xf8ff) || // private use (icon fonts)
      (rune >= 0x1f000 && rune <= 0x1faff) || // pictographs, emoji
      (rune >= 0xf0000 && rune <= 0xffffd) || // supplementary private use A
      (rune >= 0x100000 && rune <= 0x10fffd); // supplementary private use B

  /// True when no other line sits within a small neighborhood of [line], so the
  /// glyph cannot belong to a nearby label, value or sentence.
  static bool _isIsolated(OcrTextLine line, List<OcrTextLine> lines) {
    final margin = math.max(line.w, line.h) * _iconIsolationMargin;
    final probe = [
      line.x - margin,
      line.y - margin,
      line.w + margin * 2,
      line.h + margin * 2,
    ];
    for (final other in lines) {
      if (other.id == line.id) continue;
      if (_intersectionArea(probe, other.rect) > 0) return false;
    }
    return true;
  }

  /// Two detections of identical text that describe the same pixels.
  static bool _isSameDetection(OcrTextLine a, OcrTextLine b) {
    final intersection = _intersectionArea(a.rect, b.rect);
    if (intersection <= 0) return false;
    final areaA = _area(a.rect);
    final areaB = _area(b.rect);
    final union = areaA + areaB - intersection;
    if (union <= 0) return false;
    if (intersection / union >= _duplicateIou) return true;
    final smaller = math.min(areaA, areaB);
    return smaller > 0 && intersection / smaller >= _duplicateContainment;
  }

  /// Deterministic winner between two detections of the same text: higher
  /// confidence, then the larger box, then the earlier reading order.
  static bool _isBetter(OcrTextLine candidate, OcrTextLine incumbent) {
    if (candidate.confidence != incumbent.confidence) {
      return candidate.confidence > incumbent.confidence;
    }
    final candidateArea = _area(candidate.rect);
    final incumbentArea = _area(incumbent.rect);
    if (candidateArea != incumbentArea) return candidateArea > incumbentArea;
    return candidate.readingOrder < incumbent.readingOrder;
  }

  /// Whitespace-normalized text. Case, punctuation and every character are
  /// preserved so only genuinely identical strings compare equal.
  static String _normalizeText(String text) =>
      text.trim().replaceAll(RegExp(r'\s+'), ' ');

  static double _area(List<double> rect) =>
      math.max(0.0, rect[2]) * math.max(0.0, rect[3]);

  static double _intersectionArea(List<double> a, List<double> b) {
    final left = math.max(a[0], b[0]);
    final top = math.max(a[1], b[1]);
    final right = math.min(a[0] + a[2], b[0] + b[2]);
    final bottom = math.min(a[1] + a[3], b[1] + b[3]);
    return math.max(0.0, right - left) * math.max(0.0, bottom - top);
  }
}
