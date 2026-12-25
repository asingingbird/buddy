import 'dart:io';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_strips.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  OcrEngine engine() => OcrEngine(
    detPath: '$modelDir/ppocrv6_det.onnx',
    recPath: '$modelDir/ppocrv6_rec.onnx',
    dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
  );

  test('wide tile ownership covers each source coordinate exactly once', () {
    const width = 5120;
    final strips = ocrStrips(960, width, overlapPixels: 480).toList();
    var previousEnd = 0.0;
    for (final strip in strips) {
      final start = strip.top == 0 ? 0.0 : strip.top + strip.overlap / 2;
      final end = strip.top + strip.height == width
          ? width.toDouble()
          : strip.top + strip.height - strip.overlap / 2;
      expect(start, previousEnd);
      expect(end, greaterThan(start));
      previousEnd = end;
    }
    expect(previousEnd, width);
  });
  for (final longSentence in [false, true]) {
    test(
      'tall strip seams return exactly 199 complete lines ($longSentence)',
      () {
        final ocr = engine();
        final page = image.Image(width: 1080, height: 8000);
        image.fill(page, color: image.ColorRgb8(255, 255, 255));
        final expected = [
          for (var row = 0; row < 199; row++)
            longSentence
                ? 'Message $row arrived in the long scrolling chat history'
                : 'Hello world line $row',
        ];
        for (var row = 0; row < expected.length; row++) {
          image.drawString(
            page,
            expected[row],
            font: image.arial24,
            x: longSentence ? 30 : 40,
            y: 20 + 40 * row,
            color: image.ColorRgb8(0, 0, 0),
          );
        }
        try {
          final result = ocr.recognizeDocument(image.encodePng(page));
          expect(result.lines.map((line) => line.text), expected);
        } finally {
          ocr.dispose();
        }
      },
      skip: modelDir == null,
      timeout: const Timeout(Duration(seconds: 120)),
    );
  }

  test('narrow cut-edge glyphs do not become another OCR line', () {
    final ocr = engine();
    final page = image.Image(width: 64, height: 2000);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    image.drawString(
      page,
      'OK',
      font: image.arial24,
      x: 4,
      y: 828,
      color: image.ColorRgb8(0, 0, 0),
    );
    try {
      expect(
        ocr
            .recognizeDocument(image.encodePng(page))
            .lines
            .map((line) => line.text),
        ['OK'],
      );
    } finally {
      ocr.dispose();
    }
  }, skip: modelDir == null);

  test(
    'downscaled wide tiles recognize each small line once',
    () {
      final ocr = engine();
      final page = image.Image(width: 7680, height: 2160);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var column = 0; column < 15; column++) {
        for (var row = 0; row < 20; row++) {
          image.drawString(
            page,
            'Hello world line $row',
            font: image.arial14,
            x: 30 + 510 * column,
            y: 30 + 100 * row,
            color: image.ColorRgb8(0, 0, 0),
          );
        }
      }
      try {
        final result = ocr.recognizeDocument(image.encodePng(page));
        expect(result.lines, hasLength(300));
        for (var row = 0; row < 20; row++) {
          expect(
            result.lines.where((line) => line.text == 'Hello world line $row'),
            hasLength(15),
          );
        }
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'wide cropped sentence is recognized whole instead of twenty fragments',
    () {
      final ocr = engine();
      const sentence = 'Please confirm your email address to continue';
      final page = image.Image(width: 760, height: 48);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      image.drawString(
        page,
        sentence,
        font: image.arial24,
        x: 8,
        y: 8,
        color: image.ColorRgb8(0, 0, 0),
      );
      try {
        final result = ocr.recognizeDocument(image.encodePng(page));
        expect(result.lines.map((line) => line.text), [sentence]);
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
  );

  test('wide long lines crossing multiple tiles merge before recognition', () {
    final ocr = engine();
    const sentence = 'Please confirm your email address to continue';
    final page = image.Image(width: 2400, height: 180);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    for (var row = 0; row < 2; row++) {
      image.drawString(
        page,
        sentence,
        font: image.arial48,
        x: 400 + row * 300,
        y: 12 + row * 80,
        color: image.ColorRgb8(0, 0, 0),
      );
    }
    try {
      final result = ocr.recognizeDocument(image.encodePng(page));
      expect(result.lines.map((line) => line.text), [sentence, sentence]);
    } finally {
      ocr.dispose();
    }
  }, skip: modelDir == null);

  test(
    'narrow tall seam label is recognized once and normal OCR still works',
    () {
      final ocr = engine();
      try {
        for (final width in [48, 64]) {
          final page = image.Image(width: width, height: 400);
          image.fill(page, color: image.ColorRgb8(255, 255, 255));
          image.drawString(
            page,
            'OK',
            font: image.arial24,
            x: 4,
            y: 175,
            color: image.ColorRgb8(0, 0, 0),
          );
          expect(
            ocr
                .recognizeDocument(image.encodePng(page))
                .lines
                .map((line) => line.text),
            ['OK'],
          );
        }
        final page = image.Image(width: 300, height: 100);
        image.fill(page, color: image.ColorRgb8(255, 255, 255));
        image.drawString(
          page,
          'Hello world',
          font: image.arial24,
          x: 8,
          y: 8,
          color: image.ColorRgb8(0, 0, 0),
        );
        expect(
          ocr
              .recognizeDocument(image.encodePng(page))
              .lines
              .map((line) => line.text),
          ['Hello world'],
        );
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
  );

  test(
    'wide 14px screenshot retains small-font recall against a crop control',
    () {
      final ocr = engine();
      final page = image.Image(width: 5120, height: 1440);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var column = 0; column < 10; column++) {
        for (var row = 0; row < 40; row++) {
          image.drawString(
            page,
            'Hello world line $row',
            font: image.arial14,
            x: 30 + 510 * column,
            y: 30 + 34 * row,
            color: image.ColorRgb8(0, 0, 0),
          );
        }
      }
      try {
        final crop = image.copyCrop(page, x: 0, y: 0, width: 510, height: 1440);
        final control = ocr.recognizeDocument(image.encodePng(crop));
        expect(control.lines.length, greaterThanOrEqualTo(38));
        final result = ocr.recognizeDocument(image.encodePng(page));
        expect(result.lines.length, greaterThanOrEqualTo(380));
        expect(result.lines.length, lessThanOrEqualTo(400));
        // All columns survive in source coordinates, not just the first tile.
        for (var column = 0; column < 10; column++) {
          final left = (510 * column) / 5120;
          final right = (510 * (column + 1)) / 5120;
          expect(
            result.lines
                .where((line) => line.rect[0] >= left && line.rect[0] < right)
                .length,
            greaterThanOrEqualTo(38),
          );
        }
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'wide tile seams preserve complete text without duplicate source boxes',
    () {
      final ocr = engine();
      final page = image.Image(width: 5120, height: 1440);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      // Ownership boundaries are 720, 1200, ...; every line crosses a boundary.
      for (var seam = 0; seam < 9; seam++) {
        image.drawString(
          page,
          'Hello world line $seam',
          font: image.arial14,
          x: 650 + seam * 480,
          y: 30 + seam * 120,
          color: image.ColorRgb8(0, 0, 0),
        );
      }
      try {
        final result = ocr.recognizeDocument(image.encodePng(page));
        expect(result.lines, hasLength(9));
        for (var seam = 0; seam < 9; seam++) {
          final line = result.lines.singleWhere(
            (line) => line.text == 'Hello world line $seam',
          );
          expect(line.rect[0] * 5120, closeTo(650 + seam * 480, 8));
          expect(line.rect[1] * 1440, closeTo(30 + seam * 120, 8));
        }
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
