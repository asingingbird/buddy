import 'dart:math' as math;

import 'package:buddy/services/ocr/ocr_crop.dart';
import 'package:buddy/services/ocr/ocr_geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Tilted and vertical lines are read along their own long axis (design §5.2):
/// the minimum-area rectangle of a line's pixels gives the axis, and the crop is
/// an upright strip sampled along it.
List<double> _rectanglePixels(
  double cx,
  double cy,
  double length,
  double thickness,
  double degrees,
) {
  // The row-extreme pixel corners of a filled rotated rectangle.
  final a = degrees * math.pi / 180;
  final ux = math.cos(a), uy = math.sin(a);
  final rows = <int, (int, int)>{};
  for (var s = -length / 2; s <= length / 2; s += 0.25) {
    for (var t = -thickness / 2; t <= thickness / 2; t += 0.25) {
      final x = (cx + ux * s - uy * t).floor();
      final y = (cy + uy * s + ux * t).floor();
      final r = rows[y];
      rows[y] = r == null ? (x, x) : (math.min(r.$1, x), math.max(r.$2, x));
    }
  }
  return [
    for (final MapEntry(key: y, value: (lo, hi)) in rows.entries) ...[
      lo.toDouble(),
      y.toDouble(),
      hi + 1.0,
      y.toDouble(),
      lo.toDouble(),
      y + 1.0,
      hi + 1.0,
      y + 1.0,
    ],
  ];
}

void main() {
  group('minAreaRect', () {
    test('an axis-aligned rectangle is itself, at 0°', () {
      final r = minAreaRect([10, 20, 50, 20, 50, 30, 10, 30]);
      expect(r.angle, 0);
      expect(r.length, 40);
      expect(r.thickness, 10);
      // Top-left, top-right, bottom-right, bottom-left of the upright strip.
      expect(r.quad, [10, 20, 50, 20, 50, 30, 10, 30]);
    });

    for (final degrees in [6.0, -6.0, 15.0, 45.0, -30.0]) {
      test('a rectangle tilted $degrees° reads its angle and sides', () {
        final r = minAreaRect(_rectanglePixels(200, 150, 160, 16, degrees));
        expect(r.angle, closeTo(degrees, 0.8));
        expect(r.length, closeTo(161, 2));
        expect(r.thickness, closeTo(17, 2));
      });
    }

    test('a vertical column points down at 90°, its top first', () {
      final r = minAreaRect(_rectanglePixels(100, 200, 160, 20, 90));
      expect(r.angle, closeTo(90, 0.5));
      // The strip starts at the column's top: the first corner is above the
      // centre, and the strip's top edge is the column's right side.
      expect(r.quad[1], lessThan(200 - 70));
      expect(r.quad[0], greaterThan(100));
    });

    test('wider than tall measures along the long side', () {
      final r = minAreaRect([0, 0, 10, 0, 10, 30, 0, 30]);
      expect(r.length, 30);
      expect(r.thickness, 10);
      expect(r.angle, 90);
    });
  });

  group('cropStrip', () {
    img.Image tiltedBar(int degrees, {int channels = 3}) {
      final image = img.Image(width: 300, height: 200, numChannels: channels);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      final a = degrees * math.pi / 180;
      for (var y = 0; y < 200; y++) {
        for (var x = 0; x < 300; x++) {
          final dx = x + 0.5 - 150, dy = y + 0.5 - 100;
          final s = dx * math.cos(a) + dy * math.sin(a);
          final t = -dx * math.sin(a) + dy * math.cos(a);
          // A dark bar 160 long and 10 thick whose upper half is grey.
          if (s.abs() <= 80 && t.abs() <= 5) {
            image.setPixelRgb(x, y, t < 0 ? 128 : 0, t < 0 ? 128 : 0, 0);
          }
        }
      }
      return image;
    }

    test('samples a tilted bar into an upright strip', () {
      final bar = tiltedBar(12);
      final r = minAreaRect(_rectanglePixels(150, 100, 160, 10, 12));
      final strip = cropStrip(bar, r.quad, width: 64, height: 8);
      expect([strip.width, strip.height], [64, 8]);
      // Rows run along the bar: the top rows are grey, the bottom rows black,
      // all the way along.
      for (var x = 4; x < 60; x++) {
        expect(strip.getPixel(x, 1).r, closeTo(128, 40));
        expect(strip.getPixel(x, 6).r, closeTo(0, 40));
      }
    });

    test(
      'reads 8-bit RGBA and palette pictures as the per-pixel path does',
      () {
        final r = minAreaRect(_rectanglePixels(150, 100, 160, 10, 12));
        final palette = img.quantize(tiltedBar(12), numberOfColors: 4);
        // The same pictures without a palette or an alpha channel, read from
        // the byte buffer.
        for (final (image, plain) in [
          (tiltedBar(12, channels: 4), tiltedBar(12)),
          (palette, palette.convert(numChannels: 3)),
        ]) {
          expect(plain.hasPalette, isFalse);
          final a = cropStrip(image, r.quad, width: 40, height: 6);
          final b = cropStrip(plain, r.quad, width: 40, height: 6);
          for (var y = 0; y < 6; y++) {
            for (var x = 0; x < 40; x++) {
              expect(a.getPixel(x, y).r, closeTo(b.getPixel(x, y).r, 1));
            }
          }
        }
      },
    );
  });

  group('pickReading', () {
    const sure = (text: 'Exit', confidence: 0.97);
    test('a sure first reading is kept without asking for more', () {
      expect(needsAnotherReading(sure), isFalse);
      expect(needsAnotherReading((text: 'tixE', confidence: 0.89)), isTrue);
    });

    test('another reading wins only by a clear margin', () {
      const first = (text: 'pɐq', confidence: 0.70);
      expect(pickReading(first, [(text: 'bad', confidence: 0.79)]), 0);
      expect(pickReading(first, [(text: 'bad', confidence: 0.81)]), 1);
      expect(
        pickReading(first, [
          (text: 'x', confidence: 0.85),
          (text: 'bad', confidence: 0.99),
        ]),
        2,
      );
    });
  });

  // Which way round, and with which recognizer, a line reads best (design
  // §5.3, §5.7): one read when the first is sure; otherwise the line turned
  // 180°, and in Auto the Korean recognizer too.
  group('readBestWay', () {
    /// A reader answering from [answers], keyed "general" / "general turned" /
    /// "korean" / "korean turned", recording each read it is asked for.
    ({String text, double confidence}) Function({
      required bool turned,
      required bool korean,
    })
    reader(Map<String, double> answers, List<String> asked) =>
        ({required bool turned, required bool korean}) {
          final key =
              '${korean ? 'korean' : 'general'}${turned ? ' turned' : ''}';
          asked.add(key);
          return (text: key, confidence: answers[key] ?? 0.0);
        };

    // Review 2026-11-23: what a picture's lines show decides how its later
    // lines are read.
    test('once eight lines read surely upright, none turned, unsure lines '
        'are not read turned', () {
      final page = OcrPageSense();
      for (var i = 0; i < OcrPageSense.settled; i++) {
        readBestWay(
          read: reader({'general': 0.99}, []),
          script: OcrScript.auto,
          hasKorean: true,
          page: page,
        );
      }
      final asked = <String>[];
      readBestWay(
        read: reader({'general': 0.5, 'korean': 0.5}, asked),
        script: OcrScript.auto,
        hasKorean: true,
        page: page,
      );
      expect(asked, ['general', 'korean']);
    });

    test('a line won turned keeps lines read turned', () {
      final page = OcrPageSense();
      readBestWay(
        read: reader({'general': 0.5, 'general turned': 0.99}, []),
        script: OcrScript.auto,
        hasKorean: false,
        page: page,
      );
      for (var i = 0; i < OcrPageSense.settled; i++) {
        readBestWay(
          read: reader({'general': 0.99}, []),
          script: OcrScript.auto,
          hasKorean: false,
          page: page,
        );
      }
      final asked = <String>[];
      readBestWay(
        read: reader({'general': 0.5}, asked),
        script: OcrScript.auto,
        hasKorean: false,
        page: page,
      );
      expect(asked, ['general', 'general turned']);
    });

    test('in Auto, once the Korean recognizer wins a line in Hangul, later '
        'lines are read by it first; a win in Latin changes nothing', () {
      for (final (won, switched) in [('김치찌개', true), ('Menu', false)]) {
        final page = OcrPageSense();
        readBestWay(
          read: ({required bool turned, required bool korean}) => korean
              ? (text: won, confidence: 0.97)
              : (text: '???', confidence: 0.5),
          script: OcrScript.auto,
          hasKorean: true,
          page: page,
        );
        final asked = <String>[];
        readBestWay(
          read: reader({'general': 0.5, 'korean': 0.97}, asked),
          script: OcrScript.auto,
          hasKorean: true,
          page: page,
        );
        expect(asked.first, switched ? 'korean' : 'general', reason: won);
      }
    });

    test('a sure first reading is the only read', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({'general': 0.98}, asked),
        script: OcrScript.auto,
        hasKorean: true,
      );
      expect(best.reading.text, 'general');
      expect(asked, ['general']);
    });

    test('an unsure line reads turned, and that wins by a clear margin', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({'general': 0.6, 'general turned': 0.99}, asked),
        script: OcrScript.auto,
        hasKorean: false,
      );
      expect(
        (best.reading.text, best.turned, best.korean),
        ('general turned', true, false),
      );
      expect(asked, ['general', 'general turned']);
    });

    test('in Auto an unsure line is read by the Korean recognizer too', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({
          'general': 0.5,
          'general turned': 0.4,
          'korean': 0.96,
        }, asked),
        script: OcrScript.auto,
        hasKorean: true,
      );
      expect(
        (best.reading.text, best.turned, best.korean),
        ('korean', false, true),
      );
      expect(asked, ['general', 'general turned', 'korean']);
    });

    test('an unsure Korean reading is tried turned as well', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({
          'general': 0.5,
          'general turned': 0.45,
          'korean': 0.5,
          'korean turned': 0.97,
        }, asked),
        script: OcrScript.auto,
        hasKorean: true,
      );
      expect(best.reading.text, 'korean turned');
      expect(asked, hasLength(4));
    });

    test('a blank first reading is no reading, however sure', () {
      // PP-OCRv6 reads a Korean line as one confident space.
      final asked = <String>[];
      final best = readBestWay(
        read: ({required bool turned, required bool korean}) {
          final key =
              '${korean ? 'korean' : 'general'}${turned ? ' turned' : ''}';
          asked.add(key);
          return switch (key) {
            'general' => (text: ' ', confidence: 0.99),
            'korean' => (text: '설정', confidence: 0.6),
            _ => (text: '', confidence: 0.0),
          };
        },
        script: OcrScript.auto,
        hasKorean: true,
      );
      expect(best.reading.text, '설정');
      expect(asked, contains('korean'));
      expect(needsAnotherReading((text: '  ', confidence: 1)), isTrue);
    });

    test('without the Korean files Auto never asks for them', () {
      final asked = <String>[];
      readBestWay(
        read: reader({'general': 0.5}, asked),
        script: OcrScript.auto,
        hasKorean: false,
      );
      expect(asked.where((k) => k.startsWith('korean')), isEmpty);
    });

    // Review 2026-11-23: Chinese, Japanese or Latin-only lines in a Korean
    // picture kept a weak Korean reading.
    test('for a Korean source, a line the Korean recognizer is unsure of is '
        'read by the general one too', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({
          'korean': 0.2,
          'korean turned': 0.1,
          'general': 0.97,
        }, asked),
        script: OcrScript.korean,
        hasKorean: true,
      );
      expect(
        (best.reading.text, best.turned, best.korean),
        ('general', false, false),
      );
      expect(asked, ['korean', 'korean turned', 'general']);
    });

    test('a Korean source reads with the Korean recognizer first', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({'korean': 0.95}, asked),
        script: OcrScript.korean,
        hasKorean: true,
      );
      expect(best.reading.text, 'korean');
      expect(asked, ['korean']);
    });

    test('another recognizer must beat the first by the margin', () {
      final asked = <String>[];
      final best = readBestWay(
        read: reader({
          'general': 0.5,
          'general turned': 0.3,
          'korean': 0.55,
          'korean turned': 0.2,
        }, asked),
        script: OcrScript.auto,
        hasKorean: true,
      );
      expect(best.reading.text, 'general');
    });
  });
}
