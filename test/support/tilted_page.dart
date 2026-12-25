import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

/// A level page [width] × [height] px photographed turned [angle] clockwise
/// about its centre, as a phone held off level takes it: the picture drawn
/// from the level page, where the page's lines land in it, and the quads and
/// rects OCR gives them.
class TiltedPage {
  TiltedPage(this.width, this.height, double degrees)
    : angle = degrees * math.pi / 180;

  final int width, height;

  /// In radians, clockwise.
  final double angle;

  Offset get centre => Offset(width / 2, height / 2);

  /// Where point [p] of the level page lands in the picture.
  Offset turn(Offset p) => _turned(p, angle);

  /// The point of the level page that lands on [p] in the picture.
  Offset level(Offset p) => _turned(p, -angle);

  Offset _turned(Offset p, double a) {
    final d = p - centre, c = math.cos(a), s = math.sin(a);
    return centre + Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c);
  }

  /// The normalized quad of a line read left to right over [r].
  List<double> line(Rect r) =>
      _quad([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]);

  /// The normalized quad of a column read top to bottom over [r].
  List<double> column(Rect r) =>
      _quad([r.topRight, r.bottomRight, r.bottomLeft, r.topLeft]);

  List<double> _quad(List<Offset> corners) => [
    for (final c in corners) ...[turn(c).dx / width, turn(c).dy / height],
  ];

  /// The upright bounds of normalized [quad], normalized `[left, top,
  /// width, height]`: the rect OCR gives a line.
  static List<double> bounds(List<double> quad) {
    final xs = [for (var i = 0; i < quad.length; i += 2) quad[i]];
    final ys = [for (var i = 1; i < quad.length; i += 2) quad[i]];
    final left = xs.reduce(math.min), top = ys.reduce(math.min);
    return [left, top, xs.reduce(math.max) - left, ys.reduce(math.max) - top];
  }

  /// The picture: the level page in [paper], and on it each of [bars], a
  /// rect filled with upright strokes in its colour [step] px apart, 2 px
  /// between them; each pixel takes the colour at the point of the page
  /// that lands on its centre.
  img.Image draw(
    (int, int, int) paper,
    List<(Rect, (int, int, int), int)> bars,
  ) {
    final picture = img.Image(width: width, height: height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final p = level(Offset(x + 0.5, y + 0.5));
        var ink = paper;
        for (final (r, colour, step) in bars) {
          if (r.contains(p) && (p.dx - r.left).floor() % step < step - 2) {
            ink = colour;
          }
        }
        picture.setPixelRgb(x, y, ink.$1, ink.$2, ink.$3);
      }
    }
    return picture;
  }

  /// Pixels of [picture] that [pick] picks, of those whose centre comes
  /// from [area] of the level page (all of them by default).
  int count(img.Image picture, bool Function(img.Pixel) pick, [Rect? area]) {
    var n = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (area != null && !area.contains(level(Offset(x + 0.5, y + 0.5)))) {
          continue;
        }
        if (pick(picture.getPixel(x, y))) n++;
      }
    }
    return n;
  }

  /// The pixel of [picture] that point [p] of the level page lands in.
  img.Pixel at(img.Image picture, Offset p) {
    final q = turn(p);
    return picture.getPixel(
      q.dx.floor().clamp(0, width - 1),
      q.dy.floor().clamp(0, height - 1),
    );
  }
}
