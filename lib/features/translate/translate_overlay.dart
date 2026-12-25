import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../services/ocr/ocr_text_role.dart' show isOcrCjkRune;
import '../../ui/image_content_palette.dart';
import '../../ui/tokens.dart';
import 'translate_controller.dart';
import 'translate_missing_image_notice.dart';
import 'translate_overlay_helpers.dart';

String translationImageMime(Uint8List bytes) =>
    switch (image.findDecoderForData(bytes)?.format) {
      image.ImageFormat.jpg => 'image/jpeg',
      image.ImageFormat.gif => 'image/gif',
      image.ImageFormat.webp => 'image/webp',
      _ => 'image/png',
    };

/// Converts the OCR line band into Flutter's em-based font size. OCR boxes are
/// tight around visible glyphs, while a Flutter font size includes ascender and
/// descender space, so a small calibration factor gives the closest visual
/// match without making the text taller than its source line.
@visibleForTesting
double sourceMatchedTranslationFontSize(double sourceLineHeight) =>
    sourceLineHeight * 0.85;

/// Snaps near-equal OCR line heights to a shared median. Tight OCR rectangles
/// vary with glyphs (for example, a line containing descenders can be a little
/// taller) even when the source uses one font size. A relative threshold keeps
/// those body lines visually consistent while preserving real type hierarchy.
@visibleForTesting
List<double> sourceMatchedTranslationFontSizes(List<double> lineHeights) {
  if (lineHeights.isEmpty) return const [];
  final indexed = [
    for (var i = 0; i < lineHeights.length; i++)
      (index: i, value: lineHeights[i]),
  ]..sort((a, b) => a.value.compareTo(b.value));
  final clusters = <List<({int index, double value})>>[];
  for (final item in indexed) {
    if (item.value <= 0) {
      clusters.add([item]);
      continue;
    }
    if (clusters.isEmpty) {
      clusters.add([item]);
      continue;
    }
    final cluster = clusters.last;
    final values = cluster.map((e) => e.value).toList()..sort();
    final median = values[values.length ~/ 2];
    if ((item.value - median) / median <= 0.18) {
      cluster.add(item);
    } else {
      clusters.add([item]);
    }
  }

  final result = List<double>.filled(lineHeights.length, 0);
  for (final cluster in clusters) {
    final values = cluster.map((e) => e.value).toList()..sort();
    final median = values[values.length ~/ 2];
    final fontSize = sourceMatchedTranslationFontSize(median);
    for (final item in cluster) {
      result[item.index] = fontSize;
    }
  }
  return result;
}

@visibleForTesting
TextPainter measureOverlayText(
  String text, {
  required double fontSize,
  required double maxWidth,
  required TextDirection direction,
  required TextAlign alignment,
  required Color color,
  bool bold = false,
  Locale? locale,
}) => _overlayTextPainter(
  text,
  fontSize,
  direction,
  alignment,
  color,
  bold,
  locale: locale,
)..layout(minWidth: 0, maxWidth: maxWidth > 8 ? maxWidth : 8);

/// [text] laid out [width] wide; [lineHeight], a multiple of [fontSize],
/// sets its lines apart, the glyphs centred in each.
@visibleForTesting
TextPainter layoutOverlayText(
  String text, {
  required double fontSize,
  required double width,
  required TextDirection direction,
  required TextAlign alignment,
  required Color color,
  bool bold = false,
  double lineHeight = _overlayLineHeight,
  Locale? locale,
  bool vertical = false,
}) {
  final layoutWidth = width > 8 ? width : 8.0;
  return _overlayTextPainter(
    text,
    fontSize,
    direction,
    alignment,
    color,
    bold,
    lineHeight: lineHeight,
    locale: locale,
    vertical: vertical,
  )..layout(minWidth: layoutWidth, maxWidth: layoutWidth);
}

/// How much to scale every matched size on a picture whose OCR boxes are
/// tighter than their glyphs throughout: the median of the drawn units'
/// [ratios] (ocrInkHeightRatio, units on flat backgrounds) when there are
/// at least five and it is at least 1.25, else 1. On the owner's pictures a
/// phone article set large measured 1.3 (its paragraphs 1.5); photos 1.13
/// (blur widens their strokes), screenshots 1.0 to 1.05 (antialiasing).
/// One line alone is no evidence: an icon or accent inside its width made
/// some single lines on screenshots measure up to 1.59.
@visibleForTesting
double tightBoxScale(List<double> ratios) {
  if (ratios.length < 5) return 1;
  final sorted = [...ratios]..sort();
  final median = sorted[sorted.length ~/ 2];
  return median >= 1.25 ? median : 1;
}

/// The size and line spacing at which a paragraph's translation fills the
/// block its [lines] source lines took, set [pitch] apart, [width] wide
/// (owner, 2026-11-22: a phone article's Chinese took a third of each
/// paragraph's space, under huge empty plates). Its lines are [pitch]
/// apart, on the source's; its size is the largest from [base], its matched
/// size, up to [maxSize], the source's real size, at which it takes no more
/// lines than the source and its longest word fits a line; never past
/// [pitch] / 1.25, so the lines never crowd. Null when it does not fit at
/// [base], or the lines are set closer than 1.05 of it: the general fitting
/// takes those.
@visibleForTesting
({double fontSize, double lineHeight})? paragraphFill(
  String text, {
  required double base,
  required double maxSize,
  required double width,
  required double pitch,
  required int lines,
  required TextDirection direction,
  required TextAlign alignment,
  bool bold = false,
  Locale? locale,
}) {
  if (base <= 0 || pitch < base * 1.05 || lines < 1) return null;
  final wordPerEm = overlayLongestWordPerEm(
    text,
    direction: direction,
    bold: bold,
    locale: locale,
  );
  bool fits(double size) {
    if (wordPerEm * size > width) return false;
    return layoutOverlayText(
          text,
          fontSize: size,
          width: width,
          direction: direction,
          alignment: alignment,
          color: ImageContentPalette.annotationBlack,
          bold: bold,
          lineHeight: pitch / size,
          locale: locale,
        ).computeLineMetrics().length <=
        lines;
  }

  if (!fits(base)) return null;
  var lo = base;
  var hi = math.max(base, math.min(pitch / 1.25, maxSize));
  if (fits(hi)) {
    lo = hi;
  } else {
    for (var i = 0; i < 12; i++) {
      final mid = (lo + hi) / 2;
      if (fits(mid)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
  }
  return (fontSize: lo, lineHeight: pitch / lo);
}

/// Where the plate of a paragraph that fills its [block] starts, its text's
/// box starting at [textTop] (the owner's TR-49.1 A, 2026-11-28): no higher
/// than the bottom of each of the [claimed] plates placed above the block
/// (overlapping it side to side), plus [gap]. Half a line spacing above its
/// first line, the plate was drawn over the last line of a heading whose
/// translation grew down to it, and cut its descenders. Its text stays on
/// the source's lines, so only plate above its first source line, at
/// [firstLine], is given up, and never more than the plate had.
@visibleForTesting
double filledParagraphTop({
  required double textTop,
  required Rect block,
  required double firstLine,
  required List<Rect> claimed,
  required double gap,
}) {
  var top = textTop;
  for (final c in claimed) {
    if (c.left >= block.right || c.right <= block.left) continue;
    if (c.top >= block.top) continue;
    top = math.max(top, c.bottom + gap);
  }
  return math.max(textTop, math.min(top, firstLine));
}

/// The widest unbreakable piece of [text], per em of font size: a word, or
/// the part of one up to a hyphen, dash or slash, where a line may break
/// anyway; one character of Han, kana or Hangul, unless word joiners hold
/// it to its neighbours (overlayKeepWordsWhole).
@visibleForTesting
double overlayLongestWordPerEm(
  String text, {
  required TextDirection direction,
  bool bold = false,
  Locale? locale,
}) {
  const em = 100.0;
  var widest = 0.0;
  for (final word in text.split(_wordBreak)) {
    final pieces = <String>[];
    final run = StringBuffer();
    final runes = word.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final cjk = isOcrCjkRune(runes[i]);
      final heldBefore = i > 0 && runes[i - 1] == _wordJoiner;
      if (cjk && !heldBefore && run.isNotEmpty) {
        pieces.add(run.toString());
        run.clear();
      }
      run.writeCharCode(runes[i]);
      final heldAfter = i + 1 < runes.length && runes[i + 1] == _wordJoiner;
      if (cjk && !heldAfter) {
        pieces.add(run.toString());
        run.clear();
      }
    }
    if (run.isNotEmpty) pieces.add(run.toString());
    for (final piece in pieces) {
      final width = _overlayTextPainter(
        piece,
        em,
        direction,
        TextAlign.start,
        ImageContentPalette.annotationBlack,
        bold,
        locale: locale,
      )..layout();
      widest = math.max(widest, width.width / em);
    }
  }
  return widest;
}

final _wordBreak = RegExp(r'\s+|(?<=[-–—/])');

/// U+2060 WORD JOINER: no line break on either side of it.
const _wordJoiner = 0x2060;

/// [text] with word joiners between the letters of each word that holds
/// Hangul, so a Korean translation breaks between words only (review
/// 2026-11-23): lines broke between any two syllables, as between Han
/// characters, which Korean is not set with.
@visibleForTesting
String overlayKeepWordsWhole(String text) {
  bool hangul(int r) => r >= 0xac00 && r <= 0xd7a3;
  bool space(int r) => String.fromCharCode(r).trim().isEmpty;
  final runes = text.runes.toList();
  final out = StringBuffer();
  for (var i = 0; i < runes.length; i++) {
    out.writeCharCode(runes[i]);
    if (i + 1 < runes.length &&
        !space(runes[i]) &&
        !space(runes[i + 1]) &&
        (hangul(runes[i]) || hangul(runes[i + 1]))) {
      out.writeCharCode(_wordJoiner);
    }
  }
  return out.toString();
}

/// The font size [text] is drawn at in [space] (IMG-7 A, owner
/// 2026-11-21): [base], the source's matched size, when the text fits; else
/// the largest size down to the floor, three quarters of [base]; below the
/// floor only as far as it must, for a word too long for its line or a
/// plate boxed in by other text on every side. A size fits when the wrapped
/// text fits [space] and its longest word fits a line, so no word is ever
/// broken.
@visibleForTesting
double fittedOverlayFontSize(
  String text, {
  required double base,
  required Size space,
  required TextDirection direction,
  required TextAlign alignment,
  bool bold = false,
  Locale? locale,
}) {
  final wordPerEm = overlayLongestWordPerEm(
    text,
    direction: direction,
    bold: bold,
    locale: locale,
  );
  bool fits(double size) {
    if (wordPerEm * size > space.width) return false;
    final painter = measureOverlayText(
      text,
      fontSize: size,
      maxWidth: space.width,
      direction: direction,
      alignment: alignment,
      color: ImageContentPalette.annotationBlack,
      bold: bold,
      locale: locale,
    );
    return painter.width <= space.width && painter.height <= space.height;
  }

  double? largest(double lo, double hi) {
    if (fits(hi)) return hi;
    if (!fits(lo)) return null;
    for (var i = 0; i < 12; i++) {
      final mid = (lo + hi) / 2;
      if (fits(mid)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  final floor = base * 0.75;
  return largest(floor, base) ?? largest(0.5, floor) ?? 0.5;
}

const _overlayLineHeight = 1.05;

/// The family overlay text is drawn in, for tests that draw it as a phone
/// does (Roboto, with the app's Chinese fonts behind it); null in the app,
/// which draws it in the platform's own.
@visibleForTesting
String? debugOverlayFontFamily;

TextPainter _overlayTextPainter(
  String text,
  double fontSize,
  TextDirection direction,
  TextAlign alignment,
  Color color,
  bool bold, {
  double lineHeight = _overlayLineHeight,
  Locale? locale,
  bool vertical = false,
}) {
  final style = TextStyle(
    color: color,
    fontSize: fontSize,
    fontFamily: debugOverlayFontFamily,
    fontFamilyFallback: debugOverlayFontFamily == null
        ? null
        : AppTypography.cjkFallback,
    height: lineHeight,
    // Spread lines sit centred in their space, as the source's did.
    leadingDistribution: lineHeight == _overlayLineHeight
        ? null
        : TextLeadingDistribution.even,
    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
    // An upright column's punctuation in its vertical forms (review
    // 2026-11-23).
    fontFeatures: vertical ? const [FontFeature.enable('vert')] : null,
  );
  return TextPainter(
    text: TextSpan(
      text: text,
      // In the translation's language (review 2026-11-23): Japanese was
      // drawn in Chinese letter forms on a device set to Chinese. Japanese
      // as the text cards draw it (AppTypography.japanese).
      style: locale?.languageCode == 'ja'
          ? AppTypography.japanese(style)
          : style.copyWith(locale: locale),
    ),
    textDirection: direction,
    textAlign: alignment,
    // Every text is fitted, widened and sized at 1.05 of its size a line
    // (the owner's REG-315.3 B, 2026-11-28); a plate then grows to hold
    // the marks of text that has them (overlayMarksRoom). Counted in the
    // text's own height (TR-44.3 A, narrowed by REG-313 A), a translation
    // with a marked capital never fitted its box on one line, and wrapped
    // where the same words without the accent widened onto one.
    locale: locale,
  );
}

/// Text laid out to the font's own height at its top and bottom: its first
/// line's ascent and its last line's descent as the font has them, not
/// scaled to the line spacing.
const _fontHeight = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
);

/// How far the font's own height reaches past laid-out [p]'s box: its
/// first line's ascent above the top and its last line's descent below the
/// bottom; negative where the lines are set wider apart than the font's
/// height, so its glyphs stay that far inside.
({double above, double below}) _fontReach(TextPainter p) {
  final own = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textAlign: p.textAlign,
    locale: p.locale,
    textHeightBehavior: _fontHeight,
  )..layout(minWidth: p.width, maxWidth: p.width);
  final laid = p.computeLineMetrics(), held = own.computeLineMetrics();
  final reach = laid.isEmpty || held.isEmpty
      ? (above: 0.0, below: 0.0)
      : (
          above: held.first.baseline - laid.first.baseline,
          below:
              (own.height - held.last.baseline) -
              (p.height - laid.last.baseline),
        );
  own.dispose();
  return reach;
}

/// The room laid-out [p]'s marks take past its box, above its first line
/// and below its last, where its text holds a capital marked above it or a
/// combining mark (overlayTextHoldsMarks; the owner's TR-44.3 A and REG-313
/// A): the font's own height there, about 0.1 of its size above and 0.03
/// below in Roboto; none for any other text.
@visibleForTesting
({double above, double below}) overlayMarksRoom(TextPainter p) {
  final text = p.text?.toPlainText() ?? '';
  if (!overlayTextHoldsMarks(text)) return (above: 0, below: 0);
  final reach = _fontReach(p);
  return (above: math.max(0, reach.above), below: math.max(0, reach.below));
}

/// [p] laid out again at [fontSize], as wide, its lines as far apart: at
/// 1.05 of the size, or at the same spacing where it was set to a pitch.
TextPainter _relaidOverlayText(TextPainter p, double fontSize) {
  final span = p.text! as TextSpan;
  final style = span.style!;
  final size = style.fontSize!, height = style.height ?? _overlayLineHeight;
  return layoutOverlayText(
    span.toPlainText(),
    fontSize: fontSize,
    width: p.width,
    direction: p.textDirection!,
    alignment: p.textAlign,
    color: style.color!,
    bold: style.fontWeight == FontWeight.bold,
    lineHeight: height == _overlayLineHeight
        ? height
        : height * size / fontSize,
    locale: p.locale,
  );
}

/// Text [p] drawn from [textTop] with its marks inside [lo] to [hi], the
/// most its plate may span above and below it (the owner's REG-315.3 B,
/// 2026-11-28): as it is where that holds them, else drawn smaller about
/// its middle, as large as that span lets it be. Text with no marks
/// (overlayTextHoldsMarks) is left as it is. Returns the painter, where
/// its box starts, and the span the text and its marks take ([from] to
/// [to]).
@visibleForTesting
({TextPainter painter, double textTop, double from, double to})
overlayHoldingMarks(TextPainter p, double textTop, double lo, double hi) {
  if (!overlayTextHoldsMarks(p.text?.toPlainText() ?? '')) {
    return (
      painter: p,
      textTop: textTop,
      from: textTop,
      to: textTop + p.height,
    );
  }
  final middle = textTop + p.height / 2;
  // The font's own height: where its lines are spread past it, a share of
  // the spacing it does not reach.
  ({TextPainter painter, double from, double to}) at(TextPainter painter) {
    final reach = _fontReach(painter);
    return (
      painter: painter,
      from: middle - painter.height / 2 - reach.above,
      to: middle + painter.height / 2 + reach.below,
    );
  }

  bool holds(({TextPainter painter, double from, double to}) t) =>
      t.from >= lo - 0.01 && t.to <= hi + 0.01;
  var best = at(p);
  if (!holds(best)) {
    final size = (p.text! as TextSpan).style!.fontSize!;
    var small = size * 0.25, large = size;
    best = at(_relaidOverlayText(p, small));
    for (var i = 0; i < 10; i++) {
      final mid = (small + large) / 2;
      final t = at(_relaidOverlayText(p, mid));
      if (holds(t)) {
        best = t;
        small = mid;
      } else {
        large = mid;
      }
    }
  }
  return (
    painter: best.painter,
    textTop: middle - best.painter.height / 2,
    from: best.from,
    to: best.to,
  );
}

/// Whether [text] holds a capital with a mark above it (À to Þ, the
/// capitals of Ā to Ž) or a combining mark (U+0300 to U+036F), whose marks
/// reach past a line set 1.05 of its size apart (REG-313 A).
@visibleForTesting
bool overlayTextHoldsMarks(String text) {
  for (final rune in text.runes) {
    if (rune >= 0x0300 && rune <= 0x036f) return true;
    // × (U+00D7) sits among them and is no letter.
    if (rune >= 0x00c0 && rune <= 0x00de && rune != 0x00d7) return true;
    if (rune >= 0x0100 && rune <= 0x017e) {
      final letter = String.fromCharCode(rune);
      if (letter != letter.toLowerCase()) return true;
    }
  }
  return false;
}

/// The plate of a tilted region (IMG-5 A), in a picture drawn at [drawn]:
/// its [centre], its [angle] in radians, clockwise, along the reading
/// direction of its lines' [quads] (normalized corners, top-left,
/// top-right, bottom-right, bottom-left as read), and its [size]: the
/// quads' extent along and across that axis, padded by 0.45 of a line's
/// thickness at each end and 0.5 above and below, as bold glyphs reach past
/// the detector's tight box. Null for degenerate quads, and for a line under
/// twice as long as it is thick: such a box's direction is ambiguous (OCR
/// read a two-character sign leaning -8° as +7°), so it is drawn level.
@visibleForTesting
({Offset centre, double angle, Size size})? turnedPlate(
  List<List<double>> quads,
  Size drawn,
) {
  if (quads.isEmpty) return null;
  Offset at(List<double> q, int i) =>
      Offset(q[i] * drawn.width, q[i + 1] * drawn.height);
  final origin = at(quads.first, 0);
  final along = at(quads.first, 2) - origin;
  if (along.distance < 1) return null;
  final u = along / along.distance;
  final v = Offset(-u.dy, u.dx);
  var s0 = double.infinity, s1 = -double.infinity;
  var t0 = double.infinity, t1 = -double.infinity;
  final thickness = <double>[];
  for (final q in quads) {
    final across = (at(q, 6) - at(q, 0)).distance;
    if ((at(q, 2) - at(q, 0)).distance < 2 * across) return null;
    thickness.add(across);
    for (var i = 0; i < 8; i += 2) {
      final d = at(q, i) - origin;
      final s = d.dx * u.dx + d.dy * u.dy;
      final t = d.dx * v.dx + d.dy * v.dy;
      s0 = math.min(s0, s);
      s1 = math.max(s1, s);
      t0 = math.min(t0, t);
      t1 = math.max(t1, t);
    }
  }
  thickness.sort();
  final line = thickness[thickness.length ~/ 2];
  if (line < 1) return null;
  return (
    centre: origin + u * ((s0 + s1) / 2) + v * ((t0 + t1) / 2),
    angle: math.atan2(u.dy, u.dx),
    size: Size(s1 - s0 + line * 0.9, t1 - t0 + line),
  );
}

/// Whether [b] is a column of vertical CJK text (IMG-6 A): its lines run
/// within 30° of vertical in a picture drawn at [drawn], and its source is
/// mostly Han, kana or Hangul. Vertical Latin, a book's spine, turns with
/// its axis instead (IMG-5 A).
@visibleForTesting
bool isOcrColumn(OcrBox b, Size drawn) {
  if (b.quads.isEmpty || !_mostlyCjk(b.src)) return false;
  final q = b.quads.first;
  final dx = (q[2] - q[0]) * drawn.width, dy = (q[3] - q[1]) * drawn.height;
  final axis = (math.atan2(dy, dx) * 180 / math.pi) % 180;
  return axis >= 60 && axis <= 120;
}

bool _mostlyCjk(String text) {
  var cjk = 0, letters = 0;
  for (final rune in text.runes) {
    if (rune <= 0x20) continue;
    letters++;
    if (isOcrCjkRune(rune)) cjk++;
  }
  return letters > 0 && cjk * 2 >= letters;
}

/// The cells of [text] stood upright down a column (IMG-6 A), a character
/// each. Chinese and Japanese use no spaces, so any is dropped; Korean
/// keeps each space between its words as an empty cell (the owner's
/// TR-44.2 B, 2026-11-25): with its spaces dropped, its words ran together.
@visibleForTesting
List<String> uprightCells(String text) {
  bool hangul(int r) =>
      (r >= 0xac00 && r <= 0xd7a3) ||
      (r >= 0x1100 && r <= 0x11ff) ||
      (r >= 0x3130 && r <= 0x318f);
  return text
      .trim()
      .replaceAll(RegExp(r'\s+'), text.runes.any(hangul) ? _emptyCell : '')
      .characters
      .toList();
}

/// A Korean space down a column: one cell with no ink (uprightCells).
const _emptyCell = '\u3000';

/// [chars] of an upright translation in at most [count] columns, top to
/// bottom, right to left, of about equal length; a column never starts with
/// closing punctuation, which stays at the foot of the one before, as
/// Chinese and Japanese are set, and never starts or ends with an empty
/// cell: the break itself parts the words.
@visibleForTesting
List<List<String>> uprightColumns(List<String> chars, int count) {
  if (chars.isEmpty) return const [];
  final per = (chars.length / math.max(1, count)).ceil();
  final out = <List<String>>[];
  var current = <String>[];
  for (final c in chars) {
    if (current.length >= per && !_noColumnStart.contains(c)) {
      out.add(current);
      current = [];
    }
    current.add(c);
  }
  out.add(current);
  List<String> trimmed(List<String> column) {
    var from = 0, to = column.length;
    while (from < to && column[from] == _emptyCell) {
      from++;
    }
    while (to > from && column[to - 1] == _emptyCell) {
      to--;
    }
    return column.sublist(from, to);
  }

  return [
    for (final column in out)
      if (trimmed(column) case final cells when cells.isNotEmpty) cells,
  ];
}

const _noColumnStart = {
  '，', '。', '、', '；', '：', '！', '？', '）', '」', '』', '》', '】', '〉', //
  '・', 'ー', '…', ',', '.', ';', ':', '!', '?', ')',
};

/// The plate a column's translation runs across (IMG-6 A): as tall as the
/// [column], and widened on each side into 0.42 of the gap to the nearest
/// of [others] beside it (overlapping it top to bottom), or of its own
/// width where nothing is, within [image].
@visibleForTesting
Rect columnPlate(Rect column, List<Rect> others, Rect image) {
  double? left, right;
  for (final o in others) {
    if (o.bottom <= column.top || o.top >= column.bottom) continue;
    if (o.right <= column.left) left = math.max(left ?? o.right, o.right);
    if (o.left >= column.right) right = math.min(right ?? o.left, o.left);
  }
  left = math.max(image.left, left ?? column.left - column.width);
  right = math.min(image.right, right ?? column.right + column.width);
  return Rect.fromLTRB(
    column.left - (column.left - left) * 0.42,
    column.top,
    column.right + (right - column.right) * 0.42,
    column.bottom,
  );
}

/// The colour and weight a translation is drawn in (IMG-8 A).
typedef OverlayInk = ({Color colour, bool bold});

/// How [box]'s translation is drawn on a plate of [plate]: in the source
/// text's colour when that reads on the plate (contrast 3:1 or more), else
/// black or white, whichever reads; bold when the translation model marked
/// it a heading (IMG-12 B). Weight is not read from the source's pixels: a
/// line's stroke weight, measured over the height its ink spans, read a
/// word without a descender as half again as heavy as one with (on the
/// owner's screenshots), and measured against nearby text it caught the
/// edges of bars and posters' lettering.
@visibleForTesting
OverlayInk overlayInkFor(OcrBox box, Color plate) =>
    (colour: ImageContentPalette.sourceInk(box.ink, plate), bold: box.bold);

/// Renders a source image with each translated region drawn in place, matching
/// the fitted-image geometry used by the Draw annotation editor (BoxFit.contain
/// → translate+scale). Decodes [bytes] to a ui.Image once.
class TranslateImageOverlay extends StatefulWidget {
  const TranslateImageOverlay({
    super.key,
    required this.bytes,
    required this.boxes,
    this.obstacles = const [],
    this.walls = const [],
    this.displaySize,
    this.onDecodeFailed,
    this.fadeChanges = false,
    this.foreground,
    this.textLocale,
  });

  final Uint8List bytes;
  final List<OcrBox> boxes;
  final List<List<double>> obstacles;

  /// Frames, table rules and box borders, normalized: a translation tries to
  /// fit inside them first (IMG-10 B).
  final List<List<double>> walls;

  /// The translation's language, its text laid out in it: its letter
  /// forms, and in Korean whole words to a line (review 2026-11-23).
  final Locale? textLocale;

  /// The box, in physical pixels, the image is decoded to fit, keeping its
  /// shape and never larger than it is: a card's pane, or the viewer's 4096
  /// px. Null decodes at full size. Export draws at full size either way.
  final Size? displaySize;

  /// [bytes] could not be decoded; the overlay then shows the missing-image
  /// pane.
  final VoidCallback? onDecodeFailed;

  /// Whether a new drawing fades in over the last one, as each batch's
  /// translations arrive (IMG-13 A); else it replaces it at once.
  final bool fadeChanges;

  /// Drawn over the picture, exactly its size and place.
  final Widget? foreground;

  @override
  State<TranslateImageOverlay> createState() => TranslateImageOverlayState();
}

/// The size that fits [width] × [height] inside [box] keeping its shape, as
/// [ResizeImagePolicy.fit] decodes a pane's source image, without upscaling.
ui.TargetImageSize _fitWithin(int width, int height, Size box) {
  final maxWidth = box.width.round();
  final maxHeight = box.height.round();
  final aspect = width / height;
  var targetWidth = width;
  var targetHeight = height;
  if (targetWidth > maxWidth) {
    targetWidth = maxWidth;
    targetHeight = targetWidth ~/ aspect;
  }
  if (targetHeight > maxHeight) {
    targetHeight = maxHeight;
    targetWidth = (targetHeight * aspect).floor();
  }
  return ui.TargetImageSize(
    width: math.max(1, targetWidth),
    height: math.max(1, targetHeight),
  );
}

class TranslateImageOverlayState extends State<TranslateImageOverlay>
    with SingleTickerProviderStateMixin {
  ui.Image? _image;
  ui.Image? _composite;

  /// The boxes, obstacles and walls [_composite] was drawn from.
  _DrawnFrom? _compositeFrom;

  /// The drawing kept while the original is shown, and what it was drawn
  /// from: showing the translation again with the same boxes puts it back
  /// at once (review 2026-11-23: the viewer redrew the whole picture).
  ui.Image? _kept;
  _DrawnFrom? _keptFrom;

  /// The last drawing, under [_composite] while that fades in.
  ui.Image? _under;
  late final AnimationController _fade =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 400),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(_endFade);
        }
      });
  int _renderToken = 0;
  int _decodeToken = 0;
  bool _failed = false;
  late Future<void> _ready;

  /// [_image]'s RGBA pixels, read once for every drawing of it (review
  /// 2026-11-23: each batch's drawing read them again, 48 MB at 12 MP);
  /// kept for a picture of up to [_keptPixels], read anew for a larger one.
  ByteData? _pixels;
  ui.Image? _pixelsOf;

  /// What [_pixels] were laid over, for a picture with transparency.
  Color? _backdrop;

  /// The picture's own size, as its decoding found it.
  Size? _native;

  /// 16 MP, 64 MB of pixels.
  static const _keptPixels = 16 * 1000 * 1000;

  /// Each box's pixel analysis for [_image] with these obstacles and walls,
  /// kept across the drawings of a run (_OverlayPainter.looks).
  final _looks = _OverlayLooks();

  @override
  void initState() {
    super.initState();
    _ready = _decode();
  }

  @override
  void didUpdateWidget(TranslateImageOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes) ||
        oldWidget.displaySize != widget.displaySize) {
      _renderToken++;
      if (!identical(oldWidget.bytes, widget.bytes)) {
        _endFade();
        _image?.dispose();
        _composite?.dispose();
        _image = null;
        _composite = null;
        _compositeFrom = null;
        _dropKept();
        _pixels = null;
        _pixelsOf = null;
        _looks.clear();
        _failed = false;
      }
      _looks.clear();
      _ready = _decode();
    } else if (oldWidget.boxes != widget.boxes ||
        oldWidget.obstacles != widget.obstacles ||
        oldWidget.walls != widget.walls ||
        oldWidget.textLocale != widget.textLocale) {
      if (!identical(oldWidget.obstacles, widget.obstacles) ||
          !identical(oldWidget.walls, widget.walls)) {
        _looks.clear();
      }
      // The last drawing stays until the new one is ready, so translations
      // arriving batch by batch never flash the bare photo (IMG-13 A). With
      // none to draw, the bare photo is the drawing, shown at once (the
      // viewer's original).
      if (widget.boxes.isEmpty) {
        _endFade();
        if (_composite != null) {
          _kept?.dispose();
          _kept = _composite;
          _keptFrom = _compositeFrom;
        }
        _composite = null;
        _compositeFrom = null;
        // Nothing to draw: the picture is the drawing, with no work.
        _renderToken++;
        _ready = Future.value();
        return;
      }
      final kept = _kept;
      if (kept != null && _keptFrom!.matches(widget)) {
        _renderToken++;
        _endFade();
        _composite?.dispose();
        _composite = kept;
        _compositeFrom = _keptFrom;
        _kept = null;
        _keptFrom = null;
        _ready = Future.value();
        return;
      }
      _dropKept();
      if (_image != null) _ready = _renderComposite();
    }
  }

  Future<void> _decode() async {
    final token = ++_decodeToken;
    final box = widget.displaySize;
    final ui.FrameInfo frame;
    try {
      final codec = await ui.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(widget.bytes),
        getTargetSize: (width, height) {
          _native = Size(width.toDouble(), height.toDouble());
          return box == null
              ? const ui.TargetImageSize()
              : _fitWithin(width, height, box);
        },
      );
      frame = await codec.getNextFrame();
      codec.dispose();
    } catch (_) {
      if (!mounted || token != _decodeToken) return;
      setState(() => _failed = true);
      widget.onDecodeFailed?.call();
      return;
    }
    if (!mounted || token != _decodeToken) {
      frame.image.dispose();
      return;
    }
    final previous = _image;
    setState(() => _image = frame.image);
    previous?.dispose();
    if (widget.boxes.isNotEmpty) await _renderComposite();
  }

  /// Composes at preview size for cards and native size in the viewer.
  /// Export always paints the original at native resolution on demand.
  Future<void> _renderComposite() async {
    final img = _image;
    if (img == null) return;
    final token = ++_renderToken;
    final from = _DrawnFrom.of(widget);
    final ui.Image composite;
    // A drawing that fails (its pixels unreadable, the picture too large to
    // rasterize) leaves the picture as it was shown and is logged (review
    // 2026-11-23): it was an unhandled error, which also failed Export.
    try {
      final cached = identical(_pixelsOf, img);
      final pixels = cached
          ? _pixels
          : await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (!mounted || token != _renderToken) return;
      var backdrop = cached ? _backdrop : null;
      if (!cached && pixels != null) {
        backdrop = overlayBackdrop(pixels);
        if (backdrop != null) flattenOverlayPixels(pixels, backdrop);
      }
      final keep = img.width * img.height <= _keptPixels;
      _pixels = keep ? pixels : null;
      _pixelsOf = keep ? img : null;
      _backdrop = keep ? backdrop : null;
      _looks.keepOnly(Set<OcrBox>.identity()..addAll(widget.boxes));
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final size = Size(img.width.toDouble(), img.height.toDouble());
      _OverlayPainter(
        image: img,
        boxes: widget.boxes,
        obstacles: widget.obstacles,
        walls: widget.walls,
        pixels: pixels,
        backdrop: backdrop,
        looks: _looks,
        locale: widget.textLocale,
      ).paint(canvas, size);
      final picture = recorder.endRecording();
      try {
        composite = await debugOverlayToImage(picture, img.width, img.height);
      } finally {
        picture.dispose();
      }
    } catch (e, s) {
      AppLog.error('translate', 'overlay drawing failed', e, s);
      return;
    }
    if (!mounted || token != _renderToken) {
      composite.dispose();
      return;
    }
    final previous = _composite;
    if (widget.fadeChanges && previous != null) {
      _endFade();
      setState(() {
        _under = previous;
        _composite = composite;
        _compositeFrom = from;
      });
      _fade.forward(from: 0);
    } else {
      setState(() {
        _composite = composite;
        _compositeFrom = from;
      });
      // Let go of the last drawing once the frame showing the new one is
      // built: until then the shown RawImage still holds it.
      if (previous != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
      }
    }
  }

  void _dropKept() {
    _kept?.dispose();
    _kept = null;
    _keptFrom = null;
  }

  /// Ends a fade: the drawing under the new one is let go.
  void _endFade() {
    _fade.stop();
    _under?.dispose();
    _under = null;
  }

  /// PNG encoding is deliberately deferred until the user requests an export.
  /// Null with no drawing to give; a drawing at full size that fails throws
  /// (exportTranslatedPicture says so).
  Future<Uint8List?> exportPng() async {
    final shown = _image;
    final atNative =
        shown != null &&
        _native != null &&
        shown.width == _native!.width.round() &&
        shown.height == _native!.height.round();
    // Decoded smaller to fit its box, the picture is drawn again at its own
    // size; decoded at its own size, its drawing is the one shown.
    if (widget.displaySize != null && !atNative) {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      final ui.Image source;
      try {
        source = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
      try {
        final pixels = await source.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final backdrop = pixels == null ? null : overlayBackdrop(pixels);
        if (backdrop != null) flattenOverlayPixels(pixels!, backdrop);
        final recorder = ui.PictureRecorder();
        _OverlayPainter(
          image: source,
          boxes: widget.boxes,
          obstacles: widget.obstacles,
          walls: widget.walls,
          pixels: pixels,
          backdrop: backdrop,
          locale: widget.textLocale,
        ).paint(
          Canvas(recorder),
          Size(source.width.toDouble(), source.height.toDouble()),
        );
        final picture = recorder.endRecording();
        final ui.Image composite;
        try {
          composite = await debugOverlayToImage(
            picture,
            source.width,
            source.height,
          );
        } finally {
          picture.dispose();
        }
        try {
          final png = await composite.toByteData(
            format: ui.ImageByteFormat.png,
          );
          return png?.buffer.asUint8List();
        } finally {
          composite.dispose();
        }
      } finally {
        source.dispose();
      }
    }
    Future<void> rendering;
    do {
      rendering = _ready;
      await rendering;
    } while (mounted && !identical(rendering, _ready));
    if (!mounted) return null;
    // With nothing drawn over it, the picture itself.
    final image = (_composite ?? (widget.boxes.isEmpty ? _image : null))
        ?.clone();
    if (image == null) return null;
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      return png?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  @override
  void dispose() {
    _endFade();
    _fade.dispose();
    _image?.dispose();
    _composite?.dispose();
    _dropKept();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    if (_failed) return const TranslateMissingImagePane();
    if (img == null) {
      return const Center(child: CircularProgressIndicator());
    }
    // Show the pre-rendered composite (photo+overlay baked at native res),
    // scaled to fit as a single image. AspectRatio keeps the paint area exactly
    // the image rect. Until the composite is ready, show the raw photo.
    final composite = _composite;
    final under = _under;
    final shown = RawImage(
      image: composite ?? img,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.high,
    );
    return Center(
      child: AspectRatio(
        aspectRatio: img.width / img.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (under != null) ...[
              RawImage(
                image: under,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.high,
              ),
              FadeTransition(opacity: _fade, child: shown),
            ] else
              shown,
            ?widget.foreground,
          ],
        ),
      ),
    );
  }
}

/// Draws [picture] into an image [width] × [height] (Picture.toImage): every
/// drawing of the overlay, shown or saved. A test replaces it to fail as a
/// picture past a device's graphics limit does.
@visibleForTesting
Future<ui.Image> Function(ui.Picture picture, int width, int height)
debugOverlayToImage = (picture, width, height) =>
    picture.toImage(width, height);

/// [overlay]'s translated picture as a PNG, for Save: drawn again at its own
/// size when it is shown smaller ([TranslateImageOverlayState.exportPng]).
/// When that drawing fails (a picture past the device's graphics limit, low
/// memory) or gives none, nothing is saved and an error toast, kept in
/// Notifications, says so (the owner's TR-44.4 B, 2026-11-25): the spinner
/// used to stop with nothing said. Null then.
Future<Uint8List?> exportTranslatedPicture(
  BuildContext context,
  TranslateImageOverlayState? overlay,
) async {
  Uint8List? png;
  Object? error;
  StackTrace? stack;
  try {
    png = await overlay?.exportPng();
  } catch (e, s) {
    error = e;
    stack = s;
  }
  if (png == null && context.mounted) {
    Report.errorContext(
      context,
      'translate',
      AppLocalizations.of(context).translateImageSaveNotDrawn,
      error: error,
      stack: stack,
    );
  }
  return png;
}

/// A box's angle in radians, clockwise, from its first quad's top edge in
/// the picture as drawn; null for a level box.
double? _ocrBoxAngle(OcrBox b, double drawnW, double drawnH) {
  if (b.quads.isEmpty || b.quads.first.length < 8) return null;
  final q = b.quads.first;
  return math.atan2((q[3] - q[1]) * drawnH, (q[2] - q[0]) * drawnW);
}

/// How far apart, in radians, a unit may lie from the page's tilt and be
/// laid out in its frame.
const _tiltAgree = 2 * math.pi / 180;

/// The tilt of a page photographed off level, in radians clockwise, from
/// [boxes] in a picture drawn [drawnW] × [drawnH]: the median angle of the
/// boxes drawn along their quads, when two thirds of those lie within
/// [_tiltAgree] of it and it is a degree or more; else null.
@visibleForTesting
double? ocrPageTilt(List<OcrBox> boxes, double drawnW, double drawnH) {
  final angles = [
    for (final b in boxes)
      if (_ocrBoxAngle(b, drawnW, drawnH) case final a?)
        if (a.abs() < math.pi / 4) a,
  ]..sort();
  if (angles.length < 2) return null;
  final median = angles[angles.length ~/ 2];
  if (median.abs() < math.pi / 180) return null;
  final agree = angles.where((a) => (a - median).abs() <= _tiltAgree).length;
  return agree * 3 >= angles.length * 2 ? median : null;
}

/// [r] (normalized `[left, top, width, height]`) turned by [angle] about
/// [centre] in the picture as drawn: the bounds of its turned corners,
/// normalized.
List<double> _uprightRect(
  List<double> r,
  double angle,
  Offset centre,
  double drawnW,
  double drawnH,
) {
  if (r.length < 4) return r;
  return _boundsOf(
    [
      r[0], r[1], r[0] + r[2], r[1], //
      r[0] + r[2], r[1] + r[3], r[0], r[1] + r[3],
    ],
    angle,
    centre,
    drawnW,
    drawnH,
  );
}

/// An OCR line no unit holds (a held line turns by its quad), by its
/// upright bounds [r] (normalized) as the line lying at -[angle] has them,
/// turned by [angle] about [centre]: the rectangle it was, recovered from
/// its bounds (an L × T line at θ is L cos θ + T sin θ wide and
/// L sin θ + T cos θ high), not the bounds of its bounds, which on a tilted
/// page overlap the lines beside it. A line at another slant gives no such
/// rectangle: its turned bounds.
@visibleForTesting
List<double> uprightOcrLine(
  List<double> r,
  double angle,
  Offset centre,
  double drawnW,
  double drawnH,
) {
  if (r.length < 4) return r;
  final w = r[2] * drawnW, h = r[3] * drawnH;
  final c = math.cos(angle).abs(), s = math.sin(angle).abs();
  final det = c * c - s * s;
  final length = (w * c - h * s) / det, thick = (h * c - w * s) / det;
  if (det <= 0.1 || length <= 0 || thick <= 0) {
    return _uprightRect(r, angle, centre, drawnW, drawnH);
  }
  final mid = _boundsOf(
    [r[0] + r[2] / 2, r[1] + r[3] / 2],
    angle,
    centre,
    drawnW,
    drawnH,
  );
  final cx = mid[0] * drawnW, cy = mid[1] * drawnH;
  return [
    (cx - length / 2) / drawnW,
    (cy - thick / 2) / drawnH,
    length / drawnW,
    thick / drawnH,
  ];
}

/// The bounds, normalized, of normalized [corners] (x then y) turned by
/// [angle] about [centre] in the picture as drawn.
List<double> _boundsOf(
  List<double> corners,
  double angle,
  Offset centre,
  double drawnW,
  double drawnH,
) {
  final c = math.cos(angle), s = math.sin(angle);
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (var i = 0; i + 1 < corners.length; i += 2) {
    final x = corners[i] * drawnW - centre.dx;
    final y = corners[i + 1] * drawnH - centre.dy;
    final tx = centre.dx + x * c - y * s, ty = centre.dy + x * s + y * c;
    minX = math.min(minX, tx);
    maxX = math.max(maxX, tx);
    minY = math.min(minY, ty);
    maxY = math.max(maxY, ty);
  }
  return [
    minX / drawnW,
    minY / drawnH,
    (maxX - minX) / drawnW,
    (maxY - minY) / drawnH,
  ];
}

/// How many box analyses the overlay has made (_OverlayPainter._lookOf,
/// and a turned unit's or a column's samples), for tests of its cache.
@visibleForTesting
int debugOverlayLooks = 0;

/// Upright boxes covering the convex [plate] closely: its bounds for a
/// level one; for a turned one, its bounds in up to 16 slices side by
/// side, each as tall as the plate is there, so a level plate beside a
/// tilted one keeps clear of it without the empty corners of its bounds.
@visibleForTesting
List<Rect> overlayPlateCover(List<Offset> plate) {
  if (plate.isEmpty) return const [];
  var bounds = Rect.fromPoints(plate.first, plate.first);
  for (final p in plate.skip(1)) {
    bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
  }
  var level = true;
  for (var i = 0; i < plate.length; i++) {
    final edge = plate[(i + 1) % plate.length] - plate[i];
    if (edge.dx.abs() >= 0.5 && edge.dy.abs() >= 0.5) level = false;
  }
  if (level) return [bounds];
  final n = (bounds.width / 8).ceil().clamp(1, 16);
  final step = bounds.width / n;
  return [
    for (var k = 0; k < n; k++)
      if (_OverlayPainter._spanAcross(
            plate,
            bounds.left + step * k,
            bounds.left + step * (k + 1),
          )
          case (final top, final bottom))
        Rect.fromLTRB(
          bounds.left + step * k,
          top,
          bounds.left + step * (k + 1),
          bottom,
        ),
  ];
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.image,
    required this.boxes,
    required this.obstacles,
    this.walls = const [],
    required this.pixels,
    this.backdrop,
    this.looks,
    this.locale,
  });
  final ui.Image image;
  final List<OcrBox> boxes;
  final List<List<double>> obstacles;
  final List<List<double>> walls;
  final ByteData? pixels;

  /// What a picture with transparency is drawn over (overlayBackdrop):
  /// [pixels] are laid over it already.
  final Color? backdrop;

  /// Each box's pixel analysis, kept by the overlay across its drawings of
  /// one picture with the same obstacles and walls.
  final _OverlayLooks? looks;

  /// The translation's language, which its text is laid out in.
  final Locale? locale;

  /// Each OCR line a tilted unit holds, by its box, with its corners.
  late final _quadOf = <(double, double, double, double), List<double>>{
    for (final b in boxes)
      if (b.quads.length == b.sourceBoxes.length)
        for (final (i, r) in b.sourceBoxes.indexed)
          if (r.length >= 4) (r[0], r[1], r[2], r[3]): b.quads[i],
  };

  /// [text] as drawn: in Korean, each word held whole
  /// (overlayKeepWordsWhole).
  String _shown(String text) =>
      locale?.languageCode == 'ko' ? overlayKeepWordsWhole(text) : text;

  @override
  void paint(Canvas canvas, Size size) {
    // The paint area IS the image rect (parent AspectRatio guarantees it), so
    // the image fills it exactly — no fit-scale, no dpr, no letterbox centering.
    final drawnW = size.width;
    final drawnH = size.height;
    const dx = 0.0;
    const dy = 0.0;

    final under = backdrop;
    if (under != null) {
      canvas.drawRect(
        Rect.fromLTWH(dx, dy, drawnW, drawnH),
        Paint()..color = under,
      );
    }
    // Base image, filling the whole paint area. High filter quality so the
    // fitted image stays sharp instead of the default low-quality downscale.
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(dx, dy, drawnW, drawnH),
      Paint()..filterQuality = FilterQuality.high,
    );

    final heights = [
      for (final b in boxes)
        if (b.lineHeight > 0) b.lineHeight * drawnH,
    ]..sort();
    if (heights.isNotEmpty) {
      _unit = math.min(1, heights[heights.length ~/ 2] / 30);
    }
    final tilt = ocrPageTilt(boxes, drawnW, drawnH);
    if (tilt == null) {
      _paintAll(
        canvas,
        drawnW,
        drawnH,
        boxes,
        obstacles,
        walls,
        pixels?.getUint8,
        pixels?.lengthInBytes ?? 0,
        looks: looks?.boxes,
        columnLooks: looks?.columns,
      );
      return;
    }
    // A page photographed off level (review 2026-11-23): its units are laid
    // out as level ones in the frame turned by its tilt and drawn turned
    // back, so they fill their paragraphs, keep to their walls and clear
    // each other; turned one by one, each was centred on a plate padded
    // half a line above and below, over the line under it. Pixels are read
    // through the turn; units at other slants are drawn as before.
    final centre = Offset(dx + drawnW / 2, dy + drawnH / 2);
    // A line a unit holds is turned by its quad, exactly as the unit's own
    // source line is, so the unit knows it for its own; any other by its
    // upright bounds.
    List<double> turnedLine(List<double> r) {
      final quad = r.length < 4 ? null : _quadOf[(r[0], r[1], r[2], r[3])];
      return quad == null
          ? uprightOcrLine(r, -tilt, centre, drawnW, drawnH)
          : _boundsOf(quad, -tilt, centre, drawnW, drawnH);
    }

    final turnedObstacles = [for (final r in obstacles) turnedLine(r)];
    final turnedWalls = [
      for (final w in walls) _uprightRect(w, -tilt, centre, drawnW, drawnH),
    ];
    // The units at the tilt keep their upright boxes, and with them their
    // analysis, while the frame is the same: at the run's last drawing, and
    // between batches whose new units change neither the tilt nor a line's
    // turn (TR-44 line 1).
    final drawn = Size(drawnW, drawnH);
    var frame = looks?.tilt;
    if (looks != null &&
        (frame == null ||
            !frame.matches(tilt, drawn, turnedObstacles, turnedWalls))) {
      frame = looks!.tilt = _TiltFrame(
        tilt,
        drawn,
        turnedObstacles,
        turnedWalls,
      );
    }
    final atTilt = <OcrBox>[], rest = <OcrBox>[];
    for (final b in boxes) {
      final angle = _ocrBoxAngle(b, drawnW, drawnH);
      if (angle != null &&
          (angle - tilt).abs() <= _tiltAgree &&
          !isOcrColumn(b, drawn)) {
        OcrBox upright() => _uprightBox(b, -tilt, centre, drawnW, drawnH);
        atTilt.add(frame?.upright.putIfAbsent(b, upright) ?? upright());
      } else {
        rest.add(b);
      }
    }

    // The columns among the rest, grown to their strokes before anything is
    // laid out, kept clear of by the units at the tilt as well (TR-48 C).
    final restColumns = {
      for (final b in rest)
        if (b.box.length >= 4 &&
            b.box.take(4).every((value) => value.isFinite) &&
            b.w > 0 &&
            b.h > 0 &&
            b.quads.isNotEmpty &&
            isOcrColumn(b, drawn))
          b: _grownColumn(
            b,
            drawn,
            _pixelRects(obstacles, drawnW, drawnH),
            looks?.columns,
          ),
    };
    final bytes = pixels;
    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.rotate(tilt);
    canvas.translate(-centre.dx, -centre.dy);
    final tilted = _paintAll(
      canvas,
      drawnW,
      drawnH,
      atTilt,
      turnedObstacles,
      turnedWalls,
      bytes == null
          ? null
          : _turnedBytes(
              bytes,
              image.width,
              image.height,
              tilt,
              Offset(image.width / 2, image.height / 2),
            ),
      bytes?.lengthInBytes ?? 0,
      looks: frame?.looks,
      aside: [
        for (final c in restColumns.values)
          if (_boundsOf(
                [
                  c.bounds.left / drawnW, c.bounds.top / drawnH, //
                  c.bounds.right / drawnW, c.bounds.top / drawnH,
                  c.bounds.right / drawnW, c.bounds.bottom / drawnH,
                  c.bounds.left / drawnW, c.bounds.bottom / drawnH,
                ],
                -tilt,
                centre,
                drawnW,
                drawnH,
              )
              case [final l, final t, final w, final h])
            Rect.fromLTWH(l * drawnW, t * drawnH, w * drawnW, h * drawnH),
      ],
    );
    canvas.restore();
    // Their plates, turned back into the picture: a label at another slant
    // keeps clear of them (TR-42 C).
    final cos = math.cos(tilt), sin = math.sin(tilt);
    Offset turnBack(Offset p) {
      final d = p - centre;
      return centre + Offset(d.dx * cos - d.dy * sin, d.dx * sin + d.dy * cos);
    }

    _paintAll(
      canvas,
      drawnW,
      drawnH,
      rest,
      obstacles,
      walls,
      bytes?.getUint8,
      bytes?.lengthInBytes ?? 0,
      looks: looks?.boxes,
      columnLooks: looks?.columns,
      before: [
        for (final p in tilted) [for (final o in p) turnBack(o)],
      ],
      grown: restColumns,
    );
  }

  /// [b] in the frame turned by [angle] about [centre]: each source line the
  /// bounds of its turned quad, the box their union, no quads, so it is laid
  /// out level there.
  static OcrBox _uprightBox(
    OcrBox b,
    double angle,
    Offset centre,
    double drawnW,
    double drawnH,
  ) {
    final sources = [
      for (final q in b.quads) _boundsOf(q, angle, centre, drawnW, drawnH),
    ];
    var box = sources.first;
    for (final r in sources.skip(1)) {
      final left = math.min(box[0], r[0]), top = math.min(box[1], r[1]);
      final right = math.max(box[0] + box[2], r[0] + r[2]);
      final bottom = math.max(box[1] + box[3], r[1] + r[3]);
      box = [left, top, right - left, bottom - top];
    }
    return OcrBox(
      box: box,
      regionRect: _uprightRect(b.regionRect, angle, centre, drawnW, drawnH),
      sourceBoxes: sources,
      lineHeight: b.lineHeight,
      src: b.src,
      tgt: b.tgt,
      rtl: b.rtl,
      role: b.role,
      ink: b.ink,
      bold: b.bold,
    );
  }

  /// The picture's RGBA [bytes] read as if turned by -[angle] about
  /// [centre] (pixels): byte i of a pixel in the turned frame is the byte of
  /// the picture's pixel that turns onto it, the nearest one at the edge.
  static int Function(int) _turnedBytes(
    ByteData bytes,
    int width,
    int height,
    double angle,
    Offset centre,
  ) {
    final c = math.cos(angle), s = math.sin(angle);
    return (int i) {
      final pixel = i >> 2, channel = i & 3;
      final x = pixel % width - centre.dx, y = pixel ~/ width - centre.dy;
      final ox = (centre.dx + x * c - y * s).round().clamp(0, width - 1);
      final oy = (centre.dy + x * s + y * c).round().clamp(0, height - 1);
      return bytes.getUint8(((oy * width + ox) << 2) + channel);
    };
  }

  /// [b]'s masks, plate colour, measured ink height and alignment: its
  /// pixel analysis, which [_paintAll] keeps per box while the picture, its
  /// obstacles and its walls stay (review 2026-11-23: every batch's drawing
  /// redid every unit's, 64–110 ms a drawing on 50 units).
  _BoxLook _lookOf(
    OcrBox b,
    double drawnW,
    double drawnH,
    List<List<double>> obstacles,
    List<List<double>> walls,
    int Function(int)? byteAt,
    int byteCount,
  ) {
    debugOverlayLooks++;
    const dx = 0.0;
    const dy = 0.0;
    final sourceRects = expandedSourceRectsForBox(
      b,
      obstacles: obstacles,
      walls: walls,
      dx: dx,
      dy: dy,
      drawnW: drawnW,
      drawnH: drawnH,
    );
    final ink = b.ink;
    final flat =
        (ink == null || byteAt == null
            ? null
            : sampleBetweenStrokes(
                image.width,
                image.height,
                byteCount,
                byteAt,
                sourceRects,
                ink,
              )) ??
        sampleFlatBackground(
          image.width,
          image.height,
          byteCount,
          byteAt ?? (i) => 0,
          sourceRects,
        );
    final pieces = flat != null || ink == null || byteAt == null
        ? null
        : sampleBetweenStrokesPieces(
            image.width,
            image.height,
            byteCount,
            byteAt,
            sourceRects,
            ink,
          );
    final background =
        flat ??
        pieces?.median ??
        (byteAt == null
            ? null
            : sampleMedianColour(
                image.width,
                image.height,
                byteCount,
                byteAt,
                sourceRects,
              )) ??
        neutralOverlayPlate;
    // Where the light falls off across the text, its plates follow it.
    final shade = pieces == null || sourceRects.isEmpty
        ? null
        : overlayPlateShade(
            pieces.flat,
            sourceRects.reduce((a, b) => a.expandToInclude(b)),
          );
    // On a flat background each mask grows to the strokes it missed, short
    // of every other OCR line, and the text's real height is measured
    // (ocrInkHeightRatio); a textured one has no ink to tell apart.
    double? inkRatio;
    double? realSize;
    Rect? textRect;
    var keepClear = const <Rect>[];
    if (flat != null && byteAt != null) {
      final others = [
        for (final r in obstacles)
          if (r.length >= 4 && r.take(4).every((v) => v.isFinite))
            Rect.fromLTWH(
              dx + r[0] * drawnW,
              dy + r[1] * drawnH,
              r[2] * drawnW,
              r[3] * drawnH,
            ),
      ];
      final own = [
        for (final r in b.sourceBoxes)
          if (r.length >= 4 && r.take(4).every((v) => v.isFinite))
            Rect.fromLTWH(
              dx + r[0] * drawnW,
              dy + r[1] * drawnH,
              r[2] * drawnW,
              r[3] * drawnH,
            ),
      ];
      final keepOut = [
        for (final o in others)
          if (!_isOwnSourceObstacle(o, own)) o,
        // A frame or rule beside the text stays (review 2026-11-23).
        for (final w in walls)
          if (w.length >= 4 && w.take(4).every((v) => v.isFinite))
            Rect.fromLTWH(
              dx + w[0] * drawnW,
              dy + w[1] * drawnH,
              w[2] * drawnW,
              w[3] * drawnH,
            ),
      ];
      inkRatio = ocrInkHeightRatio(
        own,
        flat,
        image.width,
        image.height,
        byteCount,
        byteAt,
        maxGrow: b.lineHeight * drawnH * 0.4,
        others: keepOut,
      );
      // The source's size: the rows its lines' ink spans (their median)
      // over the share of an em its letters' shapes take (sourceTextSize).
      // Only on level lines: the rows a tilted line's upright box spans
      // take in its slope.
      final level =
          (_ocrBoxAngle(b, drawnW, drawnH)?.abs() ?? 0) < math.pi / 360;
      if (level && ocrTextInkShape(b.src) != null) {
        final heights = [
          for (final line in own)
            if (ocrLineInkRows(
                  line,
                  flat,
                  image.width,
                  image.height,
                  byteCount,
                  byteAt,
                  maxGrow: b.lineHeight * drawnH * 0.4,
                  others: keepOut,
                )
                case final ink?)
              ink.bottom - ink.top,
        ]..sort();
        if (heights.isNotEmpty && heights.length * 2 >= own.length) {
          realSize = sourceTextSize(b.src, heights[heights.length ~/ 2]);
        }
      }
      // A label's icon in its OCR box stays (owner, 2026-11-23: 6.png's
      // Themes, Editing and Shortcuts lost theirs): a shape set off at
      // either end (ocrLineIconEdges) is an icon when the box without it
      // matches the width of the text OCR read better than with it. Its
      // erase mask and its translation keep to the text.
      if (level && own.length == 1 && sourceRects.length == 1) {
        final line = own.single;
        final edges = ocrLineIconEdges(
          line,
          flat,
          image.width,
          image.height,
          byteCount,
          byteAt,
        );
        if (edges.start != null || edges.end != null) {
          final size = realSize ?? b.lineHeight * drawnH * 0.85;
          double widthOf(String text) => measureOverlayText(
            text,
            fontSize: size,
            maxWidth: double.infinity,
            direction: b.rtl ? TextDirection.rtl : TextDirection.ltr,
            alignment: TextAlign.left,
            color: ImageContentPalette.annotationBlack,
          ).width;
          final reads = widthOf(b.src);
          final words = b.src.trim().split(RegExp(r'\s+'));
          double off(double from, double to) => (to - from - reads).abs();
          // A shape about as wide as the text's own first or last word is
          // that word ("2 Provisioned Devices"), not an icon.
          bool aWord(double shape, String word) {
            final w = widthOf(word);
            return (shape - w).abs() <= w * 0.4 + 2;
          }

          var left = line.left, right = line.right;
          if (edges.start case final x?
              when !aWord(edges.lead!, words.first) &&
                  off(x, right) < off(left, right)) {
            left = x;
          }
          if (edges.end case final x?
              when !aWord(edges.trail!, words.last) &&
                  off(left, x) < off(left, right)) {
            right = x;
          }
          if (left != line.left || right != line.right) {
            textRect = Rect.fromLTRB(left, line.top, right, line.bottom);
            final pad = b.lineHeight * drawnH * 0.2;
            final mask = sourceRects.single;
            sourceRects[0] = Rect.fromLTRB(
              math.max(mask.left, left - pad),
              mask.top,
              math.min(mask.right, right + pad),
              mask.bottom,
            );
            // The icon, short of its mask: an obstacle of the label's own,
            // so a translation longer than the text grows away from it, or
            // wraps or shrinks, and never over it (TR-40).
            keepClear = [
              if (left - pad > line.left)
                Rect.fromLTRB(line.left, line.top, left - pad, line.bottom),
              if (right + pad < line.right)
                Rect.fromLTRB(right + pad, line.top, line.right, line.bottom),
            ];
          }
        }
      }
      for (var i = 0; i < sourceRects.length; i++) {
        sourceRects[i] = coverSourceInk(
          sourceRects[i],
          flat,
          image.width,
          image.height,
          byteCount,
          byteAt,
          maxGrow: b.lineHeight * drawnH * 0.4,
          keepOut: keepOut,
        );
      }
    }
    final textAlign = detectOcrBoxTextAlign(
      b,
      drawnW,
      drawnH,
      lines: obstacles,
    );
    return _BoxLook(
      sourceRects: List<Rect>.unmodifiable(sourceRects),
      background: background,
      shade: shade,
      inkRatio: inkRatio,
      realSize: realSize,
      textRect: textRect,
      keepClear: keepClear,
      textAlign: textAlign,
    );
  }

  /// Draws [boxes] and returns the plates it drew (their corners): the
  /// level ones, then each turned one, which keeps clear of those and of
  /// [before], plates drawn before (TR-42 C).
  List<List<Offset>> _paintAll(
    Canvas canvas,
    double drawnW,
    double drawnH,
    List<OcrBox> boxes,
    List<List<double>> obstacles,
    List<List<double>> walls,
    int Function(int)? byteAt,
    int byteCount, {
    Map<OcrBox, _BoxLook>? looks,
    Map<OcrBox, _ColumnLook>? columnLooks,
    List<List<Offset>> before = const [],
    Map<OcrBox, _GrownColumn>? grown,
    List<Rect> aside = const [],
  }) {
    const dx = 0.0;
    const dy = 0.0;
    // Merge only true duplicates / nested boxes (this does NOT move boxes).
    // We deliberately do NOT run positional de-confliction (row nudge / scale /
    // push-down) anymore: OCR boxes are accurate, so moving them just makes the
    // overlay drift off the source text. Overlaps are rare and acceptable.
    final sourceLineHeights = [for (final b in boxes) b.lineHeight * drawnH];
    final matchedFontSizes = sourceMatchedTranslationFontSizes(
      sourceLineHeights,
    );
    final rawRegions = <_Region>[];
    final turned = <OcrBox>[];
    final columns = <OcrBox>[];
    for (var boxIndex = 0; boxIndex < boxes.length; boxIndex++) {
      final b = boxes[boxIndex];
      if (b.box.length < 4 ||
          !b.box.take(4).every((value) => value.isFinite) ||
          b.w <= 0 ||
          b.h <= 0) {
        continue;
      }
      // Tilted text is drawn along its own axis, after the level plates.
      // A CJK column is drawn as a column (IMG-6 A); other turned text along
      // its own axis (IMG-5 A); both after the level plates.
      if (b.quads.isNotEmpty && isOcrColumn(b, Size(drawnW, drawnH))) {
        columns.add(b);
        continue;
      }
      if (b.quads.isNotEmpty &&
          turnedPlate(b.quads, Size(drawnW, drawnH)) != null) {
        turned.add(b);
        continue;
      }
      final look =
          looks?[b] ??
          _lookOf(b, drawnW, drawnH, obstacles, walls, byteAt, byteCount);
      looks?[b] = look;
      final sourceRects = [...look.sourceRects];
      final background = look.background;
      final shade = look.shade;
      final inkRatio = look.inkRatio;
      final textAlign = look.textAlign;
      // The group's own render/source bounds in pixel coordinates: the
      // container detectTextAlign compares each source line against to tell
      // a left-aligned label from a centered button or a right-aligned one.
      final groupRect =
          look.textRect ??
          Rect.fromLTWH(
            dx + b.x * drawnW,
            dy + b.y * drawnH,
            b.w * drawnW,
            b.h * drawnH,
          );
      rawRegions.add(
        _Region(
          rect: groupRect,
          text: _shown(b.tgt),
          sourceRects: sourceRects,
          fontSize: matchedFontSizes[boxIndex],
          fillLimit: matchedFontSizes[boxIndex] * (inkRatio ?? 1),
          realSize: look.realSize,
          // Only a unit whose ink was measured speaks for the picture's
          // boxes (tightBoxScale; review 2026-11-23).
          measured: inkRatio != null,
          direction: b.rtl ? TextDirection.rtl : TextDirection.ltr,
          textAlign: textAlign,
          background: background,
          shade: shade,
          ink: overlayInkFor(b, background),
          keepClear: look.keepClear,
        ),
      );
    }
    // A detector whose boxes are tighter than their glyphs across the
    // picture (tightBoxScale) leaves every matched size small: all scale.
    final tight = tightBoxScale([
      for (final r in rawRegions)
        if (r.measured) r.fillLimit / r.fontSize,
    ]);
    final placed = _mergeOverlaps([
      for (final r in rawRegions) tight == 1 ? r : r.scaled(tight),
    ]);

    // Mask the precise child-line bands before placing target text.
    for (final region in placed) {
      final plate =
          region.shade?.paint() ?? (Paint()..color = region.background);
      for (final source in region.sourceRects) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(source, const Radius.circular(1)),
          plate,
        );
      }
    }

    final imageRect = Rect.fromLTWH(dx, dy, drawnW, drawnH);
    final protected = _pixelRects(obstacles, drawnW, drawnH);
    // Each column grown to the strokes its OCR boxes missed before the
    // level text is laid out, and kept clear of as a plate drawn before (the
    // owner's TR-48 C, 2026-11-28): a detector boxes vertical text narrower
    // than its glyphs, so a label's translation grew up to the column's box,
    // inside its strokes, and the column's plate, built over all of them,
    // covered the label's last letters.
    final drawn = Size(drawnW, drawnH);
    final grownColumns = {
      for (final b in columns)
        b: grown?[b] ?? _grownColumn(b, drawn, protected, columnLooks),
    };
    final columnBounds = [
      for (final c in grownColumns.values) c.bounds,
      ...aside,
    ];
    final laid = _layoutFit(
      placed,
      protected,
      imageRect,
      [
        for (final w in walls)
          if (w.length >= 4 && w.take(4).every((v) => v.isFinite))
            Rect.fromLTWH(
              dx + w[0] * drawnW,
              dy + w[1] * drawnH,
              w[2] * drawnW,
              w[3] * drawnH,
            ),
      ],
      // On a page photographed off level, the plates of the tilted units,
      // drawn first: level plates keep clear of them as of one another
      // (owner, 2026-11-27, TR-45 A); and the columns grown to their
      // strokes (TR-48 C).
      [for (final p in before) ...overlayPlateCover(p), ...columnBounds],
    );

    for (final p in laid) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(p.rect, const Radius.circular(2)),
        p.plate,
      );
      canvas.save();
      canvas.clipRect(p.rect);
      canvas.translate(p.rect.left + _padX, p.top);
      p.painter.paint(canvas, Offset.zero);
      canvas.restore();
    }
    final plates = <List<Offset>>[
      ...before,
      for (final p in laid)
        [
          p.rect.topLeft,
          p.rect.topRight,
          p.rect.bottomRight,
          p.rect.bottomLeft,
        ],
    ];
    for (final b in turned) {
      final plate = _paintTurned(canvas, b, drawn, obstacles, plates);
      if (plate != null) plates.add(plate);
    }
    for (final b in columns) {
      final plate = _paintColumn(
        canvas,
        b,
        grownColumns[b]!,
        drawn,
        protected,
        plates,
      );
      plates.add([
        plate.topLeft,
        plate.topRight,
        plate.bottomRight,
        plate.bottomLeft,
      ]);
    }
    return plates.sublist(before.length);
  }

  /// [rects] (normalized `[left, top, width, height]`) in pixels of a
  /// picture drawn [drawnW] × [drawnH], those with an area.
  static List<Rect> _pixelRects(
    List<List<double>> rects,
    double drawnW,
    double drawnH,
  ) => [
    for (final r in rects)
      if (r.length >= 4 &&
          r.take(4).every((value) => value.isFinite) &&
          r[2] > 0 &&
          r[3] > 0)
        Rect.fromLTWH(
          r[0] * drawnW,
          r[1] * drawnH,
          r[2] * drawnW,
          r[3] * drawnH,
        ),
  ];

  /// Where [plates] drawn before lie beside [column], as boxes for
  /// [columnPlate]: each one's extent across, over the height it shares
  /// with the column.
  static List<Rect> _besideColumn(Rect column, List<List<Offset>> plates) => [
    for (final plate in plates)
      // Turned a quarter: along is down the column, across is x.
      if (_spanAcross(
            [for (final p in plate) Offset(p.dy, p.dx)],
            column.top,
            column.bottom,
          )
          case (final left, final right))
        Rect.fromLTRB(
          left,
          math.max(column.top, plate.map((p) => p.dy).reduce(math.min)),
          right,
          math.min(column.bottom, plate.map((p) => p.dy).reduce(math.max)),
        ),
  ];

  /// Draws a column of vertical CJK text [b] (IMG-6 A), one or more source
  /// columns side by side. A CJK translation stands upright down as many
  /// columns, right to left, at the source's size, smaller only if they are
  /// too short; any other runs across in whole words on a plate as tall as
  /// the columns and widened into the gaps beside them ([columnPlate]),
  /// short of the [plates] drawn before it (owner, 2026-11-27, TR-45 A).
  /// Its columns are [grown] to the strokes their OCR boxes missed, as a
  /// level line's mask is, before any text is laid out (TR-48 C). Returns
  /// its plate.
  Rect _paintColumn(
    Canvas canvas,
    OcrBox b,
    _GrownColumn grown,
    Size drawn,
    List<Rect> obstacles,
    List<List<Offset>> plates,
  ) {
    final sources = grown.sources;
    final column = grown.bounds;
    final colour = grown.look.colour;
    final text = overlayInkFor(b, colour);
    final base = sourceMatchedTranslationFontSize(b.lineHeight * drawn.height);
    final upright = _mostlyCjk(b.tgt);
    final plate = upright
        ? column.inflate(column.width / sources.length * 0.15)
        : columnPlate(column, [
            ...obstacles,
            ..._besideColumn(column, plates),
          ], Offset.zero & drawn);
    final shape = RRect.fromRectAndRadius(plate, const Radius.circular(2));
    // Upright, padded round all its strokes, it is drawn round the text of
    // the plates drawn before it (the owner's TR-48 C, 2026-11-28, as TR-45
    // A has a column's plate keep clear of them): over them, its pad
    // covered the end of a label's translation that stopped short of its
    // strokes. Round them it still covers every stroke, over the padding
    // round their text too, so no stroke shows at their edges or corners.
    final before = [
      if (upright)
        for (final p in plates)
          if (overlayPlateCover(p) case final cover)
            for (final r in cover)
              if (r.overlaps(plate))
                Rect.fromLTRB(
                  // A tilted plate's slices meet side by side: only its
                  // ends are padded, which they do not tell apart.
                  cover.length == 1 ? r.left + _padX : r.left,
                  r.top + _padY,
                  cover.length == 1 ? r.right - _padX : r.right,
                  r.bottom - _padY,
                ),
    ];
    if (before.isEmpty) {
      canvas.drawRRect(shape, Paint()..color = colour);
    } else {
      var round = Path()..addRRect(shape);
      for (final r in before) {
        round = Path.combine(
          PathOperation.difference,
          round,
          Path()..addRect(r),
        );
      }
      canvas.drawPath(round, Paint()..color = colour);
    }
    if (upright) {
      final split = uprightColumns(uprightCells(b.tgt), sources.length);
      final pitch = plate.width / sources.length;
      // A column's glyphs are about as wide as it once grown to its strokes:
      // a truer size than the OCR's line height, which a tight box shrinks.
      final widths = [for (final r in grown.look.grown) r.width]..sort();
      final size = [
        math.max(base, widths[widths.length ~/ 2]),
        plate.height / (split.map((c) => c.length).fold(1, math.max) * 1.08),
        pitch / 1.1,
      ].reduce(math.min);
      for (final (c, part) in split.indexed) {
        layoutOverlayText(
          part.join('\n'),
          fontSize: size,
          width: pitch,
          direction: TextDirection.ltr,
          alignment: TextAlign.center,
          color: text.colour,
          bold: text.bold,
          locale: locale,
          vertical: true,
        ).paint(
          canvas,
          Offset(plate.right - pitch * (c + 1), plate.top + _padY),
        );
      }
      return plate;
    }
    final direction = b.rtl ? TextDirection.rtl : TextDirection.ltr;
    final size = fittedOverlayFontSize(
      _shown(b.tgt),
      base: base,
      space: Size(plate.width - _padX * 2, plate.height - _padY * 2),
      direction: direction,
      alignment: TextAlign.center,
      bold: text.bold,
      locale: locale,
    );
    final laid = layoutOverlayText(
      _shown(b.tgt),
      fontSize: size,
      width: plate.width - _padX * 2,
      direction: direction,
      alignment: TextAlign.center,
      color: text.colour,
      bold: text.bold,
      locale: locale,
    );
    // A capital's marks above inside the plate, the text set down by them
    // (REG-315.3 B), and smaller only where the plate is too short.
    final marks = overlayHoldingMarks(
      laid,
      plate.top + math.max(_padY, overlayMarksRoom(laid).above),
      plate.top,
      plate.bottom,
    );
    marks.painter.paint(canvas, Offset(plate.left + _padX, marks.textTop));
    return plate;
  }

  /// Column [b] grown to the strokes its OCR boxes missed, short of
  /// [obstacles] (pixels of a picture drawn [drawn]): each source line's own
  /// box, at least its quad's bounds; its pixel samples, kept in [looks];
  /// and the bounds of both.
  _GrownColumn _grownColumn(
    OcrBox b,
    Size drawn,
    List<Rect> obstacles,
    Map<OcrBox, _ColumnLook>? looks,
  ) {
    Rect bounds(List<double> q) {
      var r = Rect.fromPoints(
        Offset(q[0] * drawn.width, q[1] * drawn.height),
        Offset(q[0] * drawn.width, q[1] * drawn.height),
      );
      for (var i = 2; i < 8; i += 2) {
        final p = Offset(q[i] * drawn.width, q[i + 1] * drawn.height);
        r = r.expandToInclude(Rect.fromPoints(p, p));
      }
      return r;
    }

    final quadBounds = [for (final q in b.quads) bounds(q)];
    // Each source line's own box, at least its quad's bounds.
    final own = [
      for (final (k, r) in b.sourceBoxes.indexed)
        if (r.length >= 4 && r.take(4).every((v) => v.isFinite))
          Rect.fromLTWH(
            r[0] * drawn.width,
            r[1] * drawn.height,
            r[2] * drawn.width,
            r[3] * drawn.height,
          ).expandToInclude(k < quadBounds.length ? quadBounds[k] : Rect.zero),
    ];
    final sources = own.length == quadBounds.length ? own : quadBounds;
    final look =
        looks?[b] ?? _columnLookOf(b, drawn.height, sources, obstacles);
    if (pixels != null) looks?[b] = look;
    var column = sources.first;
    for (final r in [...sources.skip(1), ...look.grown]) {
      column = column.expandToInclude(r);
    }
    return _GrownColumn(sources, look, column);
  }

  /// Column [b]'s pixel samples over its [sources] (in a picture drawn
  /// [drawnH] high): its plate's colour, and on a flat background each
  /// source grown over the strokes it missed, short of [obstacles].
  _ColumnLook _columnLookOf(
    OcrBox b,
    double drawnH,
    List<Rect> sources,
    List<Rect> obstacles,
  ) {
    debugOverlayLooks++;
    final bytes = pixels;
    final ink = b.ink;
    final flat =
        (ink == null || bytes == null
            ? null
            : sampleBetweenStrokes(
                image.width,
                image.height,
                bytes.lengthInBytes,
                bytes.getUint8,
                sources,
                ink,
              )) ??
        sampleFlatBackground(
          image.width,
          image.height,
          bytes?.lengthInBytes ?? 0,
          bytes?.getUint8 ?? (i) => 0,
          sources,
        );
    final colour =
        flat ??
        (ink == null || bytes == null
            ? null
            : sampleBetweenStrokesPiecewise(
                image.width,
                image.height,
                bytes.lengthInBytes,
                bytes.getUint8,
                sources,
                ink,
              )) ??
        (bytes == null
            ? null
            : sampleMedianColour(
                image.width,
                image.height,
                bytes.lengthInBytes,
                bytes.getUint8,
                sources,
              )) ??
        neutralOverlayPlate;
    final grown = flat == null || bytes == null
        ? sources
        : [
            for (final r in sources)
              coverSourceInk(
                r,
                flat,
                image.width,
                image.height,
                bytes.lengthInBytes,
                bytes.getUint8,
                maxGrow: b.lineHeight * drawnH * 0.4,
                // Each source holds its own line's box: only others stop it.
                keepOut: obstacles,
              ),
          ];
    return _ColumnLook(colour, grown);
  }

  /// Turned [b]'s plate colour: the colour between its strokes along its
  /// [plate], in the line's own frame.
  Color _turnedColourOf(
    OcrBox b,
    ({Offset centre, Size size, double angle}) plate,
    Size drawn,
  ) {
    debugOverlayLooks++;
    final bytes = pixels;
    final ink = b.ink;
    // Sampled along the line, in its own frame (review 2026-11-23): its
    // upright bounds took in what lies beside a tilted line.
    final scale = image.width / drawn.width;
    final centre = plate.centre * scale;
    final along = Rect.fromCenter(
      center: centre,
      width: plate.size.width * scale,
      height: plate.size.height * scale,
    );
    final byteAt = bytes == null
        ? null
        : _turnedBytes(bytes, image.width, image.height, plate.angle, centre);
    final byteCount = bytes?.lengthInBytes ?? 0;
    return (ink == null || byteAt == null
            ? null
            : sampleBetweenStrokes(
                image.width,
                image.height,
                byteCount,
                byteAt,
                [along],
                ink,
              )) ??
        sampleFlatBackground(
          image.width,
          image.height,
          byteCount,
          byteAt ?? (i) => 0,
          [along],
        ) ??
        (ink == null || byteAt == null
            ? null
            : sampleBetweenStrokesPiecewise(
                image.width,
                image.height,
                byteCount,
                byteAt,
                [along],
                ink,
              )) ??
        (byteAt == null
            ? null
            : sampleMedianColour(image.width, image.height, byteCount, byteAt, [
                along,
              ])) ??
        neutralOverlayPlate;
  }

  /// Draws tilted [b] along its lines' axis (IMG-5 A): a plate in the
  /// colour between its strokes, its translation centred on it in whole
  /// words, and returns the plate's corners. The plate is padded half a
  /// line across its lines; text that would go below the floor may make it
  /// up to 2.5 times as thick. Both stop at half the gap to the nearest OCR
  /// line of [obstacles] or plate of [plates] across its slant, and text
  /// that still does not fit is drawn smaller, below the floor if it must,
  /// as a plate boxed in is (the owner's TR-42 C, 2026-11-25): knowing no
  /// other line, the plate covered the one beside it, which IMG-4 A and
  /// IMG-7 A keep visible.
  List<Offset>? _paintTurned(
    Canvas canvas,
    OcrBox b,
    Size drawn,
    List<List<double>> obstacles,
    List<List<Offset>> plates,
  ) {
    final plate = turnedPlate(b.quads, drawn);
    if (plate == null) return null;
    final colour = looks?.turned[b] ?? _turnedColourOf(b, plate, drawn);
    if (pixels != null) looks?.turned[b] = colour;
    final text = overlayInkFor(b, colour);
    final direction = b.rtl ? TextDirection.rtl : TextDirection.ltr;
    final base = sourceMatchedTranslationFontSize(b.lineHeight * drawn.height);
    final width = plate.size.width;
    final inner = width - _padX * 2;
    // The plate's own frame: along its axis, and across it downward.
    final c = plate.centre;
    final cos = math.cos(plate.angle), sin = math.sin(plate.angle);
    Offset frame(Offset p) {
      final d = p - c;
      return Offset(d.dx * cos + d.dy * sin, -d.dx * sin + d.dy * cos);
    }

    Offset back(double s, double t) =>
        c + Offset(s * cos - t * sin, s * sin + t * cos);
    // Its lines' band across the axis, and how far past it the plate may
    // reach on each side.
    final across = [
      for (final q in b.quads)
        for (var i = 0; i + 1 < 8 && i + 1 < q.length; i += 2)
          frame(Offset(q[i] * drawn.width, q[i + 1] * drawn.height)).dy,
    ];
    final own0 = across.reduce(math.min), own1 = across.reduce(math.max);
    final room = _roomAcross(
      b,
      drawn,
      obstacles,
      plates,
      frame,
      plateAlong: width,
      band: (own0, own1),
      centre: c,
      angle: plate.angle,
    );
    final pad = (plate.size.height - (own1 - own0)) / 2;
    var top = own0 - math.min(pad, room.above);
    var bottom = own1 + math.min(pad, room.below);
    double fit(double height) => fittedOverlayFontSize(
      _shown(b.tgt),
      base: base,
      space: Size(inner, height - _padY * 2),
      direction: direction,
      alignment: TextAlign.center,
      bold: text.bold,
      locale: locale,
    );
    var size = fit(bottom - top);
    final floor = base * 0.75;
    if (size < floor &&
        overlayLongestWordPerEm(
                  _shown(b.tgt),
                  direction: direction,
                  bold: text.bold,
                  locale: locale,
                ) *
                floor <=
            inner) {
      final needed =
          measureOverlayText(
            _shown(b.tgt),
            fontSize: floor,
            maxWidth: inner,
            direction: direction,
            alignment: TextAlign.center,
            color: text.colour,
            bold: text.bold,
            locale: locale,
          ).height +
          _padY * 2;
      // Thicker, evenly on both sides while each has room, up to 2.5
      // times its plate.
      final extra = math.min(needed, plate.size.height * 2.5) - (bottom - top);
      if (extra > 0) {
        final up = top - (own0 - room.above);
        final down = own1 + room.below - bottom;
        var grow = (up: math.min(extra / 2, up), down: 0.0);
        grow = (up: grow.up, down: math.min(extra - grow.up, down));
        grow = (up: math.min(extra - grow.down, up), down: grow.down);
        top -= grow.up;
        bottom += grow.down;
      }
      size = bottom - top >= needed - 0.01 ? floor : fit(bottom - top);
    }
    final painter = layoutOverlayText(
      _shown(b.tgt),
      fontSize: size,
      width: inner,
      direction: direction,
      alignment: TextAlign.center,
      color: text.colour,
      bold: text.bold,
      locale: locale,
    );
    // A capital's marks above and descenders below inside the plate, as
    // far as the lines across leave room (REG-315.3 B).
    final marks = overlayHoldingMarks(
      painter,
      (top + bottom) / 2 - painter.height / 2,
      own0 - room.above,
      own1 + room.below,
    );
    top = math.min(top, marks.from);
    bottom = math.max(bottom, marks.to);
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(plate.angle);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(-width / 2, top, width / 2, bottom),
        const Radius.circular(2),
      ),
      Paint()..color = colour,
    );
    marks.painter.paint(canvas, Offset(-width / 2 + _padX, marks.textTop));
    canvas.restore();
    return [
      back(-width / 2, top),
      back(width / 2, top),
      back(width / 2, bottom),
      back(-width / 2, bottom),
    ];
  }

  /// How far turned [b]'s plate, [plateAlong] wide, may reach across its
  /// axis past its lines' [band] (in its [frame], turned by [angle] about
  /// [centre]): above and below, half the gap to the nearest OCR line of
  /// [obstacles] or plate of [plates] across it, infinite where there is
  /// none (TR-42 C). A line a unit holds is known by its corners; any other
  /// only by its bounds: the line itself when it is level, the bounds of a
  /// line at a slant. Such a line is taken both ways, at [b]'s slant
  /// (uprightOcrLine, as a tilted page takes its lines) and level, and the
  /// nearer counts, unless it would cross [b]'s own lines, as no line does.
  ({double above, double below}) _roomAcross(
    OcrBox b,
    Size drawn,
    List<List<double>> obstacles,
    List<List<Offset>> plates,
    Offset Function(Offset) frame, {
    required double plateAlong,
    required (double, double) band,
    required Offset centre,
    required double angle,
  }) {
    final (own0, own1) = band;
    final shapes = <List<Offset>>[
      for (final p in plates) [for (final o in p) frame(o)],
    ];
    final ownLines = {
      for (final r in b.sourceBoxes)
        if (r.length >= 4) (r[0], r[1], r[2], r[3]),
    };
    for (final r in obstacles) {
      if (r.length < 4 || !r.take(4).every((v) => v.isFinite)) continue;
      final key = (r[0], r[1], r[2], r[3]);
      if (ownLines.contains(key)) continue;
      final quad = _quadOf[key];
      if (quad != null) {
        shapes.add([
          for (var i = 0; i + 1 < quad.length && i < 8; i += 2)
            frame(Offset(quad[i] * drawn.width, quad[i + 1] * drawn.height)),
        ]);
        continue;
      }
      final u = uprightOcrLine(r, -angle, centre, drawn.width, drawn.height);
      Offset at(double x, double y) =>
          Offset(x * drawn.width - centre.dx, y * drawn.height - centre.dy);
      shapes
        ..add([
          at(u[0], u[1]),
          at(u[0] + u[2], u[1]),
          at(u[0] + u[2], u[1] + u[3]),
          at(u[0], u[1] + u[3]),
        ])
        ..add([
          for (final (x, y) in [
            (r[0], r[1]),
            (r[0] + r[2], r[1]),
            (r[0] + r[2], r[1] + r[3]),
            (r[0], r[1] + r[3]),
          ])
            frame(Offset(x * drawn.width, y * drawn.height)),
        ]);
    }
    var above = double.infinity, below = double.infinity;
    for (final shape in shapes) {
      final span = _spanAcross(shape, -plateAlong / 2, plateAlong / 2);
      // One crossing the lines' band lies beside them along their axis.
      if (span == null) continue;
      if (span.$1 >= own1 - 1) {
        below = math.min(below, math.max(0, span.$1 - own1));
      } else if (span.$2 <= own0 + 1) {
        above = math.min(above, math.max(0, own0 - span.$2));
      }
    }
    return (above: above / 2, below: below / 2);
  }

  /// The extent across of convex [shape] (in a turned plate's frame) where
  /// it lies between [from] and [to] along; null where it lies outside.
  static (double, double)? _spanAcross(
    List<Offset> shape,
    double from,
    double to,
  ) {
    double? lo, hi;
    void take(double t) {
      lo = math.min(lo ?? t, t);
      hi = math.max(hi ?? t, t);
    }

    for (var i = 0; i < shape.length; i++) {
      final a = shape[i], z = shape[(i + 1) % shape.length];
      if (a.dx >= from && a.dx <= to) take(a.dy);
      for (final x in [from, to]) {
        if ((a.dx - x) * (z.dx - x) < 0) {
          take(a.dy + (z.dy - a.dy) * (x - a.dx) / (z.dx - a.dx));
        }
      }
    }
    return lo == null ? null : (lo!, hi!);
  }

  /// Pads and the space kept between plates, in pixels of a picture whose
  /// lines are 30 px or more, and scaled down with its lines (review
  /// 2026-11-23): fixed pixels made a card's small rendering wrap labels
  /// that the viewer and the saved picture keep on one line (a one-line
  /// translation fitted its line only from 18.6 px).
  double get _padX => 2.0 * _unit;
  double get _padY => 1.0 * _unit;
  double get _gap => 3.0 * _unit;

  /// The picture's median line height over 30 px, at most 1 (paint).
  double _unit = 1;

  /// Lays out every region with the widen → wrap → shrink strategy, greedily in
  /// reading order so an earlier (higher) box claims shared free space first and
  /// expansions never overlap. Each result's plate always covers its source rect.
  List<_Placed> _layoutFit(
    List<_Region> regions,
    List<Rect> protected,
    Rect image, [
    List<Rect> walls = const [],
    List<Rect> drawnBefore = const [],
  ]) {
    // Reading order: top, then left.
    final order = [...regions]
      ..sort((a, b) {
        final dy = a.rect.top.compareTo(b.rect.top);
        return dy != 0 ? dy : a.rect.left.compareTo(b.rect.left);
      });
    final originals = regions.map((r) => r.rect).toList();
    // Plates drawn before these, kept clear of as theirs are.
    final claimed = <Rect>[...drawnBefore];
    final out = <_Placed>[];

    for (final r in order) {
      final src = r.rect;
      // Obstacles = every OTHER original rect + already-finalized plates.
      final obstacles = <Rect>[
        for (final o in originals)
          if (!identical(o, src)) o,
        for (final o in protected)
          if (!_isOwnSourceObstacle(o, r.sourceRects)) o,
        ...r.keepClear,
        ...claimed,
      ];

      // Walls first (IMG-10 B): the translation fits inside the frames and
      // rules around it at three quarters of its size or more, and crosses
      // one only when it cannot: three quarters of its matched size, also
      // where it starts from its source's (the owner's SE-TR-52 B,
      // 2026-12-01: moved with the IMG-7 A floor by TR-52 A, an item
      // crossed the red frame it stayed inside). A wall through its own
      // source (a frame side the text sits on, a rule between a unit's
      // lines) is not a wall for it; one just outside, a heading's rule, is.
      final walled = [
        for (final w in walls)
          if (!w.overlaps(src.inflate(1))) w,
      ];
      // A paragraph whose translation fits the block its source took fills
      // it, its lines on the source's lines (paragraphFill).
      if (_filledParagraph(r, image, claimed) case final filled?) {
        final held = _holdingPlateMarks(
          filled,
          r,
          [...obstacles, ...walled],
          claimed,
          image,
        );
        out.add(held);
        claimed.add(held.rect);
        continue;
      }
      final (plain, _) = _placeRegion(r, obstacles, originals, image, claimed);
      var placed = plain;
      if (walled.isNotEmpty) {
        var (inside, size) = _placeRegion(
          r,
          [...obstacles, ...walled],
          originals,
          image,
          claimed,
        );
        // Where the walls change nothing, it is placed as without them (the
        // same steps on the same numbers). Where they do, the edge it is
        // aligned to (its start, or its end) also stays where the source's
        // was: blocked on one side, it must not slide the other way, over
        // whatever lies there. When it did, it is placed again held there.
        // (Held from the outset, a short line could not borrow a little
        // width past that edge that the plate gives back once aligned.)
        final hold = _alignedEdge(r, src, image);
        if (inside.rect != plain.rect &&
            hold != null &&
            inside.rect.overlaps(hold)) {
          (inside, size) = _placeRegion(
            r,
            [...obstacles, ...walled, hold],
            originals,
            image,
            claimed,
          );
        }
        if (size >= r.fontSize * 0.75 - 0.001) placed = inside;
      }
      placed = _holdingPlateMarks(
        placed,
        r,
        [...obstacles, ...walled],
        claimed,
        image,
      );
      out.add(placed);
      claimed.add(placed.rect);
    }
    return out;
  }

  /// [p], [r]'s plate, grown to hold the marks of a translation with a
  /// capital marked above it or a combining mark (the owner's REG-315.3 B,
  /// 2026-11-28): above and below, into its source's erased area or the
  /// free space short of [obstacles], never over a plate [claimed] before
  /// it, the clip with it; its text smaller only where neither has room.
  _Placed _holdingPlateMarks(
    _Placed p,
    _Region r,
    List<Rect> obstacles,
    List<Rect> claimed,
    Rect image,
  ) {
    if (!overlayTextHoldsMarks(r.text)) return p;
    final rect = p.rect;
    var lo = rect.top - _freeUp(rect, obstacles, image);
    var hi = rect.bottom + _freeDown(rect, obstacles, image);
    for (final m in r.sourceRects) {
      if (m.left >= rect.right || m.right <= rect.left) continue;
      lo = math.min(lo, m.top);
      hi = math.max(hi, m.bottom);
    }
    for (final c in claimed) {
      if (c.left >= rect.right || c.right <= rect.left) continue;
      if (c.top < rect.top) lo = math.max(lo, math.min(c.bottom, rect.top));
      if (c.bottom > rect.bottom) {
        hi = math.min(hi, math.max(c.top, rect.bottom));
      }
    }
    lo = math.min(rect.top, math.max(lo, image.top));
    hi = math.max(rect.bottom, math.min(hi, image.bottom));
    final held = overlayHoldingMarks(p.painter, p.top, lo, hi);
    return _Placed(
      Rect.fromLTRB(
        rect.left,
        math.max(lo, math.min(rect.top, held.from)),
        rect.right,
        math.min(hi, math.max(rect.bottom, held.to)),
      ),
      held.painter,
      p.background,
      p.shade,
      held.textTop,
    );
  }

  /// A one-line source's translation at the source's text size, when that
  /// is larger than its matched size (owner, 2026-11-23: 6.png's
  /// sidebar labels, whose boxes held only their capitals, came out two
  /// thirds of the source's): at its [_Region.startSize] when it fits the
  /// source's width on one line there, as large up to it as its line fits
  /// the room above and below the source. Null when it has no such size
  /// past 1.05 of its matched size, or is wider than its source at its
  /// start size: it is then fitted from that size (the owner's TR-52 A,
  /// 2026-11-30), not drawn smaller to keep within its source's width,
  /// which left labels of one size at different sizes.
  double? _sourceSized(_Region r, Rect src, List<Rect> obstacles, Rect image) {
    final start = r.startSize;
    if (start <= r.fontSize) return null;
    final room =
        src.height +
        2 *
            math.min(
              _freeUp(src, obstacles, image),
              _freeDown(src, obstacles, image),
            );
    bool fits(double size) {
      final line = _measure(
        r.text,
        size,
        double.infinity,
        r.direction,
        r.textAlign,
        r.ink,
      );
      return line.width + _padX * 2 <= src.width &&
          line.height + _padY * 2 <= room;
    }

    if (!fits(r.fontSize)) return null;
    // Wider than its source at the size it starts from, it is fitted from
    // that size, widening, wrapping or shrinking (TR-52 A), rather than
    // drawn smaller to keep within its source's width.
    final atStart = _measure(
      r.text,
      start,
      double.infinity,
      r.direction,
      r.textAlign,
      r.ink,
    );
    if (atStart.width + _padX * 2 > src.width) return null;
    var low = r.fontSize;
    var high = start;
    if (fits(high)) return high;
    for (var i = 0; i < 10; i++) {
      final middle = (low + high) / 2;
      if (fits(middle)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low > r.fontSize * 1.05 ? low : null;
  }

  /// A strip just outside the edge of [source] its text is aligned to (its
  /// start, or its end for text aligned to its end), down the whole
  /// [image]: a plate crossing it moves that edge further out; null for
  /// centred text.
  Rect? _alignedEdge(_Region r, Rect source, Rect image) {
    final ltr = r.direction == TextDirection.ltr;
    final alignedLeft = switch (r.textAlign) {
      TextAlign.start => ltr,
      TextAlign.left => true,
      TextAlign.end => !ltr,
      TextAlign.right => false,
      _ => null,
    };
    if (alignedLeft == null) return null;
    return alignedLeft
        ? Rect.fromLTRB(
            source.left - 3,
            image.top,
            source.left - 2,
            image.bottom,
          )
        : Rect.fromLTRB(
            source.right + 2,
            image.top,
            source.right + 3,
            image.bottom,
          );
  }

  /// [r] placed among [obstacles] (IMG-7 A): on one line in its source box
  /// when it fits there, else in the free space it grows into, at the size
  /// it starts from ([_Region.startSize]) or as far below it as it must,
  /// kept the gap from the plates [claimed] before it; with the font size
  /// it got.
  (_Placed, double) _placeRegion(
    _Region r,
    List<Rect> obstacles,
    List<Rect> originals,
    Rect image, [
    List<Rect> claimed = const [],
  ]) {
    final src = r.rect;
    final baseFont = r.startSize;
    // Fast path: fits on one line within the source box, at the source's
    // own size where that is larger and it still fits.
    final grown = _sourceSized(r, src, obstacles, image);
    final lineFont = grown ?? baseFont;
    final oneLine = _measure(
      r.text,
      lineFont,
      double.infinity,
      r.direction,
      r.textAlign,
      r.ink,
    );
    if (grown != null ||
        (oneLine.width + _padX * 2 <= src.width &&
            oneLine.height + _padY * 2 <= src.height)) {
      final block = alignedOverlayRect(
        source: src,
        blockSize: Size(oneLine.width + _padX * 2, oneLine.height + _padY * 2),
        alignment: r.textAlign,
        image: image,
      );
      return (
        _Placed(
          block,
          layoutOverlayText(
            r.text,
            fontSize: lineFont,
            width: oneLine.width,
            direction: r.direction,
            alignment: r.textAlign,
            color: r.ink.colour,
            bold: r.ink.bold,
            locale: locale,
          ),
          r.background,
          r.shade,
        ),
        lineFont,
      );
    }

    // Grow into free space in priority order DOWN → UP → RIGHT → LEFT, each
    // stopping at the nearest neighbor box / image edge. After each grow we
    // re-measure the wrapped text into the current rect; the first rect that
    // fits at the base font wins. Only if the text still doesn't fit after
    // consuming ALL free space on every side do we shrink the font.
    var rect = src;
    // Whole words only (IMG-7 A): the matched size fits a box when the
    // wrapped text does and its longest word fits a line.
    final wordPerEm = overlayLongestWordPerEm(
      r.text,
      direction: r.direction,
      bold: r.ink.bold,
      locale: locale,
    );
    bool fits(Rect box) {
      final width = box.width - _padX * 2;
      if (wordPerEm * baseFont > width) return false;
      final tp = _measure(
        r.text,
        baseFont,
        width,
        r.direction,
        r.textAlign,
        r.ink,
      );
      return tp.width <= width && tp.height <= box.height - _padY * 2;
    }

    // RULE 1 — before free-growing, try to SNAP the width to the paragraph
    // box directly above or below (align their left/right edges) so stacked
    // plates share clean edges. Only adopt the snap if it doesn't collide
    // with another obstacle and actually adds width.
    final snapped = _snapWidthToVNeighbor(rect, originals, src, obstacles);
    // Widened for a one-line source's line, by a snap or by RULE 1b below:
    // the plate keeps that line (see the narrowing after the fit).
    var widened = false;
    if (snapped != null && !fits(rect)) {
      rect = snapped;
      widened = _isSingleLine(r);
    }

    // RULE 1b — a SHORT line (a heading, a label, a one-line caption) whose
    // translation outgrew it should widen before it grows taller. Growing
    // DOWN first turns "a few words" into a tall narrow column of wrapped
    // fragments, even when the space beside it is empty; the source was one
    // line, so the translation reads best as one line too.
    //
    // Deliberately conservative, because widening moves text away from where
    // the reader saw it:
    //   * single-line sources only — a real paragraph already has its shape,
    //     and reflowing one would fight the column the page is built on;
    //   * bounded by [_widenLimitFor], so the plate can reach a neighbouring
    //     text edge that justifies the width but not sprawl across open
    //     background just because nothing happens to be in the way;
    //   * it takes only the width the text NEEDS, not everything available;
    //   * and it is kept only if it actually buys the single line.
    // Anything else falls through to the ordinary DOWN-first growth.
    if (!fits(rect) && _isSingleLine(r)) {
      if (_widenSingleLine(r, rect, originals, obstacles, image, baseFont)
          case final wide?) {
        rect = wide;
        widened = true;
      }
    }

    if (!fits(rect)) {
      final down = _freeDown(rect, obstacles, image);
      rect = Rect.fromLTWH(rect.left, rect.top, rect.width, rect.height + down);
    }
    if (!fits(rect)) {
      final up = _freeUp(rect, obstacles, image);
      rect = Rect.fromLTWH(
        rect.left,
        rect.top - up,
        rect.width,
        rect.height + up,
      );
    }
    final growsTowardStart =
        r.textAlign == TextAlign.end || r.textAlign == TextAlign.right;
    if (r.textAlign == TextAlign.center && !fits(rect)) {
      final left = _freeLeft(rect, obstacles, image);
      final right = _freeRight(rect, obstacles, image);
      final balanced = math.min(left, right);
      rect = Rect.fromLTWH(
        rect.left - balanced,
        rect.top,
        rect.width + balanced * 2,
        rect.height,
      );
    }
    if (!fits(rect)) {
      final amount = growsTowardStart
          ? _freeLeft(rect, obstacles, image)
          : _freeRight(rect, obstacles, image);
      rect = growsTowardStart
          ? Rect.fromLTWH(
              rect.left - amount,
              rect.top,
              rect.width + amount,
              rect.height,
            )
          : Rect.fromLTWH(
              rect.left,
              rect.top,
              rect.width + amount,
              rect.height,
            );
    }
    if (!fits(rect)) {
      final amount = growsTowardStart
          ? _freeRight(rect, obstacles, image)
          : _freeLeft(rect, obstacles, image);
      rect = growsTowardStart
          ? Rect.fromLTWH(rect.left, rect.top, rect.width + amount, rect.height)
          : Rect.fromLTWH(
              rect.left - amount,
              rect.top,
              rect.width + amount,
              rect.height,
            );
    }

    // The matched size, else down to the floor, else only as far as it
    // must (IMG-7 A); then the plate shrinks back to the text's height, so
    // unused space stays free for later plates.
    double fitIn(Rect box) => fittedOverlayFontSize(
      r.text,
      base: baseFont,
      space: Size(box.width - _padX * 2, box.height - _padY * 2),
      direction: r.direction,
      alignment: r.textAlign,
      bold: r.ink.bold,
      locale: locale,
    );
    var size = fits(rect) ? baseFont : fitIn(rect);
    // Below the floor, text aligned to its end keeps that end where the
    // source's was rather than taking the space past it: a value in a
    // column stays in its column.
    if (growsTowardStart && size < baseFont * 0.75 && rect.right > src.right) {
      rect = Rect.fromLTRB(rect.left, rect.top, src.right, rect.bottom);
      size = fitIn(rect);
    }
    // A plate spreads sideways over the picture only as far as its text
    // needs (IMG-7 A): the narrowest width, no narrower than its source or
    // its longest word, at which the text still fits the height it has,
    // kept over its source by its alignment.
    var roomH = rect.height - _padY * 2;
    // A one-line source widened for its translation's one line, snapped to
    // a neighbour's width or widened by RULE 1b, keeps it there, however
    // much height it then took (the owner's REG-313 A: a longer
    // translation widens onto one line rather than wrapping under itself).
    // At its source's size (TR-52 A) a line is taller than an OCR box that
    // hugs the ink, so the plate grows down for it, and narrowed within
    // that height it would wrap.
    if (widened) {
      final line = _measure(
        r.text,
        size,
        double.infinity,
        r.direction,
        r.textAlign,
        r.ink,
      );
      // Half a pixel's slack: the widened width is the line's own, summed
      // in doubles, and can fall short of it by a rounding.
      if (line.width + _padX * 2 <= rect.width + 0.5) {
        roomH = math.min(roomH, line.height);
      }
    }
    bool fitsWidth(double w) =>
        _measure(
          r.text,
          size,
          w - _padX * 2,
          r.direction,
          r.textAlign,
          r.ink,
        ).height <=
        roomH;
    final minW = math.min(
      rect.width,
      math.max(src.width, wordPerEm * size + _padX * 2 + 1),
    );
    if (rect.width > minW + 1 && fitsWidth(rect.width)) {
      var lo = minW, hi = rect.width;
      if (fitsWidth(lo)) {
        hi = lo;
      } else {
        for (var i = 0; i < 12; i++) {
          final mid = (lo + hi) / 2;
          if (fitsWidth(mid)) {
            hi = mid;
          } else {
            lo = mid;
          }
        }
      }
      final w = hi;
      final left = switch (r.textAlign) {
        TextAlign.center => src.center.dx - w / 2,
        TextAlign.end || TextAlign.right => src.right - w,
        _ => src.left,
      }.clamp(rect.left, math.max(rect.left, rect.right - w).toDouble());
      rect = Rect.fromLTWH(left, rect.top, w, rect.height);
    }
    final measured = _measure(
      r.text,
      size,
      rect.width - _padX * 2,
      r.direction,
      r.textAlign,
      r.ink,
    );
    if (measured.height + _padY * 2 <= rect.height) {
      rect = _shrinkHeightAnchored(src, rect, measured.height + _padY * 2);
    }
    // RULE 2 — the plate must always cover AT LEAST the source text region, so
    // a short translation still fully masks the original text underneath.
    rect = _coverSource(rect, src);
    rect = _alignedCollisionFreeRect(r, rect, src, obstacles, image, claimed);
    final finalPainter = layoutOverlayText(
      r.text,
      fontSize: size,
      width: rect.width - _padX * 2,
      direction: r.direction,
      alignment: r.textAlign,
      color: r.ink.colour,
      bold: r.ink.bold,
      locale: locale,
    );
    return (_Placed(rect, finalPainter, r.background, r.shade), size);
  }

  /// Widens a single-line [rect] just enough to keep its translation on one
  /// line, or null when that can't be done without overreaching.
  ///
  /// The width is bounded on each side by [_widenLimitFor]: the plate may reach
  /// the edge of a text block that is vertically near and horizontally aligned
  /// with it — the evidence that the column really is that wide — but not
  /// wander into open background merely because nothing is there to stop it.
  /// Free space alone is not a reason to occupy it.
  Rect? _widenSingleLine(
    _Region r,
    Rect rect,
    List<Rect> originals,
    List<Rect> obstacles,
    Rect image,
    double fontSize,
  ) {
    final leftLimit = _widenLimitFor(rect, originals, image, toRight: false);
    final rightLimit = _widenLimitFor(rect, originals, image, toRight: true);
    // Never past a real obstacle, whatever the neighbours suggest.
    final freeLeft = math.min(_freeLeft(rect, obstacles, image), leftLimit);
    final freeRight = math.min(_freeRight(rect, obstacles, image), rightLimit);
    if (freeLeft <= 0 && freeRight <= 0) return null;

    // How much width the text actually needs on one line, at the size it
    // starts from — asking for more would claim space a later region could
    // use.
    final oneLine = _measure(
      r.text,
      fontSize,
      double.infinity,
      r.direction,
      r.textAlign,
      r.ink,
    );
    final need = oneLine.width + _padX * 2 - rect.width;
    if (need <= 0) return null;
    if (need > freeLeft + freeRight) return null; // can't win; wrap instead

    // Spend the growth on the side the text runs toward, so the plate stays
    // under the words the reader is looking at.
    final growsTowardStart =
        r.textAlign == TextAlign.end || r.textAlign == TextAlign.right;
    double takeLeft;
    double takeRight;
    if (r.textAlign == TextAlign.center) {
      final half = need / 2;
      takeLeft = math.min(half, freeLeft);
      takeRight = math.min(need - takeLeft, freeRight);
      takeLeft = math.min(need - takeRight, freeLeft);
    } else if (growsTowardStart) {
      takeLeft = math.min(need, freeLeft);
      takeRight = math.min(need - takeLeft, freeRight);
    } else {
      takeRight = math.min(need, freeRight);
      takeLeft = math.min(need - takeRight, freeLeft);
    }
    return Rect.fromLTRB(
      rect.left - takeLeft,
      rect.top,
      rect.right + takeRight,
      rect.bottom,
    );
  }

  /// How far [rect] may widen on one side before it stops being justified by
  /// the page's own layout.
  ///
  /// The limit is the far edge of the nearest text block that is (a) vertically
  /// close — within a couple of line heights, so it belongs to the same visual
  /// group — and (b) horizontally aligned with this one on the side we are
  /// growing from. That block is the evidence the column extends this far. With
  /// no such neighbour the box may still gain half its own width, enough to
  /// absorb a translation that runs a little long without visibly drifting.
  double _widenLimitFor(
    Rect rect,
    List<Rect> originals,
    Rect image, {
    required bool toRight,
  }) {
    final near = rect.height * 2.5;
    // With no neighbour to point at, allow a modest drift: enough that a
    // translation running longer than its source still reads as one line, but
    // far short of letting a stray label span the page. Scaled by LINE HEIGHT
    // rather than box width, because a two-word label has a tiny width and
    // would otherwise be allowed almost nothing.
    var limit = math.max(rect.width * 0.5, rect.height * 2.0);
    for (final o in originals) {
      if (identical(o, rect)) continue;
      // Vertically near: directly above or below, not across the page.
      final vGap = o.top >= rect.bottom
          ? o.top - rect.bottom
          : (rect.top >= o.bottom ? rect.top - o.bottom : 0.0);
      if (vGap > near) continue;
      // Horizontally related: the blocks share a column, i.e. they overlap
      // horizontally rather than sitting side by side.
      if (o.right <= rect.left || o.left >= rect.right) continue;
      final reach = toRight ? o.right - rect.right : rect.left - o.left;
      if (reach > limit) limit = reach;
    }
    return math.max(0.0, limit);
  }

  /// Whether [r] came from a SINGLE line of source text — a heading, a label, a
  /// caption — rather than a wrapped paragraph.
  ///
  /// Read from the source geometry, not the translation: a region built from
  /// one recognized line was one line on the page, however long its translation
  /// turns out to be. Regions merged from several lines report several source
  /// rects and are left alone, so this never reflows a real paragraph.
  bool _isSingleLine(_Region r) => r.sourceRects.length == 1;

  bool _isOwnSourceObstacle(Rect obstacle, List<Rect> sources) {
    for (final source in sources) {
      final inter = obstacle.intersect(source);
      if (inter.width <= 0 || inter.height <= 0) continue;
      final obstacleArea = obstacle.width * obstacle.height;
      if (obstacleArea > 0 &&
          inter.width * inter.height / obstacleArea >= 0.8) {
        return true;
      }
    }
    return false;
  }

  /// [r] laid over the block its source lines took, when it is a paragraph
  /// of two or more lines stacked one under another and its translation
  /// fits that block ([paragraphFill]): its text at the fill size, its
  /// lines the source's pitch apart, the first centred on the first source
  /// line, its plate below the [claimed] plates placed above it. Null
  /// otherwise.
  _Placed? _filledParagraph(_Region r, Rect image, List<Rect> claimed) {
    if (r.sourceRects.length < 2) return null;
    final lines = [...r.sourceRects]
      ..sort((a, b) => a.center.dy.compareTo(b.center.dy));
    final gaps = [
      for (var i = 1; i < lines.length; i++)
        lines[i].center.dy - lines[i - 1].center.dy,
    ]..sort();
    final shortest = lines.map((l) => l.height).reduce(math.min);
    if (gaps.first < shortest / 2) return null;
    final pitch = gaps[gaps.length ~/ 2];
    final width = r.rect.width - _padX * 2;
    final fill = paragraphFill(
      r.text,
      base: r.fontSize,
      // Up to the source's own size too, measured from its letters' ink,
      // as one-line text grows to it.
      maxSize: math.max(r.fillLimit, r.realSize ?? 0),
      width: width,
      pitch: pitch,
      lines: lines.length,
      direction: r.direction,
      alignment: r.textAlign,
      bold: r.ink.bold,
      locale: locale,
    );
    if (fill == null) return null;
    final painter = layoutOverlayText(
      r.text,
      fontSize: fill.fontSize,
      width: width,
      direction: r.direction,
      alignment: r.textAlign,
      color: r.ink.colour,
      bold: r.ink.bold,
      lineHeight: fill.lineHeight,
      locale: locale,
    );
    // Its first line centred on the first source line, the others the
    // pitch apart: its box centred on the rows it takes, as its height can
    // round away from theirs.
    final rows = painter.computeLineMetrics().length;
    final shift = (rows * pitch - painter.height) / 2;
    final textTop = (lines.first.center.dy - pitch / 2 + shift)
        .clamp(image.top, math.max(image.top, image.bottom - painter.height))
        .toDouble();
    final top = filledParagraphTop(
      textTop: textTop,
      block: r.rect,
      firstLine: lines.first.top,
      claimed: claimed,
      gap: _gap,
    );
    return _Placed(
      Rect.fromLTRB(r.rect.left, top, r.rect.right, textTop + painter.height),
      painter,
      r.background,
      r.shade,
      textTop,
    );
  }

  /// Expands [rect] so it fully contains [src] (never smaller than the original
  /// text region), so the semi-transparent plate always masks the source text.
  Rect _coverSource(Rect rect, Rect src) {
    final left = rect.left < src.left ? rect.left : src.left;
    final top = rect.top < src.top ? rect.top : src.top;
    final right = rect.right > src.right ? rect.right : src.right;
    final bottom = rect.bottom > src.bottom ? rect.bottom : src.bottom;
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// [fitted] moved, short of [obstacles], toward where its alignment
  /// puts it over [source]. It may lap a line's box by the gap, as before,
  /// but keeps the gap from a plate in [claimed], drawn before it, as its
  /// fitting did (TR-45 A): a one-line translation at its source's size
  /// (TR-52 A) is taller than its box, so it is moved, and lapping the
  /// bounds of a column grown to its strokes it covered their edge (TR-48
  /// C).
  Rect _alignedCollisionFreeRect(
    _Region region,
    Rect fitted,
    Rect source,
    List<Rect> obstacles,
    Rect image, [
    List<Rect> claimed = const [],
  ]) {
    final desired = alignedOverlayRect(
      source: source,
      blockSize: fitted.size,
      alignment: region.textAlign,
      image: image,
    );
    final minLeft = math.max(image.left, source.right - desired.width);
    final maxLeft = math.min(image.right - desired.width, source.left);
    final minTop = math.max(image.top, source.bottom - desired.height);
    final maxTop = math.min(image.bottom - desired.height, source.top);
    if (minLeft > maxLeft || minTop > maxTop) return fitted.intersect(image);

    final lefts = <double>{
      desired.left.clamp(minLeft, maxLeft),
      fitted.left.clamp(minLeft, maxLeft),
      minLeft,
      maxLeft,
    };
    final tops = <double>{
      desired.top.clamp(minTop, maxTop),
      fitted.top.clamp(minTop, maxTop),
      minTop,
      maxTop,
    };
    for (final obstacle in obstacles) {
      lefts
        ..add((obstacle.left - _gap - desired.width).clamp(minLeft, maxLeft))
        ..add((obstacle.right + _gap).clamp(minLeft, maxLeft));
      tops
        ..add((obstacle.top - _gap - desired.height).clamp(minTop, maxTop))
        ..add((obstacle.bottom + _gap).clamp(minTop, maxTop));
    }

    Rect? best;
    var bestDistance = double.infinity;
    for (final left in lefts) {
      for (final top in tops) {
        final candidate = Rect.fromLTWH(
          left,
          top,
          desired.width,
          desired.height,
        );
        final collides =
            obstacles.any(
              (obstacle) =>
                  obstacle.left < candidate.right - _gap &&
                  obstacle.right > candidate.left + _gap &&
                  obstacle.top < candidate.bottom - _gap &&
                  obstacle.bottom > candidate.top + _gap,
            ) ||
            claimed.any(
              (plate) =>
                  plate.left < candidate.right + _gap &&
                  plate.right > candidate.left - _gap &&
                  plate.top < candidate.bottom + _gap &&
                  plate.bottom > candidate.top - _gap,
            );
        if (collides) continue;
        final distance =
            (candidate.left - desired.left).abs() +
            (candidate.top - desired.top).abs();
        if (distance < bestDistance) {
          best = candidate;
          bestDistance = distance;
        }
      }
    }
    return best ?? fitted;
  }

  /// RULE 1: if the paragraph box directly ABOVE or BELOW [src] (same column —
  /// its horizontal range overlaps) is wider, returns [rect] widened so its
  /// left/right edges align with that neighbor's — but only if the widened rect
  /// doesn't collide with any [obstacles]. Returns null when there's no wider
  /// aligned neighbor or the alignment would overlap something.
  Rect? _snapWidthToVNeighbor(
    Rect rect,
    List<Rect> originals,
    Rect src,
    List<Rect> obstacles,
  ) {
    Rect? best;
    for (final o in originals) {
      if (identical(o, src)) continue;
      // Directly above or below: horizontal ranges overlap, vertically adjacent
      // (within ~2× line height so we only snap to a real stacked neighbor).
      final hOverlap = o.left < src.right && o.right > src.left;
      if (!hOverlap) continue;
      final above =
          o.bottom <= src.top && (src.top - o.bottom) < src.height * 2;
      final below =
          o.top >= src.bottom && (o.top - src.bottom) < src.height * 2;
      if (!above && !below) continue;
      // Only widen (align to a WIDER neighbor); never shrink below src.
      final left = o.left < rect.left ? o.left : rect.left;
      final right = o.right > rect.right ? o.right : rect.right;
      if (right - left <= rect.width) continue; // no gain
      final cand = Rect.fromLTRB(left, rect.top, right, rect.bottom);
      // Reject if aligning would overlap any OTHER obstacle (not the neighbor).
      final collides = obstacles.any(
        (ob) =>
            !identical(ob, o) &&
            ob.left < cand.right - _gap &&
            ob.right > cand.left + _gap &&
            ob.top < cand.bottom - _gap &&
            ob.bottom > cand.top + _gap,
      );
      if (collides) continue;
      if (best == null || cand.width > best.width) best = cand;
    }
    return best;
  }

  /// Trims a grown [rect] back to height [needH] while keeping it covering the
  /// source box: shrink from whichever side(s) grew beyond the source, biasing
  /// to keep the plate centered on [src].
  Rect _shrinkHeightAnchored(Rect src, Rect grown, double needH) {
    if (needH >= grown.height) return grown;
    // Center the needed height on the source box, then clamp inside the grown
    // rect so we never exceed the space we actually claimed.
    var top = src.top + (src.height - needH) / 2;
    if (top < grown.top) top = grown.top;
    if (top + needH > grown.bottom) top = grown.bottom - needH;
    return Rect.fromLTWH(grown.left, top, grown.width, needH);
  }

  /// Free width to the right of [src]: distance to the nearest obstacle whose
  /// vertical range overlaps [src] and sits to its right, clamped to the image.
  double _freeRight(Rect src, List<Rect> obstacles, Rect image) {
    var nearest = image.right;
    for (final o in obstacles) {
      final vOverlap = o.top < src.bottom && o.bottom > src.top;
      if (vOverlap && o.left >= src.right && o.left < nearest) nearest = o.left;
    }
    return ((nearest - _gap) - src.right).clamp(0.0, double.infinity);
  }

  /// Free width to the LEFT of [src]: distance from its left edge to the nearest
  /// obstacle whose vertical range overlaps it and sits to its left, clamped to
  /// the image.
  double _freeLeft(Rect src, List<Rect> obstacles, Rect image) {
    var nearest = image.left;
    for (final o in obstacles) {
      final vOverlap = o.top < src.bottom && o.bottom > src.top;
      if (vOverlap && o.right <= src.left && o.right > nearest) {
        nearest = o.right;
      }
    }
    return (src.left - (nearest + _gap)).clamp(0.0, double.infinity);
  }

  /// Free height below [widened]: distance to the nearest obstacle whose
  /// horizontal range overlaps it and sits below, clamped to the image.
  /// Free height BELOW [widened]: distance from its bottom to the nearest
  /// obstacle below whose horizontal range overlaps it, clamped to the image.
  double _freeDown(Rect widened, List<Rect> obstacles, Rect image) {
    var nearest = image.bottom;
    for (final o in obstacles) {
      final hOverlap = o.left < widened.right && o.right > widened.left;
      if (hOverlap && o.top >= widened.bottom && o.top < nearest) {
        nearest = o.top;
      }
    }
    return ((nearest - _gap) - widened.bottom).clamp(0.0, double.infinity);
  }

  /// Free height ABOVE [widened]: distance from its top to the nearest obstacle
  /// above whose horizontal range overlaps it, clamped to the image.
  double _freeUp(Rect widened, List<Rect> obstacles, Rect image) {
    var nearest = image.top;
    for (final o in obstacles) {
      final hOverlap = o.left < widened.right && o.right > widened.left;
      if (hOverlap && o.bottom <= widened.top && o.bottom > nearest) {
        nearest = o.bottom;
      }
    }
    return (widened.top - (nearest + _gap)).clamp(0.0, double.infinity);
  }

  TextPainter _measure(
    String text,
    double fontSize,
    double maxW,
    TextDirection direction,
    TextAlign textAlign,
    OverlayInk ink,
  ) => measureOverlayText(
    text,
    fontSize: fontSize,
    maxWidth: maxW,
    direction: direction,
    alignment: textAlign,
    color: ink.colour,
    bold: ink.bold,
    locale: locale,
  );

  /// Collapses near-duplicate (IoU>0.8) and nested (small >90% inside big)
  /// regions, concatenating text into the surviving container. Keeps all text.
  List<_Region> _mergeOverlaps(List<_Region> input) {
    final regions = [...input];
    final merged = <_Region>[];
    // Process largest-first so small nested boxes fold into their container.
    regions.sort(
      (a, b) => (b.rect.width * b.rect.height).compareTo(
        a.rect.width * a.rect.height,
      ),
    );
    for (final r in regions) {
      _Region? into;
      for (final m in merged) {
        final inter = m.rect.intersect(r.rect);
        if (inter.width <= 0 || inter.height <= 0) continue;
        final interArea = inter.width * inter.height;
        final rArea = r.rect.width * r.rect.height;
        final mArea = m.rect.width * m.rect.height;
        final iou = interArea / (rArea + mArea - interArea);
        final containedInM = interArea / rArea; // fraction of r inside m
        if (iou > 0.8 || containedInM > 0.9) {
          into = m;
          break;
        }
      }
      if (into != null) {
        // Fold this text into the container (avoid duplicating identical text).
        if (!into.text.contains(r.text) && !r.text.contains(into.text)) {
          into.text = '${into.text} ${r.text}';
        }
        into.sourceRects.addAll(r.sourceRects);
        into.realSize = null;
      } else {
        merged.add(
          _Region(
            rect: r.rect,
            text: r.text,
            sourceRects: [...r.sourceRects],
            fontSize: r.fontSize,
            fillLimit: r.fillLimit,
            realSize: r.realSize,
            measured: r.measured,
            direction: r.direction,
            textAlign: r.textAlign,
            background: r.background,
            shade: r.shade,
            ink: r.ink,
            keepClear: r.keepClear,
          ),
        );
      }
    }
    return merged;
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      old.image != image || old.boxes != boxes;
}

/// A mutable placed region during layout: the (adjusted) screen rect + the text.
class _Region {
  _Region({
    required this.rect,
    required this.text,
    required this.sourceRects,
    required this.fontSize,
    double? fillLimit,
    this.realSize,
    this.measured = false,
    required this.direction,
    required this.textAlign,
    required this.background,
    this.shade,
    required this.ink,
    this.keepClear = const [],
  }) : fillLimit = fillLimit ?? fontSize;

  Rect rect;
  String text;
  final List<Rect> sourceRects;
  final double fontSize;

  /// How far a filled paragraph may grow: the source's real size, its
  /// matched size times how much taller its ink is than its OCR boxes
  /// (ocrInkHeightRatio).
  final double fillLimit;

  /// The source's text size, when measured (_BoxLook.realSize): a one-line
  /// translation starts from it ([startSize]), a paragraph fills up to it;
  /// none once another region is folded into this one.
  double? realSize;

  /// The size its translation is placed from (the owner's TR-52 A,
  /// 2026-11-30): a one-line unit whose source's size was measured larger
  /// than its matched size starts from that size, at most 1.5 times the
  /// matched size, and widens, wraps or shrinks from there, its floor
  /// (IMG-7 A) three quarters of it, the walls' (IMG-10 B) three quarters
  /// of its matched size (SE-TR-52 B); any other unit from its matched size.
  /// So labels of one size are drawn at one size, whether or not their
  /// translations are wider than their sources.
  double get startSize {
    final real = realSize;
    if (real == null || sourceRects.length != 1 || real <= fontSize * 1.05) {
      return fontSize;
    }
    return math.min(real, fontSize * 1.5);
  }

  /// Whether its ink height was measured (ocrInkHeightRatio): on a flat
  /// background, its ink ending at a blank row above and below.
  final bool measured;

  /// This region with its sizes scaled by [factor] (tightBoxScale).
  _Region scaled(double factor) => _Region(
    rect: rect,
    text: text,
    sourceRects: sourceRects,
    fontSize: fontSize * factor,
    fillLimit: math.max(fillLimit, fontSize * factor),
    realSize: realSize,
    measured: measured,
    direction: direction,
    textAlign: textAlign,
    background: background,
    shade: shade,
    ink: ink,
    keepClear: keepClear,
  );

  /// A label's icon, when it was left out of its [rect]: a place the
  /// translation keeps clear of (_BoxLook).
  final List<Rect> keepClear;
  final TextDirection direction;
  final TextAlign textAlign;
  final Color background;

  /// Its plates' light falling off across them; none, [background].
  final OverlayPlateShade? shade;
  final OverlayInk ink;
}

/// A finalized overlay: the plate rect + the laid-out text to paint in it.
class _Placed {
  const _Placed(
    this.rect,
    this.painter,
    this.background, [
    this.shade,
    this.textTop,
  ]);
  final Rect rect;
  final TextPainter painter;
  final Color background;
  final OverlayPlateShade? shade;

  /// Where its text's box starts, when not centred on [rect]: a filled
  /// paragraph whose plate gave up room to a plate above keeps its lines
  /// on its source's (TR-49.1 A).
  final double? textTop;

  /// The top of its text's box as drawn.
  double get top => textTop ?? rect.top + (rect.height - painter.height) / 2;

  Paint get plate => shade?.paint() ?? (Paint()..color = background);
}

/// The lists a drawing was made from, by identity, and its language.
class _DrawnFrom {
  _DrawnFrom.of(TranslateImageOverlay w)
    : boxes = w.boxes,
      obstacles = w.obstacles,
      walls = w.walls,
      locale = w.textLocale;

  final List<OcrBox> boxes;
  final List<List<double>> obstacles;
  final List<List<double>> walls;
  final Locale? locale;

  bool matches(TranslateImageOverlay w) =>
      identical(boxes, w.boxes) &&
      identical(obstacles, w.obstacles) &&
      identical(walls, w.walls) &&
      locale == w.textLocale;
}

/// A box's pixel analysis (_OverlayPainter._lookOf).
class _BoxLook {
  const _BoxLook({
    required this.sourceRects,
    required this.background,
    this.shade,
    required this.inkRatio,
    this.realSize,
    this.textRect,
    this.keepClear = const [],
    required this.textAlign,
  });

  /// Its erase masks, grown over the strokes they missed.
  final List<Rect> sourceRects;
  final Color background;

  /// Its plates' light falling off across them (overlayPlateShade).
  final OverlayPlateShade? shade;

  /// Its text's ink height over its boxes', when measured.
  final double? inkRatio;

  /// The source's text size, from the height its lines' ink spans
  /// (sourceTextSize), when measured.
  final double? realSize;

  /// A one-line source's text, its icon left out, when its OCR box took one
  /// in: the translation's place.
  final Rect? textRect;

  /// Then the icon's place, which its translation keeps clear of.
  final List<Rect> keepClear;
  final TextAlign textAlign;
}

/// A vertical column's pixel samples (_OverlayPainter._paintColumn).
class _ColumnLook {
  const _ColumnLook(this.colour, this.grown);

  /// Its plate's colour.
  final Color colour;

  /// Its source columns, grown over the strokes they missed.
  final List<Rect> grown;
}

/// A column grown to its strokes before anything is laid out (TR-48 C):
/// its source lines, its pixel samples and the bounds of both.
class _GrownColumn {
  const _GrownColumn(this.sources, this.look, this.bounds);
  final List<Rect> sources;
  final _ColumnLook look;
  final Rect bounds;
}

/// The overlay's pixel analysis of one picture, kept across the drawings of
/// a run while the picture, its size, its obstacles and its walls stay
/// (TR-44 line 1): each level unit's, each turned unit's plate colour, each
/// column's samples, and the units of a page photographed off level.
class _OverlayLooks {
  final boxes = <OcrBox, _BoxLook>{};
  final turned = <OcrBox, Color>{};
  final columns = <OcrBox, _ColumnLook>{};

  /// The frame a page photographed off level was last laid out in.
  _TiltFrame? tilt;

  void clear() {
    boxes.clear();
    turned.clear();
    columns.clear();
    tilt = null;
  }

  /// Lets go of the analyses of boxes no longer drawn.
  void keepOnly(Set<OcrBox> live) {
    boxes.removeWhere((box, _) => !live.contains(box));
    turned.removeWhere((box, _) => !live.contains(box));
    columns.removeWhere((box, _) => !live.contains(box));
    tilt?.keepOnly(live);
  }
}

/// A page photographed off level as laid out level, turned by its [tilt]
/// (_OverlayPainter.paint): its obstacles and walls in that frame, and each
/// unit at the tilt by its box, with the upright box it is laid out as and
/// that box's analysis. Kept only while the tilt and the lines and walls in
/// the frame are the same: the tilt is the median of the units drawn, and a
/// line a unit holds turns by its quad, so a batch's new units can change
/// them.
class _TiltFrame {
  _TiltFrame(this.tilt, this.size, this.obstacles, this.walls);

  final double tilt;
  final Size size;
  final List<List<double>> obstacles;
  final List<List<double>> walls;
  final upright = <OcrBox, OcrBox>{};
  final looks = <OcrBox, _BoxLook>{};

  bool matches(
    double tilt,
    Size size,
    List<List<double>> obstacles,
    List<List<double>> walls,
  ) =>
      tilt == this.tilt &&
      size == this.size &&
      _sameRects(obstacles, this.obstacles) &&
      _sameRects(walls, this.walls);

  void keepOnly(Set<OcrBox> live) {
    upright.removeWhere((box, _) => !live.contains(box));
    final kept = Set<OcrBox>.identity()..addAll(upright.values);
    looks.removeWhere((box, _) => !kept.contains(box));
  }

  static bool _sameRects(List<List<double>> a, List<List<double>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.length != y.length) return false;
      for (var j = 0; j < x.length; j++) {
        if (x[j] != y[j]) return false;
      }
    }
    return true;
  }
}
