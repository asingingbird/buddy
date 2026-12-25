import 'dart:math' as math;

import 'package:image/image.dart' as img;

/// The [width] × [height] upright strip that [quad] (a line's corners, x then
/// y: top-left, top-right, bottom-right, bottom-left of the strip) covers in
/// [image], sampled bilinearly at pixel centres. 8-bit RGB and RGBA
/// are read from the byte buffer; other formats per pixel.
img.Image cropStrip(
  img.Image image,
  List<double> quad, {
  required int width,
  required int height,
}) {
  final out = img.Image(width: width, height: height);
  final ox = quad[0], oy = quad[1];
  final axX = (quad[2] - quad[0]) / width, axY = (quad[3] - quad[1]) / width;
  final ayX = (quad[6] - quad[0]) / height, ayY = (quad[7] - quad[1]) / height;
  final w = image.width, h = image.height;
  final data = image.data;
  final channels = image.numChannels;
  final fast = data is img.ImageDataUint8 && !image.hasPalette && channels >= 3;
  final bytes = fast ? data.data : null;
  final stride = fast ? data.rowStride : 0;
  final sample = [0.0, 0.0, 0.0];
  void read(int x, int y, double weight) {
    x = x.clamp(0, w - 1);
    y = y.clamp(0, h - 1);
    if (bytes != null) {
      final i = y * stride + x * channels;
      sample[0] += bytes[i] * weight;
      sample[1] += bytes[i + 1] * weight;
      sample[2] += bytes[i + 2] * weight;
    } else {
      final p = image.getPixel(x, y);
      sample[0] += p.rNormalized * 255 * weight;
      sample[1] += p.gNormalized * 255 * weight;
      sample[2] += p.bNormalized * 255 * weight;
    }
  }

  for (var j = 0; j < height; j++) {
    for (var i = 0; i < width; i++) {
      // The source point under this strip pixel's centre, in pixel-centre
      // coordinates for the bilinear weights.
      final x = ox + axX * (i + 0.5) + ayX * (j + 0.5) - 0.5;
      final y = oy + axY * (i + 0.5) + ayY * (j + 0.5) - 0.5;
      final x0 = x.floor(), y0 = y.floor();
      final fx = x - x0, fy = y - y0;
      sample
        ..[0] = 0
        ..[1] = 0
        ..[2] = 0;
      read(x0, y0, (1 - fx) * (1 - fy));
      read(x0 + 1, y0, fx * (1 - fy));
      read(x0, y0 + 1, (1 - fx) * fy);
      read(x0 + 1, y0 + 1, fx * fy);
      out.setPixelRgb(
        i,
        j,
        sample[0].round(),
        sample[1].round(),
        sample[2].round(),
      );
    }
  }
  return out;
}

/// [image] shrunk to [width] × [height] by averaging each block of pixels it
/// covers. Nearest sampling, `copyResize`'s default, skips whole rows when it
/// shrinks a 12 MP photo 4×, and 14 px text vanished from detection (design
/// §5.6). 8-bit RGB and RGBA are read from the byte buffer; other formats per
/// pixel. For shrinking only.
img.Image areaResize(img.Image image, int width, int height) {
  final out = img.Image(width: width, height: height);
  final w = image.width, h = image.height;
  final xs = [for (var i = 0; i <= width; i++) i * w ~/ width];
  final ys = [for (var j = 0; j <= height; j++) j * h ~/ height];
  final data = image.data;
  final channels = image.numChannels;
  final fast = data is img.ImageDataUint8 && !image.hasPalette && channels >= 3;
  final bytes = fast ? data.data : null;
  final stride = fast ? data.rowStride : 0;
  for (var j = 0; j < height; j++) {
    final y0 = ys[j], y1 = math.max(ys[j + 1], y0 + 1);
    for (var i = 0; i < width; i++) {
      final x0 = xs[i], x1 = math.max(xs[i + 1], x0 + 1);
      var r = 0, g = 0, b = 0;
      for (var y = y0; y < y1; y++) {
        if (bytes != null) {
          var k = y * stride + x0 * channels;
          for (var x = x0; x < x1; x++) {
            r += bytes[k];
            g += bytes[k + 1];
            b += bytes[k + 2];
            k += channels;
          }
        } else {
          for (var x = x0; x < x1; x++) {
            final p = image.getPixel(x, y);
            r += (p.rNormalized * 255).round();
            g += (p.gNormalized * 255).round();
            b += (p.bNormalized * 255).round();
          }
        }
      }
      final n = (y1 - y0) * (x1 - x0);
      out.setPixelRgb(
        i,
        j,
        (r + n ~/ 2) ~/ n,
        (g + n ~/ 2) ~/ n,
        (b + n ~/ 2) ~/ n,
      );
    }
  }
  return out;
}
