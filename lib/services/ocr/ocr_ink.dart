import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'ocr_text_role.dart' show isOcrCjkRune;

// A line's text colour (design §5.10) and stroke weight, read from the crop
// it was recognized from: lines of clearly different colour are not one
// translation unit, and drawing matches the source's colour and weight
// (IMG-8 A).

/// The text in a line's crop: its [colour], as 0xAARRGGBB, the [weight] of
/// its strokes, 1 where Latin text turns bold, or null when there is too
/// little ink to tell, and the [background] around it, 0xAARRGGBB.
typedef OcrInk = ({int colour, double? weight, int background});

/// The colour of the text in [crop], as 0xAARRGGBB, or null when it holds
/// none ([ocrInkOf]).
int? ocrInkColour(img.Image crop) => ocrInkOf(crop)?.colour;

/// The text in [crop], or null when it holds none. The crop's border, the
/// padding around the text, is the background; pixels at least 60 levels
/// from it are text, when they are at least 1% of the crop. The colour is the
/// per-channel median of the text's cores, its quarter farthest from the
/// background: in small text most inked pixels are antialiased edge, which
/// reads 14 px black text as mid grey.
///
/// The weight (IMG-8) is the strokes' width, twice their inked area over
/// their outline, less 0.3 px of blur, over the height the text spans, as a
/// share of where bold begins for Latin text that tall ([_strokeWeight],
/// [ocrLooksBold]). Area counts antialiased pixels in part, so blur and JPEG
/// move it little.
OcrInk? ocrInkOf(img.Image crop) {
  final w = crop.width, h = crop.height;
  if (w < 4 || h < 4) return null;
  // Red, green and blue of every pixel, from the byte buffer for 8-bit RGB
  // and RGBA as `ocr_tensor.dart` reads them, else pixel by pixel.
  final rgb = Uint8List(w * h * 3);
  final data = crop.data;
  final channels = crop.numChannels;
  if (data is img.ImageDataUint8 && !crop.hasPalette && channels >= 3) {
    final bytes = data.data;
    final stride = data.rowStride;
    var o = 0;
    for (var y = 0; y < h; y++) {
      var i = y * stride;
      for (var x = 0; x < w; x++, i += channels) {
        rgb[o++] = bytes[i];
        rgb[o++] = bytes[i + 1];
        rgb[o++] = bytes[i + 2];
      }
    }
  } else {
    var o = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = crop.getPixel(x, y);
        rgb[o++] = (p.rNormalized * 255).round();
        rgb[o++] = (p.gNormalized * 255).round();
        rgb[o++] = (p.bNormalized * 255).round();
      }
    }
  }
  final border = [
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
  ];
  var borderCount = 0;
  for (var y = 0; y < h; y++) {
    final inner = y >= 2 && y < h - 2;
    for (var x = 0; x < w; x++) {
      if (inner && x >= 2 && x < w - 2) continue;
      final i = (y * w + x) * 3;
      border[0][rgb[i]]++;
      border[1][rgb[i + 1]]++;
      border[2][rgb[i + 2]]++;
      borderCount++;
    }
  }
  final pr = _median(border[0], borderCount);
  final pg = _median(border[1], borderCount);
  final pb = _median(border[2], borderCount);
  // Each pixel's distance from the background, then the text's: those at
  // least 60 away.
  final distances = Int32List(w * h);
  final byDistance = List<int>.filled(443, 0);
  var inkCount = 0;
  for (var i = 0, p = 0; i < rgb.length; i += 3, p++) {
    final dr = rgb[i] - pr, dg = rgb[i + 1] - pg, db = rgb[i + 2] - pb;
    final d = math.sqrt(dr * dr + dg * dg + db * db).floor();
    distances[p] = d;
    if (d < 60) continue;
    byDistance[d]++;
    inkCount++;
  }
  if (inkCount * 100 < w * h) return null;
  // The distance the farthest quarter of the text starts at.
  var core = 442;
  for (var seen = 0; core > 60; core--) {
    seen += byDistance[core];
    if (seen * 4 >= inkCount) break;
  }
  final ink = [
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
  ];
  var coreCount = 0;
  for (var i = 0, p = 0; i < rgb.length; i += 3, p++) {
    if (distances[p] < core) continue;
    ink[0][rgb[i]]++;
    ink[1][rgb[i + 1]]++;
    ink[2][rgb[i + 2]]++;
    coreCount++;
  }
  final c = [for (final channel in ink) _median(channel, coreCount)];
  return (
    // Opaque, as 0xAARRGGBB.
    colour: (0xFF << 24) | (c[0] << 16) | (c[1] << 8) | c[2],
    background: (0xFF << 24) | (pr << 16) | (pg << 8) | pb,
    weight: _strokeWeight(
      distances,
      w,
      h,
      core,
      lightOnDark: _luma(c[0], c[1], c[2]) > _luma(pr, pg, pb),
    ),
  );
}

/// How heavy the strokes are ([ocrInkOf]): their width over the text's
/// height, over the most Latin regular text measures at that height, so
/// that 1 is where bold begins.
///
/// Inked area counts each text pixel by how near it comes to the core
/// distance [core]; the outline and the height are taken where pixels pass
/// half of it. The width loses 0.3 px of blur. A blob reaching the crop's
/// top or bottom edge with no pixel as far from the background as the
/// text's core is left out: something else showing past the text in another
/// colour, such as the wall around a small tilted sign or the next line.
///
/// Measured on Roboto drawn by Flutter (as phone screenshots are) and by
/// PIL (as print, clean, noisy and JPEG): regular text weighs more the taller
/// it is, 0.045 to 0.066 at 12 to 18 px and up to 0.088 at 48 to 60 px, and
/// bold 0.072 to 0.108 and 0.093 to 0.146. So dark text is bold from
/// 0.075 at 15 px tall, 0.016 more each time the height doubles, between
/// 0.064 and 0.098. Light text on a darker ground, as Flutter and phones
/// draw it, comes out heavier and flatter: regular up to 0.106, bold from
/// 0.111, so it is bold from 0.105.
double? _strokeWeight(
  Int32List distances,
  int w,
  int h,
  int core, {
  required bool lightOnDark,
}) {
  final half = core / 2;
  final outside = _strayAtTopOrBottom(distances, w, h, core);
  var area = 0.0;
  var outline = 0;
  var top = -1, bottom = -1;
  for (var y = 0; y < h; y++) {
    var rowInk = false;
    for (var x = 0; x < w; x++) {
      final p = y * w + x;
      final d = outside[p] ? 0 : distances[p];
      if (d >= 60) area += d >= core ? 1 : d / core;
      final inked = d >= half;
      if (inked) rowInk = true;
      if (x + 1 < w && inked != (!outside[p + 1] && distances[p + 1] >= half)) {
        outline++;
      }
      if (y + 1 < h && inked != (!outside[p + w] && distances[p + w] >= half)) {
        outline++;
      }
    }
    if (rowInk) {
      if (top < 0) top = y;
      bottom = y;
    }
  }
  if (outline == 0 || top < 0) return null;
  final height = bottom - top + 1;
  final width = 2 * area / outline - 0.3;
  final bold = lightOnDark
      ? 0.105
      : (0.075 + 0.016 * math.log(height / 15) / math.ln2).clamp(0.064, 0.098);
  return width / height / bold;
}

/// The blobs of ink (pixels 60 levels or more from the background, joined
/// side by side) that reach the crop's top or bottom row and hold no pixel
/// [core] or more from the background: not the text.
List<bool> _strayAtTopOrBottom(Int32List distances, int w, int h, int core) {
  final outside = List<bool>.filled(w * h, false);
  final seen = List<bool>.filled(w * h, false);
  for (final start in [
    for (var x = 0; x < w; x++) ...[x, (h - 1) * w + x],
  ]) {
    if (seen[start] || distances[start] < 60) continue;
    final blob = <int>[];
    var text = false;
    final stack = [start];
    seen[start] = true;
    while (stack.isNotEmpty) {
      final p = stack.removeLast();
      blob.add(p);
      if (distances[p] >= core) text = true;
      final x = p % w;
      for (final q in [
        if (x > 0) p - 1,
        if (x + 1 < w) p + 1,
        if (p >= w) p - w,
        if (p + w < w * h) p + w,
      ]) {
        if (!seen[q] && distances[q] >= 60) {
          seen[q] = true;
          stack.add(q);
        }
      }
    }
    if (!text) {
      for (final p in blob) {
        outside[p] = true;
      }
    }
  }
  return outside;
}

/// Relative luminance's weights on the sRGB channels, enough to tell which
/// of two colours is the lighter.
double _luma(int r, int g, int b) => 0.2126 * r + 0.7152 * g + 0.0722 * b;

/// Whether text whose strokes weigh [weight] ([ocrInkOf]) reads bold: from
/// 1 for Latin text. Han, kana and Hangul run thinner at the same weight,
/// four fifths of Latin's between regular and bold Noto Sans CJK (PIL, 18 to
/// 60 px), so they are bold from 0.8. [text] decides which applies: CJK when
/// at least half its letters are.
bool ocrLooksBold(double? weight, String text) {
  if (weight == null || !weight.isFinite) return false;
  var cjk = 0, letters = 0;
  for (final rune in text.runes) {
    if (rune <= 0x20) continue;
    letters++;
    if (isOcrCjkRune(rune)) cjk++;
  }
  return weight >= (cjk * 2 >= letters && cjk > 0 ? 0.8 : 1);
}

int _median(List<int> histogram, int count) {
  var seen = 0;
  for (var v = 0; v < 256; v++) {
    seen += histogram[v];
    if (seen * 2 > count) return v;
  }
  return 255;
}

/// Whether backgrounds [a] and [b] (0xAARRGGBB, null when unknown) are of
/// clearly different colours (review 2026-11-23): a chat's blue bubble and
/// the page, a card and the page. Farther than inks must be: a photographed
/// page in light and in shade is one.
bool ocrBackgroundsApart(int? a, int? b) {
  if (a == null || b == null) return false;
  final dr = ((a >> 16) & 255) - ((b >> 16) & 255);
  final dg = ((a >> 8) & 255) - ((b >> 8) & 255);
  final db = (a & 255) - (b & 255);
  return dr * dr + dg * dg + db * db >= _backgroundApart * _backgroundApart;
}

const _backgroundApart = 150;

/// Text colours at least this far apart (RGB distance) are different inks:
/// black and red, or black and grey (33 and 117 levels, 145 apart); black
/// in light and in shade (25 and 60 levels, 61 apart) is one.
const _apart = 100;

/// Whether [a] and [b] are clearly different text colours; never when either
/// is unknown.
bool ocrInksApart(int? a, int? b) {
  if (a == null || b == null) return false;
  final dr = ((a >> 16) & 255) - ((b >> 16) & 255);
  final dg = ((a >> 8) & 255) - ((b >> 8) & 255);
  final db = (a & 255) - (b & 255);
  return dr * dr + dg * dg + db * db >= _apart * _apart;
}

/// Which columns of [image] hold text, as [ocrInkOf] tells text from its
/// background: a pixel at least 60 levels from the median of the image's
/// border. Its top and bottom tenths do not count: a line's crop is padded
/// above and below, where the next line's ink can reach.
List<bool> ocrInkColumns(img.Image image) {
  final w = image.width, h = image.height;
  if (w < 1 || h < 5) return List<bool>.filled(math.max(w, 0), false);
  final border = [
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
    List<int>.filled(256, 0),
  ];
  var count = 0;
  void sample(int x, int y, void Function(int r, int g, int b) use) {
    final p = image.getPixel(x, y);
    use(
      (p.rNormalized * 255).round(),
      (p.gNormalized * 255).round(),
      (p.bNormalized * 255).round(),
    );
  }

  for (var x = 0; x < w; x++) {
    for (final y in [0, h - 1]) {
      sample(x, y, (r, g, b) {
        border[0][r]++;
        border[1][g]++;
        border[2][b]++;
        count++;
      });
    }
  }
  for (var y = 1; y < h - 1; y++) {
    for (final x in [0, w - 1]) {
      sample(x, y, (r, g, b) {
        border[0][r]++;
        border[1][g]++;
        border[2][b]++;
        count++;
      });
    }
  }
  final pr = _median(border[0], count);
  final pg = _median(border[1], count);
  final pb = _median(border[2], count);
  final top = (h / 10).floor(), bottom = h - top;
  return [
    for (var x = 0; x < w; x++)
      (() {
        for (var y = top; y < bottom; y++) {
          var inked = false;
          sample(x, y, (r, g, b) {
            final dr = r - pr, dg = g - pg, db = b - pb;
            inked = dr * dr + dg * dg + db * db >= 60 * 60;
          });
          if (inked) return true;
        }
        return false;
      })(),
  ];
}
