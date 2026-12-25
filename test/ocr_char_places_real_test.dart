import 'dart:io';
import 'dart:math' as math;

import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

/// Where the real recognizer places a line's words, when BUDDY_OCR_MODEL_DIR
/// names a downloaded package (owner, 2026-11-24: a selection on the OCR
/// tool's picture begins where its letter is). The line is drawn in a bitmap
/// font whose letters are known: each word's recorded start must lie within
/// a few pixels (a sixth of a letter) of where its first letter's ink
/// begins, level and along a tilted line.
void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  const text = 'The museum opens at nine every morning';

  OcrEngine engine() => OcrEngine(
    detPath: '$modelDir/ppocrv6_det.onnx',
    recPath: '$modelDir/ppocrv6_rec.onnx',
    dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
  );

  /// [text] drawn from x 80, y 100, and where each word's first letter's
  /// ink begins along x.
  (image.Image, List<double>) page() {
    final out = image.Image(width: 1400, height: 300);
    image.fill(out, color: image.ColorRgb8(255, 255, 255));
    image.drawString(
      out,
      text,
      font: image.arial48,
      x: 80,
      y: 100,
      color: image.ColorRgb8(20, 20, 20),
    );
    final starts = <double>[];
    var x = 80;
    for (final (i, c) in text.codeUnits.indexed) {
      final letter = image.arial48.characters[c]!;
      if (i == 0 || text[i - 1] == ' ') {
        starts.add((x + letter.xOffset).toDouble());
      }
      x += letter.xAdvance;
    }
    return (out, starts);
  }

  /// The words' recorded starts along [line], in the picture's pixels as
  /// [at] maps a fraction of the line to them.
  List<double> wordStarts(OcrTextLine line, double Function(double) at) {
    final edges = line.charEdges!;
    expect(edges, hasLength(line.text.length + 1));
    return [
      for (var i = 0; i < line.text.length; i++)
        if (line.text[i] != ' ' && (i == 0 || line.text[i - 1] == ' '))
          at(edges[i]),
    ];
  }

  // A sixth of a letter: an even stretch puts "opens" 30 px out.
  final near = image.arial48.characters['n'.codeUnitAt(0)]!.xAdvance / 6;

  test('a level line', () {
    final (picture, starts) = page();
    final reader = engine();
    addTearDown(reader.dispose);
    final doc = reader.recognizeDocumentImage(picture);
    final line = doc.lines.single;
    expect(line.text, text);
    final w = doc.width.toDouble();
    final got = wordStarts(line, (f) => (line.x + f * line.w) * w);
    expect(got, hasLength(starts.length));
    // Clamped to the line's box, as its places are.
    final left = line.x * w, right = (line.x + line.w) * w;
    for (final (i, x) in starts.indexed) {
      expect(
        got[i],
        closeTo(x.clamp(left, right), near),
        reason: text.split(' ')[i],
      );
    }
  }, skip: modelDir == null);

  test('a tilted line, along its corners', () {
    final (flat, starts) = page();
    // Turned 8° about the picture's middle onto a larger canvas.
    const degrees = 8.0;
    final turned = image.copyRotate(
      flat,
      angle: degrees,
      interpolation: image.Interpolation.cubic,
    );
    final a = degrees * math.pi / 180;
    final cx = flat.width / 2, cy = flat.height / 2;
    final tx = turned.width / 2, ty = turned.height / 2;
    // A point of the flat page where the turn puts it.
    (double, double) onTurned(double x, double y) => (
      tx + (x - cx) * math.cos(a) - (y - cy) * math.sin(a),
      ty + (x - cx) * math.sin(a) + (y - cy) * math.cos(a),
    );
    final reader = engine();
    addTearDown(reader.dispose);
    final doc = reader.recognizeDocumentImage(turned);
    final line = doc.lines.single;
    expect(line.text, text);
    final q = line.quad!;
    final w = doc.width.toDouble(), h = doc.height.toDouble();
    final x0 = q[0] * w, y0 = q[1] * h, x1 = q[2] * w, y1 = q[3] * h;
    final length = math.sqrt(math.pow(x1 - x0, 2) + math.pow(y1 - y0, 2));
    // Each word's start, turned, measured along the line's axis.
    final want = [
      for (final x in starts)
        (() {
          final (px, py) = onTurned(x, 124);
          // Clamped to the line, as its places are.
          return (((px - x0) * (x1 - x0) + (py - y0) * (y1 - y0)) / length)
              .clamp(0.0, length);
        })(),
    ];
    final got = wordStarts(line, (f) => f * length);
    expect(got, hasLength(want.length));
    for (final (i, d) in want.indexed) {
      expect(got[i], closeTo(d, near), reason: text.split(' ')[i]);
    }
  }, skip: modelDir == null);
}
