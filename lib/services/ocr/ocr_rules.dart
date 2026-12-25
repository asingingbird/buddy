import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// Frames, table rules and box borders: the lines a translation tries to stay
// inside (IMG-10 B, owner 2026-11-22). Found in the picture's pixels, without
// a model.

/// How far a line's pixels stand from both sides of it, in levels of luma.
/// On the owner's pictures 25 found screenshots' light borders (a docs
/// page's callouts, an issue page's dividers) that 40 missed, and 15 began
/// to find streaks of glare and grain on photographed labels.
const _contrast = 25;

/// The picture's walls, as normalized `[left, top, width, height]`: thin
/// straight lines, level or upright, at least 6% of the picture's width (or
/// height) and 40 working pixels long. A pixel is on a line when it is at
/// least [_contrast] levels lighter, or darker, than the pixels two or three
/// away on both sides across the line: so a line up to five working pixels
/// thick counts (by its middle), also between two areas of different
/// colour, while the edge between two areas does not (it is lighter than
/// one side, darker than the other), and neither do letters' strokes or a
/// dotted leader (too short, or broken by gaps of more than two pixels).
///
/// A picture larger than [workSize] is read averaged down to it, which keeps
/// thin lines (fainter, still apart from both sides). On the owner's
/// pictures this took 35 to 155 ms, the most on a 12 MP photo, whose OCR
/// takes a second or more.
List<List<double>> ocrRules(img.Image picture, {int workSize = 1600}) {
  final (luma, w, h) = _workingLuma(picture, workSize);
  if (w < 8 || h < 8) return const [];
  // Upright lines are level ones of the picture turned on its side: read
  // along rows both times.
  final turned = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      turned[x * h + y] = luma[y * w + x];
    }
  }
  return [
    for (final (left, top, right, bottom) in _levelLines(luma, w, h))
      [left / w, top / h, (right - left) / w, (bottom - top) / h],
    for (final (top, left, bottom, right) in _levelLines(turned, h, w))
      [left / w, top / h, (right - left) / w, (bottom - top) / h],
  ];
}

/// [rules] without those that are text: a wall lying mostly (30% of it or
/// more) inside the boxes of recognized [lines], as a row of dense Chinese
/// strokes can read as a line.
List<List<double>> ocrRulesOutsideText(
  List<List<double>> rules,
  List<List<double>> lines,
) => [
  for (final r in rules)
    if (_insideShare(r, lines) < 0.3) r,
];

double _insideShare(List<double> r, List<List<double>> lines) {
  final area = r[2] * r[3];
  if (area <= 0) return 1;
  var inside = 0.0;
  for (final l in lines) {
    final w = math.min(r[0] + r[2], l[0] + l[2]) - math.max(r[0], l[0]);
    final h = math.min(r[1] + r[3], l[1] + l[3]) - math.max(r[1], l[1]);
    if (w > 0 && h > 0) inside += w * h;
  }
  return inside / area;
}

/// The picture's luma, averaged down so its longer side is at most
/// [workSize], with its width and height.
(Uint8List, int, int) _workingLuma(img.Image picture, int workSize) {
  final pw = picture.width, ph = picture.height;
  final scale = math.min(1.0, workSize / math.max(pw, ph));
  final w = math.max(1, (pw * scale).round());
  final h = math.max(1, (ph * scale).round());
  final sums = Float64List(w * h);
  final counts = Int32List(w * h);
  // The working column of each of the picture's columns.
  final cellX = Int32List(pw);
  for (var x = 0; x < pw; x++) {
    cellX[x] = math.min<int>(w - 1, (x * scale).floor());
  }
  final data = picture.data;
  final channels = picture.numChannels;
  final fast =
      data is img.ImageDataUint8 && !picture.hasPalette && channels >= 3;
  final bytes = fast ? data.data : null;
  final stride = fast ? data.rowStride : 0;
  for (var y = 0; y < ph; y++) {
    final row = math.min<int>(h - 1, (y * scale).floor()) * w;
    for (var x = 0; x < pw; x++) {
      final int r, g, b;
      if (bytes != null) {
        final i = y * stride + x * channels;
        r = bytes[i];
        g = bytes[i + 1];
        b = bytes[i + 2];
      } else {
        final p = picture.getPixel(x, y);
        r = (p.rNormalized * 255).round();
        g = (p.gNormalized * 255).round();
        b = (p.bNormalized * 255).round();
      }
      final cell = row + cellX[x];
      sums[cell] += 0.299 * r + 0.587 * g + 0.114 * b;
      counts[cell]++;
    }
  }
  final luma = Uint8List(w * h);
  for (var i = 0; i < luma.length; i++) {
    luma[i] = counts[i] == 0 ? 0 : (sums[i] / counts[i]).round().clamp(0, 255);
  }
  return (luma, w, h);
}

/// Level lines in [luma], [w] × [h], as `(left, top, right, bottom)` in
/// working pixels.
List<(int, int, int, int)> _levelLines(Uint8List luma, int w, int h) {
  final minLength = math.max(40, (w * 0.06).ceil());

  // Each long run on each row: (row, start, end).
  final runs = <(int, int, int)>[];
  for (var y = 2; y + 2 < h; y++) {
    final far = y >= 3 && y + 3 < h;
    var start = -1, last = -1;
    for (var x = 0; x <= w; x++) {
      var on = false;
      if (x < w) {
        final i = y * w + x;
        final v = luma[i];
        // Lighter, or darker, than both sides by [_contrast]: two pixels
        // away, else three. This runs on every pixel.
        for (var d = 2; d <= (far ? 3 : 2) && !on; d++) {
          final dp = v - luma[i - d * w], dq = v - luma[i + d * w];
          on =
              (dp >= _contrast && dq >= _contrast) ||
              (dp <= -_contrast && dq <= -_contrast);
        }
      }
      if (on) {
        if (start < 0 || x - last > 3) {
          if (start >= 0 && last - start + 1 >= minLength) {
            runs.add((y, start, last));
          }
          start = x;
        }
        last = x;
      }
    }
    if (start >= 0 && last - start + 1 >= minLength) runs.add((y, start, last));
  }
  // Runs on neighbouring rows that overlap along the line are one line.
  final merged = <(int, int, int, int)>[]; // (y0, y1, x0, x1)
  for (final (y, x0, x1) in runs) {
    var joined = false;
    for (var i = merged.length - 1; i >= 0; i--) {
      final (m0, m1, b0, b1) = merged[i];
      if (y - m1 > 2) continue;
      if (math.min(x1, b1) - math.max(x0, b0) <= 0) continue;
      merged[i] = (m0, y, math.min(x0, b0), math.max(x1, b1));
      joined = true;
      break;
    }
    if (!joined) merged.add((y, y, x0, x1));
  }
  return [for (final (y0, y1, x0, x1) in merged) (x0, y0, x1 + 1, y1 + 1)];
}
