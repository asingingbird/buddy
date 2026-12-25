import 'dart:io';

import 'package:buddy/features/ocr/ocr_screen_controller.dart'
    show ocrToolBlocks;
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_ink.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// Dense small text in a big picture, read with the real models when
/// BUDDY_OCR_MODEL_DIR names a downloaded package (design §5.6). On a map
/// shrunk 4×, PP-OCRv6 small reads 14 px lines 21 px apart as one block, loses
/// the faint ends of each line and the first and last lines of the block; the
/// picture's empty rows and ink find them all.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];

  const lines = [
    'Settings were saved successfully',
    'Your order will arrive on Tuesday',
    'Tap here to change the language',
    'Free shipping on orders over 50 dollars',
    'The meeting moved to room B at noon',
    'Download the latest version now',
    'Please enter a valid email address',
    'Battery saver turns on at 20 percent',
    'Opening hours are nine to six daily',
    'Keep this receipt for your records',
    'Price includes tax and service charge',
    'Children under 12 travel free',
    'Do not leave bags unattended',
    'Next stop is Central Station',
    'Scan the code to pay',
    'Your password was changed today',
  ];

  OcrEngine engine() => OcrEngine(
    detPath: '$modelDir/ppocrv6_det.onnx',
    recPath: '$modelDir/ppocrv6_rec.onnx',
    dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
  );

  /// The lines in 14 px type, 21 px apart, on a 4K screenshot, or a scroll
  /// capture [height] tall, from [top] down.
  image.Image screenshot({int height = 2160, int top = 400}) {
    final page = image.Image(width: 3840, height: height);
    image.fill(page, color: image.ColorRgb8(255, 255, 255));
    for (var row = 0; row < lines.length; row++) {
      image.drawString(
        page,
        lines[row],
        font: image.arial14,
        x: 300,
        y: top + 21 * row,
        color: image.ColorRgb8(25, 25, 25),
      );
    }
    return page;
  }

  /// Whether [read] holds [lines] whole, in order, a letter a line spared.
  void expectWhole(List<String> read) {
    expect(read, hasLength(lines.length));
    for (final (i, line) in lines.indexed) {
      final want = line.split(' '), got = read[i].split(' ');
      expect(got, hasLength(want.length), reason: read[i]);
      expect(got.first, want.first, reason: read[i]);
      var wrong = 0;
      for (var k = 0; k < want.length; k++) {
        if (got[k] != want[k]) wrong++;
      }
      expect(wrong, lessThanOrEqualTo(1), reason: read[i]);
    }
  }

  test(
    'every line of a 4K screenshot of 14 px text is read whole',
    () {
      final ocr = engine();
      final page = screenshot();
      try {
        final document = ocr.recognizeDocument(image.encodePng(page));
        final read = [for (final line in document.lines) line.text];
        // Each line carries its text's colour, drawn at 25 levels, and the
        // weight of its strokes, regular (IMG-8).
        for (final line in document.lines) {
          final ink = line.ink;
          expect(ink, isNotNull, reason: line.text);
          expect((ink! >> 16) & 255, lessThan(90), reason: line.text);
          expect(line.weight, isNotNull, reason: line.text);
          expect(
            ocrLooksBold(line.weight, line.text),
            isFalse,
            reason: '${line.text}: ${line.weight}',
          );
        }
        // Each line whole, from its first word to its last; the bitmap font
        // may cost a letter.
        expectWhole(read);
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // Review 2026-11-23: a picture more than twice as tall as wide is detected
  // in strips, whose lines came back at scale 1, so the small-text pass
  // never saw them as small: in a 4K-wide scroll capture they stayed one
  // block, read as one line.
  test(
    'a 4K-wide scroll capture, detected in strips, reads them whole too',
    () {
      final ocr = engine();
      try {
        final document = ocr.recognizeDocument(
          image.encodePng(screenshot(height: 8000, top: 5000)),
        );
        // Every line found and read: the bitmap font's spacing may split a
        // word, and cost a letter or two.
        final read = [for (final line in document.lines) line.text];
        expect(read, hasLength(lines.length));
        for (final (i, line) in lines.indexed) {
          expect(
            _edits(read[i].replaceAll(' ', ''), line.replaceAll(' ', '')),
            lessThanOrEqualTo(2),
            reason: read[i],
          );
        }
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // The OCR tool shows the document's lines as Translate reads them
  // (review 2026-11-23): its blocks hold every word.
  test(
    'the OCR tool reads them all too',
    () {
      final ocr = engine();
      try {
        final blocks = ocrToolBlocks(
          ocr.recognizeDocument(image.encodePng(screenshot())),
        );
        final read = blocks
            .expand((b) => b)
            .expand((l) => l.split(RegExp(r'\s+')))
            .where((w) => w.isNotEmpty)
            .toList();
        final want = lines.expand((l) => l.split(' ')).toList();
        final left = [...read];
        var found = 0;
        for (final w in want) {
          if (left.remove(w)) found++;
        }
        expect(read.length, lessThanOrEqualTo(want.length));
        expect(found, greaterThanOrEqualTo((want.length * 0.95).ceil()));
      } finally {
        ocr.dispose();
      }
    },
    skip: modelDir == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

/// The edits (insertions, deletions, changes) between [a] and [b].
int _edits(String a, String b) {
  var row = List.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final next = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      final change = row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
      next[j] = [
        row[j] + 1,
        next[j - 1] + 1,
        change,
      ].reduce((x, y) => x < y ? x : y);
    }
    row = next;
  }
  return row[b.length];
}
