import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_postprocess.dart';
import 'package:buddy/services/ocr/ocr_tensor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Model inputs built from image bytes must equal the per-pixel loops they
/// replace, value for value, for every pixel format a decoded image can have
/// (design §5.1.2). The references below are those loops, copied verbatim.
const _mean = [0.485, 0.456, 0.406];
const _std = [0.229, 0.224, 0.225];

Float32List _detReference(img.Image resized) {
  final nw = resized.width, nh = resized.height;
  final input = Float32List(3 * nh * nw);
  final plane = nh * nw;
  for (var y = 0; y < nh; y++) {
    for (var x = 0; x < nw; x++) {
      final p = resized.getPixel(x, y);
      final o = y * nw + x;
      input[o] = (p.bNormalized - _mean[0]) / _std[0];
      input[plane + o] = (p.gNormalized - _mean[1]) / _std[1];
      input[2 * plane + o] = (p.rNormalized - _mean[2]) / _std[2];
    }
  }
  return input;
}

Float32List _recReference(img.Image r) {
  final tw = r.width, h = r.height;
  final input = Float32List(3 * h * tw);
  final plane = h * tw;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < tw; x++) {
      final p = r.getPixel(x, y);
      final o = y * tw + x;
      input[o] = (p.bNormalized - 0.5) / 0.5;
      input[plane + o] = (p.gNormalized - 0.5) / 0.5;
      input[2 * plane + o] = (p.rNormalized - 0.5) / 0.5;
    }
  }
  return input;
}

Float32List _layoutReference(img.Image r) {
  final w = r.width, h = r.height;
  final input = Float32List(3 * h * w);
  final plane = h * w;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = r.getPixel(x, y);
      final o = y * w + x;
      input[o] = (p.rNormalized - _mean[0]) / _std[0];
      input[plane + o] = (p.gNormalized - _mean[1]) / _std[1];
      input[2 * plane + o] = (p.bNormalized - _mean[2]) / _std[2];
    }
  }
  return input;
}

String _ctcReference(List<double> logits, int t, int c, List<String> dict) {
  final sb = StringBuffer();
  var prev = -1;
  for (var i = 0; i < t; i++) {
    var best = 0;
    var bestV = logits[i * c];
    for (var k = 1; k < c; k++) {
      final v = logits[i * c + k];
      if (v > bestV) {
        bestV = v;
        best = k;
      }
    }
    if (best != 0 && best != prev && best < dict.length) {
      sb.write(dict[best]);
    }
    prev = best;
  }
  return sb.toString();
}

/// Fills [image] with distinct channel values, so a swapped or shifted
/// channel cannot go unnoticed.
img.Image _filled(img.Image image) {
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final v = (y * image.width + x) * 7;
      image.setPixelRgba(
        x,
        y,
        v % 256,
        (v * 3 + 50) % 256,
        (v * 5 + 90) % 256,
        200,
      );
    }
  }
  return image;
}

void main() {
  final formats = <String, img.Image Function()>{
    'uint8 RGB': () => _filled(img.Image(width: 37, height: 5)),
    'uint8 RGBA': () =>
        _filled(img.Image(width: 37, height: 5, numChannels: 4)),
    'palette': () => img.quantize(
      _filled(img.Image(width: 37, height: 5)),
      numberOfColors: 16,
    ),
    '16-bit': () =>
        _filled(img.Image(width: 37, height: 5, format: img.Format.uint16)),
    'one-channel grey': () =>
        _filled(img.Image(width: 37, height: 5, numChannels: 1)),
    'a crop of a larger image': () => img.copyCrop(
      _filled(img.Image(width: 64, height: 20)),
      x: 9,
      y: 4,
      width: 23,
      height: 7,
    ),
    'one pixel': () => _filled(img.Image(width: 1, height: 1)),
  };

  for (final MapEntry(key: name, value: make) in formats.entries) {
    group(name, () {
      test('detection input equals the per-pixel reference', () {
        final image = make();
        expect(ocrDetTensor(image), _detReference(image));
      });
      test('recognition input equals the per-pixel reference', () {
        final image = make();
        expect(ocrRecTensor(image), _recReference(image));
      });
      test('layout input equals the per-pixel reference', () {
        final image = make();
        expect(ocrLayoutTensor(image), _layoutReference(image));
      });
    });
  }

  test('CTC decoding of probability rows stops early with the same result', () {
    final random = math.Random(11);
    for (var round = 0; round < 50; round++) {
      final t = 1 + random.nextInt(80);
      final c = 5 + random.nextInt(36);
      final dict = ['<blank>', for (var k = 1; k < c - 2; k++) 'c$k'];
      final grid = Float32List(t * c);
      for (var i = 0; i < t; i++) {
        // A softmax row, as the model emits: mostly one confident class,
        // sometimes a flat row where no class passes one half.
        final logits = [
          for (var k = 0; k < c; k++)
            random.nextDouble() * (random.nextBool() ? 12 : 1),
        ];
        final top = logits.reduce(math.max);
        final exps = [for (final v in logits) math.exp(v - top)];
        final sum = exps.reduce((a, b) => a + b);
        for (var k = 0; k < c; k++) {
          grid[i * c + k] = exps[k] / sum;
        }
      }
      expect(
        ctcDecode(grid, t, c, dict, probabilities: true),
        _ctcReference(grid, t, c, dict),
      );
    }
  });

  test('CTC decoding equals the reference on random grids', () {
    final random = math.Random(7);
    for (var round = 0; round < 50; round++) {
      final t = 1 + random.nextInt(80);
      final c = 5 + random.nextInt(36);
      final dict = ['<blank>', for (var k = 1; k < c - 2; k++) 'c$k'];
      final grid = Float32List(t * c);
      for (var i = 0; i < grid.length; i++) {
        // Coarse values make ties common, which is where argmax order matters.
        grid[i] = random.nextInt(6) / 5;
      }
      expect(ctcDecode(grid, t, c, dict), _ctcReference(grid, t, c, dict));
      // A plain list takes the same path as the model's typed output.
      expect(
        ctcDecode(List<double>.of(grid), t, c, dict),
        _ctcReference(grid, t, c, dict),
      );
    }
  });
}
