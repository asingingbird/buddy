import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_onnx/dart_onnx.dart';
import 'package:image/image.dart' as img;
import 'ocr_run.dart';
import 'ocr_tensor.dart';

/// A document-layout block detected by the PicoDet-S layout model.
class LayoutBlock {
  const LayoutBlock({
    required this.cls,
    required this.score,
    required this.rect,
  });

  /// Class index; 0 = text, 1 = title (see [labels]).
  final int cls;
  final double score;

  /// [left, top, width, height] as fractions of the image (0..1).
  final List<double> rect;

  static const labels = [
    'text',
    'title',
    'figure',
    'figure_caption',
    'table',
    'table_caption',
    'header',
    'footer',
    'reference',
    'equation',
  ];
}

/// Runs PaddleOCR's PicoDet-S layout model (`layout_cdla.onnx`) to detect
/// document text-BLOCKS (paragraphs/titles/etc). Used to group OCR lines into
/// paragraphs by a learned layout instead of pure geometry.
///
/// Model I/O (verified): input `image` [1,3,800,608] RGB imagenet-normalized;
/// 8 outputs = 4 class-score [1,N,10] + 4 box-DFL [1,N,32] for strides
/// 8/16/32/64. Decode = DFL (softmax over 8 bins per side → expected distance ×
/// stride from the anchor center), then NMS.
class LayoutAnalyzer {
  LayoutAnalyzer(this._session);

  final DartONNXSession _session;

  static const _inW = 608, _inH = 800;
  static const _strides = [8, 16, 32, 64];
  static const _regBins = 8;
  static const _numClasses = 10;

  List<LayoutBlock> analyze(
    img.Image src, {
    double scoreThresh = 0.4,
    double nmsIoU = 0.5,
    DartONNXRunOptions? runOptions,
  }) {
    final r = img.copyResize(src, width: _inW, height: _inH);
    final input = ocrLayoutTensor(r);
    return decodeOcrRun(
      _session,
      {
        'image': DartONNXTensor.float32(data: input, shape: [1, 3, _inH, _inW]),
      },
      (out) {
        final data = <String, List<double>>{};
        final shapes = <String, List<int>>{};
        for (final e in out.entries) {
          data[e.key] = e.value.data as Float32List;
          shapes[e.key] = e.value.shape;
        }
        final cls = <MapEntry<int, String>>[];
        final reg = <MapEntry<int, String>>[];
        shapes.forEach((name, sh) {
          if (sh[2] == _numClasses) cls.add(MapEntry(sh[1], name));
          if (sh[2] == 4 * _regBins) reg.add(MapEntry(sh[1], name));
        });
        cls.sort((a, b) => b.key.compareTo(a.key));
        reg.sort((a, b) => b.key.compareTo(a.key));
        if (cls.length != _strides.length || reg.length != _strides.length) {
          return const [];
        }

        final boxes = <LayoutBlock>[];
        for (var s = 0; s < _strides.length; s++) {
          final stride = _strides[s];
          final fw = (_inW / stride).ceil();
          final cd = data[cls[s].value]!;
          final rd = data[reg[s].value]!;
          final n = cls[s].key;
          for (var i = 0; i < n; i++) {
            var best = 0;
            var bestScore = cd[i * _numClasses];
            for (var c = 1; c < _numClasses; c++) {
              final v = cd[i * _numClasses + c];
              if (v > bestScore) {
                bestScore = v;
                best = c;
              }
            }
            if (bestScore < scoreThresh) continue;
            final row = i ~/ fw, col = i % fw;
            final cx = (col + 0.5) * stride, cy = (row + 0.5) * stride;
            final d = <double>[];
            for (var side = 0; side < 4; side++) {
              final base = i * 4 * _regBins + side * _regBins;
              var sum = 0.0;
              final exps = <double>[];
              for (var b = 0; b < _regBins; b++) {
                final e = math.exp(rd[base + b]);
                exps.add(e);
                sum += e;
              }
              var dist = 0.0;
              for (var b = 0; b < _regBins; b++) {
                dist += b * (exps[b] / sum);
              }
              d.add(dist * stride);
            }
            final x1 = (cx - d[0]) / _inW;
            final y1 = (cy - d[1]) / _inH;
            final x2 = (cx + d[2]) / _inW;
            final y2 = (cy + d[3]) / _inH;
            boxes.add(
              LayoutBlock(
                cls: best,
                score: bestScore,
                rect: [x1, y1, x2 - x1, y2 - y1],
              ),
            );
          }
        }
        return dropNestedLayoutBlocks(_nms(boxes, nmsIoU));
      },
      runOptions: runOptions,
    );
  }

  static List<LayoutBlock> _nms(List<LayoutBlock> boxes, double iouThresh) {
    boxes.sort((a, b) => b.score.compareTo(a.score));
    final kept = <LayoutBlock>[];
    final removed = List<bool>.filled(boxes.length, false);
    for (var i = 0; i < boxes.length; i++) {
      if (removed[i]) continue;
      kept.add(boxes[i]);
      for (var j = i + 1; j < boxes.length; j++) {
        if (removed[j] || boxes[j].cls != boxes[i].cls) continue;
        if (_iou(boxes[i].rect, boxes[j].rect) > iouThresh) removed[j] = true;
      }
    }
    return kept;
  }

  /// The share of [a]'s area inside [b].
  static double _inside(List<double> a, List<double> b) {
    final iw = math.max(
      0.0,
      math.min(a[0] + a[2], b[0] + b[2]) - math.max(a[0], b[0]),
    );
    final ih = math.max(
      0.0,
      math.min(a[1] + a[3], b[1] + b[3]) - math.max(a[1], b[1]),
    );
    final area = a[2] * a[3];
    return area <= 0 ? 0 : iw * ih / area;
  }

  static double _iou(List<double> a, List<double> b) {
    final ax2 = a[0] + a[2], ay2 = a[1] + a[3];
    final bx2 = b[0] + b[2], by2 = b[1] + b[3];
    final ix1 = math.max(a[0], b[0]), iy1 = math.max(a[1], b[1]);
    final ix2 = math.min(ax2, bx2), iy2 = math.min(ay2, by2);
    final iw = math.max(0.0, ix2 - ix1), ih = math.max(0.0, iy2 - iy1);
    final inter = iw * ih;
    final union = a[2] * a[3] + b[2] * b[3] - inter;
    return union <= 0 ? 0 : inter / union;
  }
}

/// [blocks] without one lying mostly (70% or more) inside another, of any
/// class (review 2026-11-23): suppression is per class, so a page photo
/// came back as a text block and a figure block almost alike, and a phone
/// screenshot as a block of text with two more inside it; lines went to
/// whichever overlapped them most, a paragraph's first line to one region
/// and the rest to another, and regions read one after the other put lines
/// out of order. Of two such blocks the one kept is a table before text,
/// text (any text-like class) before a figure or an equation, then the
/// larger.
List<LayoutBlock> dropNestedLayoutBlocks(List<LayoutBlock> blocks) {
  int rank(LayoutBlock b) => switch (b.cls) {
    4 => 2, // table
    2 || 9 => 0, // figure, equation
    _ => 1,
  };
  final dropped = <int>{};
  for (var i = 0; i < blocks.length; i++) {
    for (var j = 0; j < blocks.length; j++) {
      if (i == j || dropped.contains(i) || dropped.contains(j)) continue;
      final a = blocks[i], b = blocks[j];
      final aIn = LayoutAnalyzer._inside(a.rect, b.rect);
      final bIn = LayoutAnalyzer._inside(b.rect, a.rect);
      if (math.max(aIn, bIn) < 0.7) continue;
      final aArea = a.rect[2] * a.rect[3], bArea = b.rect[2] * b.rect[3];
      final keepA = rank(a) != rank(b) ? rank(a) > rank(b) : aArea >= bArea;
      dropped.add(keepA ? j : i);
    }
  }
  return [
    for (final (k, b) in blocks.indexed)
      if (!dropped.contains(k)) b,
  ];
}

/// The block of [blocks] (rects, normalized [left, top, width, height]) that
/// a line at [line] no block holds continues, or -1: one ending directly
/// above it, no farther than the line's own height, overlapping it across
/// by at least half its width; the nearest (review 2026-11-23). The layout
/// model often leaves a paragraph's last line out of its block, and a line
/// in a region of its own was never chained with its sentence. Not a block
/// below it: a sentence's last line just above the next block belongs with
/// the lines above it.
int layoutBlockContinued(List<double> line, List<List<double>> blocks) {
  var best = -1;
  var nearest = double.infinity;
  for (var k = 0; k < blocks.length; k++) {
    final b = blocks[k];
    final across =
        math.min(line[0] + line[2], b[0] + b[2]) - math.max(line[0], b[0]);
    if (across < line[2] / 2) continue;
    final gap = line[1] - (b[1] + b[3]);
    if (gap < 0 || gap > line[3] || gap >= nearest) continue;
    nearest = gap;
    best = k;
  }
  return best;
}
