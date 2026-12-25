import 'dart:typed_data';

import 'package:image/image.dart' as img;

// Model inputs read straight from an image's bytes. Calling `getPixel` for
// every pixel cost about 5 ms per recognized line and up to 190 ms per
// detection pass (design §4.1); these read the buffer through a 256-entry
// table per plane instead and produce exactly the same values. Formats other
// than plain 8-bit RGB or RGBA (palette, 16-bit, grey) keep the per-pixel path,
// so what the models see never changes.

const _imagenetMean = [0.485, 0.456, 0.406];
const _imagenetStd = [0.229, 0.224, 0.225];
const _half = [0.5, 0.5, 0.5];

/// Detection input: CHW planes in B, G, R order, each normalized with the
/// ImageNet mean and std in that same plane order (PP-OCRv6's exported config).
Float32List ocrDetTensor(img.Image image) =>
    _planes(image, bgr: true, mean: _imagenetMean, std: _imagenetStd);

/// Recognition input: CHW planes in B, G, R order, scaled to [-1, 1].
Float32List ocrRecTensor(img.Image image) =>
    _planes(image, bgr: true, mean: _half, std: _half);

/// Layout input: CHW planes in R, G, B order with the ImageNet mean and std.
Float32List ocrLayoutTensor(img.Image image) =>
    _planes(image, bgr: false, mean: _imagenetMean, std: _imagenetStd);

/// Plane k holds `(channel / 255 - mean[k]) / std[k]`, where the channels go
/// B, G, R when [bgr] and R, G, B otherwise.
Float32List _planes(
  img.Image image, {
  required bool bgr,
  required List<double> mean,
  required List<double> std,
}) {
  final width = image.width;
  final height = image.height;
  final plane = width * height;
  final out = Float32List(3 * plane);
  final data = image.data;
  final channels = image.numChannels;
  if (data is img.ImageDataUint8 && !image.hasPalette && channels >= 3) {
    // The same arithmetic as the per-pixel path, done once per byte value.
    final table = Float32List(3 * 256);
    for (var k = 0; k < 3; k++) {
      for (var v = 0; v < 256; v++) {
        table[k * 256 + v] = (v / 255 - mean[k]) / std[k];
      }
    }
    final bytes = data.data;
    final stride = data.rowStride;
    final first = bgr ? 2 : 0;
    final last = bgr ? 0 : 2;
    var o = 0;
    for (var y = 0; y < height; y++) {
      var i = y * stride;
      for (var x = 0; x < width; x++) {
        out[o] = table[bytes[i + first]];
        out[plane + o] = table[256 + bytes[i + 1]];
        out[2 * plane + o] = table[512 + bytes[i + last]];
        i += channels;
        o++;
      }
    }
    return out;
  }
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final p = image.getPixel(x, y);
      final o = y * width + x;
      final a = bgr ? p.bNormalized : p.rNormalized;
      final c = bgr ? p.rNormalized : p.bNormalized;
      out[o] = (a - mean[0]) / std[0];
      out[plane + o] = (p.gNormalized - mean[1]) / std[1];
      out[2 * plane + o] = (c - mean[2]) / std[2];
    }
  }
  return out;
}
