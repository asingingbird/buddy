import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_onnx/dart_onnx.dart';
import 'package:image/image.dart' as img;

import '../../core/photo_metadata.dart';
import 'layout_analyzer.dart';
import 'ocr_chains.dart';
import 'ocr_crop.dart';
import 'ocr_document.dart';
import 'ocr_errors.dart';
import 'ocr_flatten.dart';
import 'ocr_geometry.dart';
import 'ocr_gutters.dart';
import 'ocr_ink.dart';
import 'ocr_postprocess.dart';
import 'ocr_reading_order.dart';
import 'ocr_rules.dart';
import 'ocr_run.dart';
import 'ocr_strips.dart';
import 'ocr_tensor.dart';

/// [imageBytes] decoded as they are shown: a WebP turned by its EXIF
/// orientation, as JPEG's decoder already turns a JPEG, so the boxes OCR finds
/// fit the picture a card draws and its lines are read upright (TR-35 line 1).
/// That decoder takes a JPEG's orientation however it is stored, and Flutter
/// only a SHORT with count 1: one stored otherwise is left unapplied, as
/// Flutter shows it (TR-36), within the image package's pixel limit, as
/// [img.decodeImage] decodes every other picture. Then flattened for OCR
/// ([ocrFlattened]): 8-bit RGB, transparency over a background.
img.Image? decodeOcrImage(Uint8List imageBytes) {
  final upright = _decodeUpright(imageBytes);
  return upright == null ? null : ocrFlattened(upright);
}

img.Image? _decodeUpright(Uint8List imageBytes) {
  if (_turnsUnlikeFlutter(imageBytes)) {
    final jpeg = img.JpegData()
      ..maxPixels = img.Decoder.defaultMaxPixels
      ..read(imageBytes);
    jpeg.exif.imageIfd.orientation = null;
    return jpeg.getImage();
  }
  final src = img.decodeImage(imageBytes);
  final orientation = webpOrientation(imageBytes);
  if (src == null || orientation == null || orientation == 1) return src;
  src.exif.imageIfd.orientation = orientation;
  return img.bakeOrientation(src);
}

/// Whether JPEG's decoder would turn [bytes] by an orientation Flutter does
/// not apply: one not stored as a SHORT with count 1 (TR-36). A file it
/// can't read is left to the decoder, as before.
bool _turnsUnlikeFlutter(Uint8List bytes) {
  try {
    return (img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1) != 1 &&
        jpegOrientation(bytes) == null &&
        img.JpegDecoder().isValidFile(bytes);
  } catch (_) {
    return false;
  }
}

/// Runs PP-OCRv6 (detection + recognition) via ONNX Runtime to produce text
/// lines with boxes. Sessions are created once and reused. Pure inference +
/// pre/post-processing; model files are provided by the caller (downloaded via
/// the OCR model manager).
class OcrEngine {
  OcrEngine({
    required this.detPath,
    required this.recPath,
    this.layoutPath,
    required List<String> dict,
    this.koreanRecPath,
    List<String>? koreanDict,
    this.onLayoutFailure,
    this.onKoreanFailure,
    this.threads = 0,
    this.spinning = false,
    this.arena = false,
  }) : _dict = ['<blank>', ...dict, ' '],
       _koreanDict = koreanDict == null
           ? null
           : ['<blank>', ...koreanDict, ' '] {
    // CTC blank at index 0; RapidOCR appends a trailing space class.
  }

  final String detPath;
  final String recPath;
  final String? layoutPath;
  final List<String> _dict;

  /// How each session runs: the threads one run may use (0: ONNX Runtime's
  /// default, one a physical core), whether they spin between runs, whether a
  /// session keeps its largest buffers ([DartONNXSession.fromFile]).
  ///
  /// By default they sleep between runs and buffers are freed (review
  /// 2026-11-23). Measured over the 57 evaluation pictures on a 10-core
  /// desktop, with identical readings: spinning threads used 615 s of CPU
  /// for 31 s of OCR, sleeping ones 184 s and OCR took 29 s; freeing buffers
  /// took peak memory from 681 MB to 405 MB for 6% more time (a 6,000 px
  /// line's output alone is 56 MB, kept through the worker's 3-minute idle).
  /// Fewer threads were only slower: 34 s at four, 45 s at two.
  final int threads;
  final bool spinning;
  final bool arena;

  DartONNXSession _session(String path) => DartONNXSession.fromFile(
    _env!,
    path,
    intraOpThreads: threads,
    allowSpinning: spinning,
    cpuMemArena: arena,
  );

  /// The PP-OCRv5 Korean recognizer and its dictionary (design §5.7), loaded
  /// the first time a line needs it.
  final String? koreanRecPath;
  final List<String>? _koreanDict;
  bool get _hasKorean =>
      koreanRecPath != null && _koreanDict != null && !_koreanFailed;

  /// The host records optional-layout failures; inference itself stays usable
  /// from pure Dart tools without depending on Flutter's logging backend.
  final void Function(Object error, StackTrace stack)? onLayoutFailure;

  /// The host records a Korean recognizer that could not be loaded, after
  /// which lines are read by the general one only.
  final void Function(Object error, StackTrace stack)? onKoreanFailure;

  /// Whether an optional model failed to load (review 2026-11-23): it is then
  /// absent for the engine's life. A broken layout file failed the worker's
  /// start, so OCR could not run at all, and a broken Korean recognizer failed
  /// every request that needed it, each loading it again.
  bool _layoutFailed = false;
  bool _koreanFailed = false;

  // Held for the engine's lifetime so the OrtEnv (and its logging sink) always
  // outlives the sessions created from it — releasing it early is a UAF.
  DartONNX? _env;
  DartONNXSession? _det;
  DartONNXSession? _rec;
  DartONNXSession? _layout;
  DartONNXSession? _korean;
  DartONNXRunOptions? runOptions;
  void Function()? checkCancelled;

  /// Which recognizer reads first, set per request like [runOptions].
  OcrScript script = OcrScript.auto;

  /// What the picture being read has shown about how it reads; a new one
  /// for each picture ([readBestWay]).
  var _page = OcrPageSense();

  void prewarm() {
    _ensure();
    _layoutSession();
  }

  /// The layout model, loaded once; null when there is none or it cannot be
  /// loaded ([onLayoutFailure] is told once).
  DartONNXSession? _layoutSession() {
    if (_layout != null || _layoutFailed || layoutPath == null) return _layout;
    try {
      return _layout = _session(layoutPath!);
    } catch (e, s) {
      _layoutFailed = true;
      onLayoutFailure?.call(e, s);
      return null;
    }
  }

  /// The Korean recognizer, loaded the first time a line needs it; null when
  /// it cannot be loaded ([onKoreanFailure] is told once).
  DartONNXSession? _koreanSession() {
    if (_korean != null || _koreanFailed) return _korean;
    try {
      return _korean = _session(koreanRecPath!);
    } catch (e, s) {
      _koreanFailed = true;
      onKoreanFailure?.call(e, s);
      return null;
    }
  }

  static const _detMaxSide = 960;

  /// A region of small text larger than one detection tile is read in bands
  /// this tall, which the detector takes at the picture's own scale.
  static const _smallTextBand = 320;
  static const _recHeight = 48;
  static const _detThresh = 0.2;

  void _ensure() {
    if (_det != null) return;
    // FATAL logging severity: on Android, Linux and Windows the app shares ONE
    // ONNX Runtime with sherpa_onnx (pubspec.yaml's external_platforms; iOS
    // and macOS load OCR's own, see ocr_isolate.dart). At lower severities,
    // ORT kernels log during Run through a logger whose sink is unsafe in this
    // shared, multi-subsystem context → SIGSEGV inside LoggingManager::Log.
    // FATAL means the Run-time logging path is never exercised. The env is held
    // for the engine's lifetime (outlives all sessions).
    final env = DartONNX(loggingLevel: DartONNXLoggingLevel.fatal);
    _env = env;
    _det = _session(detPath);
    _rec = _session(recPath);
  }

  /// Recognizes every source line and preserves its geometry, layout region and
  /// reading order. Semantic grouping is deliberately left to the caller so
  /// translation context and render geometry stay independent.
  OcrDocument recognizeDocument(Uint8List imageBytes) {
    final clock = Stopwatch()..start();
    final src = decodeOcrImage(imageBytes);
    if (src == null) throw const OcrUnreadableImageException();
    return recognizeDocumentImage(src, decodeMs: clock.elapsedMilliseconds);
  }

  /// [recognizeDocument] for a picture already decoded upright, as the
  /// platform codec's frame is; [decodeMs] is how long that decoding took.
  OcrDocument recognizeDocumentImage(img.Image src, {int decodeMs = 0}) {
    _ensure();
    _page = OcrPageSense();
    // Reset between stages, never stopped: each reading is one stage's time.
    final clock = Stopwatch()..start();
    final detected = _withSmallLinesFound(src, _detectLines(src));
    final detectMs = clock.elapsedMilliseconds;
    if (detected.isEmpty) {
      return OcrDocument(
        width: src.width,
        height: src.height,
        lines: const [],
        regions: const [],
        timings: OcrTimings(decodeMs: decodeMs, detectMs: detectMs),
      );
    }
    clock.reset();
    final rawLines = <OcrTextLine>[];
    var read = 0;
    for (var i = 0; i < detected.length; i++) {
      final (sourceBox, sx, sy) = detected[i];
      final recognized = _readLine(src, sourceBox, sx, sy);
      if (recognized == null) continue;
      read++;
      final text = recognized.text.trim();
      if (text.isEmpty) continue;
      final r = ocrLineRect(sourceBox, sx, sy, src.width, src.height);
      if (r == null) continue;
      final column = recognized.quad;
      final quad = column ?? sourceBox.quad;
      // The corners as the line reads: read upside down, the strip's
      // top-left is the far corner (a column read down its height has its
      // corners in order).
      final order = column != null || recognized.angle == sourceBox.angle
          ? const [0, 2, 4, 6]
          : const [4, 6, 0, 2];
      final edges = _edgesAlongLine(
        recognized.placed,
        recognized.text,
        axis: quad == null
            ? [
                r.$1.toDouble(),
                r.$2.toDouble(),
                (r.$1 + r.$3).toDouble(),
                r.$2.toDouble(),
              ]
            : [
                quad[order[0]] * sx,
                quad[order[0] + 1] * sy,
                quad[order[1]] * sx,
                quad[order[1] + 1] * sy,
              ],
      );
      rawLines.add(
        OcrTextLine(
          id: 'l$i',
          text: text,
          rect: [
            r.$1 / src.width,
            r.$2 / src.height,
            r.$3 / src.width,
            r.$4 / src.height,
          ],
          readingOrder: i,
          estimatedLineHeight: quad == null
              ? r.$4 / src.height
              : _alongAxisHeight(quad, sy) / src.height,
          confidence: recognized.confidence,
          angle: recognized.angle,
          ink: recognized.ink?.colour,
          weight: recognized.ink?.weight,
          background: recognized.ink?.background,
          quad: quad == null
              ? null
              : [
                  for (final k in order) ...[
                    quad[k] * sx / src.width,
                    quad[k + 1] * sy / src.height,
                  ],
                ],
          charEdges: edges,
        ),
      );
    }
    final recognizeMs = clock.elapsedMilliseconds;
    if (rawLines.isEmpty) {
      return OcrDocument(
        width: src.width,
        height: src.height,
        lines: const [],
        regions: const [],
        timings: OcrTimings(
          decodeMs: decodeMs,
          detectMs: detectMs,
          recognizeMs: recognizeMs,
          lines: read,
        ),
      );
    }

    clock.reset();
    final blocks = _tryLayoutBlocks(src);
    final layoutMs = clock.elapsedMilliseconds;
    final assigned = <String, String>{};
    final regionLines = <String, List<String>>{};
    final regionRects = <String, List<double>>{};
    final regionKinds = <String, OcrRegionKind>{};

    // Learned blocks are hard grouping boundaries. Assign by maximum line
    // overlap rather than first center containment because layout boxes overlap
    // around headings, captions and body regions.
    final continued = <String, List<List<double>>>{};
    for (final line in rawLines) {
      var bestIndex = -1;
      var bestOverlap = 0.0;
      for (var k = 0; k < blocks.length; k++) {
        final overlap = _rectIntersectionRatio(line.rect, blocks[k].rect);
        if (overlap > bestOverlap) {
          bestOverlap = overlap;
          bestIndex = k;
        }
      }
      final outside = bestIndex < 0 || bestOverlap < 0.18;
      if (outside) {
        bestIndex = layoutBlockContinued(line.rect, [
          for (final b in blocks) b.rect,
        ]);
        if (bestIndex < 0) continue;
      }
      final id = 'layout-$bestIndex';
      assigned[line.id] = id;
      regionLines.putIfAbsent(id, () => []).add(line.id);
      regionRects[id] = _clampNormalizedRect(blocks[bestIndex].rect);
      regionKinds[id] = _layoutKind(blocks[bestIndex].cls);
      if (outside) continued.putIfAbsent(id, () => []).add(line.rect);
    }
    // A region holds the lines that continue it.
    for (final MapEntry(key: id, value: rects) in continued.entries) {
      regionRects[id] = _clampNormalizedRect(
        unionOcrRects([regionRects[id]!, ...rects]),
      );
    }

    // Geometric fallback regions keep uncovered lines lossless and still allow
    // wrapped lines to share context when the document-layout model misses:
    // the uncovered lines cut at their widest empty bands (`ocrBlocks`), so
    // a column stays one region however its rows interleave with the next
    // column's. Chains never cross regions (design §5.11).
    final unassigned = [
      for (final line in rawLines)
        if (!assigned.containsKey(line.id)) line,
    ];
    for (final (k, block) in ocrBlocks(
      unassigned,
      across: src.width / src.height,
    ).indexed) {
      final id = 'fallback-$k';
      final ids = [for (final line in block) line.id];
      for (final lineId in ids) {
        assigned[lineId] = id;
      }
      regionLines[id] = ids;
      regionRects[id] = unionOcrRects([for (final line in block) line.rect]);
      regionKinds[id] = OcrRegionKind.unknown;
    }

    // Regions in reading order (review 2026-11-23): sorted top then left,
    // the lines of two columns beside each other, or of nested blocks,
    // interleaved; and a geometric fallback's cut order was lost.
    final topThenLeft = regionLines.keys.toList()
      ..sort((a, b) {
        final ar = regionRects[a]!, br = regionRects[b]!;
        final dy = ar[1].compareTo(br[1]);
        return dy != 0 ? dy : ar[0].compareTo(br[0]);
      });
    final regionIds = [
      for (final region in orderOcrRegions([
        for (final (k, id) in topThenLeft.indexed)
          OcrLayoutRegion(
            id: id,
            kind: regionKinds[id]!,
            rect: regionRects[id]!,
            lineIds: const [],
            readingOrder: k,
          ),
      ], across: src.width / src.height))
        region.id,
    ];
    final lineById = {for (final line in rawLines) line.id: line};
    final finalLines = <OcrTextLine>[];
    final finalRegions = <OcrLayoutRegion>[];
    var readingOrder = 0;
    for (var regionOrder = 0; regionOrder < regionIds.length; regionOrder++) {
      final id = regionIds[regionOrder];
      final ids = [...regionLines[id]!]
        ..sort((a, b) {
          final al = lineById[a]!, bl = lineById[b]!;
          final dy = al.centerY.compareTo(bl.centerY);
          return dy != 0 ? dy : al.x.compareTo(bl.x);
        });
      for (final lineId in ids) {
        finalLines.add(
          lineById[lineId]!.copyWith(
            regionId: id,
            readingOrder: readingOrder++,
          ),
        );
      }
      finalRegions.add(
        OcrLayoutRegion(
          id: id,
          kind: regionKinds[id]!,
          rect: regionRects[id]!,
          lineIds: List.unmodifiable(ids),
          readingOrder: regionOrder,
        ),
      );
    }
    return OcrDocument(
      width: src.width,
      height: src.height,
      lines: List.unmodifiable(finalLines),
      regions: List.unmodifiable(finalRegions),
      // Walls a translation tries to stay inside (IMG-10 B); lines inside
      // the text are its strokes.
      rules: List.unmodifiable(
        ocrRulesOutsideText(ocrRules(src), [
          for (final line in finalLines) line.rect,
        ]),
      ),
      timings: OcrTimings(
        decodeMs: decodeMs,
        detectMs: detectMs,
        recognizeMs: recognizeMs,
        layoutMs: layoutMs,
        lines: read,
      ),
    );
  }

  List<LayoutBlock> _tryLayoutBlocks(img.Image src) {
    checkCancelled?.call();
    final layout = _layoutSession();
    if (layout == null) return const [];
    try {
      return LayoutAnalyzer(layout).analyze(src, runOptions: runOptions);
    } catch (e, s) {
      onLayoutFailure?.call(e, s);
      return const [];
    }
  }

  static OcrRegionKind _layoutKind(int cls) => switch (cls) {
    0 => OcrRegionKind.text,
    1 => OcrRegionKind.title,
    3 || 5 => OcrRegionKind.caption,
    4 => OcrRegionKind.table,
    6 => OcrRegionKind.header,
    7 => OcrRegionKind.footer,
    8 => OcrRegionKind.reference,
    9 => OcrRegionKind.equation,
    _ => OcrRegionKind.unknown,
  };

  static double _rectIntersectionRatio(List<double> a, List<double> b) {
    final left = math.max(a[0], b[0]);
    final top = math.max(a[1], b[1]);
    final right = math.min(a[0] + a[2], b[0] + b[2]);
    final bottom = math.min(a[1] + a[3], b[1] + b[3]);
    final intersection =
        math.max(0.0, right - left) * math.max(0.0, bottom - top);
    final area = a[2] * a[3];
    return area <= 0 ? 0 : intersection / area;
  }

  static List<double> _clampNormalizedRect(List<double> r) {
    final left = r[0].clamp(0.0, 1.0);
    final top = r[1].clamp(0.0, 1.0);
    final right = (r[0] + r[2]).clamp(0.0, 1.0);
    final bottom = (r[1] + r[3]).clamp(0.0, 1.0);
    return [left, top, math.max(0, right - left), math.max(0, bottom - top)];
  }

  /// [det]'s lines with the scale each is read at, after detecting again,
  /// at full resolution, the regions [smallLineRegions] finds around lines too
  /// small to crop from the detection pass (design §5.6). A region's lines
  /// replace those lying wholly inside it; one centred on a line kept from the
  /// first pass is that line seen again. Sorted top to bottom, then left.
  List<(DbBox, double, double)> _withSmallLinesFound(
    img.Image src,
    _Detection det,
  ) {
    final all = [for (final b in det.lines) (b, det.sx, det.sy)];
    final regions = smallLineRegions(
      det.lines,
      det.sx,
      det.sy,
      src.width,
      src.height,
      mapScale: det.mapScale,
    );
    if (regions.isEmpty) return all;
    final replaced = <int>{};
    final found = <(DbBox, double, double)>[];
    bool centredIn(DbBox f, DbBox k, double ksx, double ksy) {
      final cx = (f.left + f.right + 1) / 2, cy = (f.top + f.bottom + 1) / 2;
      return cx >= k.left * ksx &&
          cx <= (k.right + 1) * ksx &&
          cy >= k.top * ksy &&
          cy <= (k.bottom + 1) * ksy;
    }

    for (final region in regions) {
      if (region.lines.isEmpty || region.w < 8 || region.h < 8) continue;
      final r = _reachRows(src, region, det);
      // Detected at the picture's own scale: a region the detector would
      // shrink again is cut into bands short enough to read as strips.
      final whole = r.w <= _detMaxSide && r.h <= _detMaxSide;
      final bandHeight = whole ? r.h : math.min(r.h, _smallTextBand);
      // Small lines are well under a third of a band: each is whole, clear of
      // the edges, in at least one band.
      final overlap = whole ? 0 : bandHeight ~/ 3;
      var any = false;
      for (var top = 0; ; top += bandHeight - overlap) {
        checkCancelled?.call();
        final h = math.min(bandHeight, r.h - top);
        final band = img.copyCrop(
          src,
          x: r.x,
          y: r.y + top,
          width: r.w,
          height: h,
        );
        final d = r.w <= _detMaxSide && h <= _detMaxSide
            ? _detectTile(band)
            : _detectRows(band);
        final y0 = r.y + top, y1 = r.y + top + h;
        for (final b in d.lines) {
          final q = b.quad;
          final box = DbBox(
            r.x + (b.left * d.sx).round(),
            y0 + (b.top * d.sy).round(),
            r.x + ((b.right + 1) * d.sx).round() - 1,
            y0 + ((b.bottom + 1) * d.sy).round() - 1,
            quad: q == null
                ? null
                : [
                    for (var k = 0; k < 8; k += 2) ...[
                      r.x + q[k] * d.sx,
                      y0 + q[k + 1] * d.sy,
                    ],
                  ],
            angle: b.angle,
          );
          // A line within its own height of a band's inner edge may be cut
          // there; the overlapping band holds it whole.
          final margin = box.bottom - box.top + 1;
          if (top > 0 && box.top < y0 + margin) continue;
          if (top + h < r.h && box.bottom > y1 - 1 - margin) continue;
          if (found.any((f) => centredIn(box, f.$1, 1, 1))) continue;
          found.add((box, 1.0, 1.0));
          any = true;
        }
        if (top + h >= r.h) break;
      }
      if (any) replaced.addAll(r.lines);
    }
    final kept = [
      for (final (i, line) in all.indexed)
        if (!replaced.contains(i)) line,
    ];
    found.removeWhere(
      (f) => kept.any((k) => centredIn(f.$1, k.$1, k.$2, k.$3)),
    );
    double cyOf((DbBox, double, double) e) =>
        (e.$1.top + e.$1.bottom + 1) / 2 * e.$3;
    double leftOf((DbBox, double, double) e) => e.$1.left * e.$2;
    return [...kept, ...found]..sort((a, b) {
      final dy = cyOf(a).compareTo(cyOf(b));
      return dy != 0 ? dy : leftOf(a).compareTo(leftOf(b));
    });
  }

  /// Reads one detected line (design §5.2, §5.3, §5.7): a level line from its
  /// bounds, any other as an upright strip along its axis, the way round and
  /// with the recognizer [readBestWay] chooses. The angle is the turn that
  /// reads the line upright.
  ///
  /// A level line at least 1.5× taller than wide that reads unsure is read
  /// down its height too, as a column (design §3.4, §5.8): a short vertical
  /// label, two or three characters, is too short for its own axis to be
  /// trusted (`_isLong`), and read level its crop was squeezed to 48 px
  /// (review 2026-11-23). That reading wins by the margin any other reading
  /// needs, and its line takes the column's angle and corners, [quad], in
  /// map space.
  ({
    String text,
    double confidence,
    double angle,
    OcrInk? ink,
    List<double>? quad,
    ({List<double> along, bool turned, List<double> strip})? placed,
  })?
  _readLine(img.Image src, DbBox b, double sx, double sy) {
    final cut = b.quad == null
        ? _cropForRec(src, b, sx, sy)
        : _stripForRec(src, b.quad!, sx, sy);
    if (cut == null) return null;
    final crop = cut.image;
    // Each reading made, and where the recognizer placed its text along
    // the strip: the one kept carries its places on.
    ({
      OcrReading reading,
      bool turned,
      bool korean,
      ({List<double> along, bool turned, List<double> strip})? placed,
    })
    readWays(_Strip strip) {
      img.Image? turnedStrip;
      img.Image read(bool turned) => turned
          ? (turnedStrip ??= img.copyRotate(strip.image, angle: 180))
          : strip.image;
      final along = <(bool, bool), ({List<double> edges, int steps})>{};
      final best = readBestWay(
        read: ({required bool turned, required bool korean}) {
          final reading = _recognizeCrop(read(turned), korean: korean);
          if (reading.edges case final edges?) {
            along[(turned, korean)] = (edges: edges, steps: reading.steps);
          }
          return (text: reading.text, confidence: reading.confidence);
        },
        script: script,
        hasKorean: _hasKorean,
        page: _page,
      );
      final placed = along[(best.turned, best.korean)];
      if (placed == null || placed.steps < 1) {
        return (
          reading: best.reading,
          turned: best.turned,
          korean: best.korean,
          placed: null,
        );
      }
      // The ends of words on their ink, as the strip read shows it: the
      // recognizer reads a space anywhere in its gap.
      final image = read(best.turned);
      final edges = ocrEdgesOnInk(
        best.reading.text,
        placed.edges,
        ocrInkColumns(image),
        reach: 1.5 * image.width / placed.steps,
      );
      return (
        reading: best.reading,
        turned: best.turned,
        korean: best.korean,
        placed: (along: edges, turned: best.turned, strip: strip.top),
      );
    }

    final best = readWays(cut);
    if (b.quad == null &&
        b.height * sy >= 1.5 * b.width * sx &&
        needsAnotherReading(best.reading)) {
      final column = rectAlong([
        b.left.toDouble(), b.top.toDouble(), //
        b.right + 1.0, b.top.toDouble(),
        b.right + 1.0, b.bottom + 1.0,
        b.left.toDouble(), b.bottom + 1.0,
      ], 90);
      final strip = _stripForRec(src, column.quad, sx, sy);
      final down = strip == null ? null : readWays(strip);
      if (down != null && pickReading(best.reading, [down.reading]) == 1) {
        final q = column.quad;
        return (
          text: down.reading.text,
          confidence: down.reading.confidence,
          angle: down.turned ? -90.0 : 90.0,
          ink: ocrInkOf(crop),
          // Read upside down, the strip's top-left is the far corner.
          quad: down.turned
              ? [q[4], q[5], q[6], q[7], q[0], q[1], q[2], q[3]]
              : q,
          placed: down.placed,
        );
      }
    }
    final angle = best.turned ? b.angle + 180 : b.angle;
    return (
      text: best.reading.text,
      confidence: best.reading.confidence,
      angle: angle > 180 ? angle - 360 : angle,
      ink: ocrInkOf(crop),
      quad: null,
      placed: best.placed,
    );
  }

  /// Where the characters of [text] (as read, before it is trimmed) lie
  /// along the line's [axis] (picture pixels, as it reads), from where the
  /// recognizer [placed] them along its strip; for the trimmed text, or null
  /// when unknown or when they don't run along the axis (a level line read
  /// upside down, drawn left to right).
  static List<double>? _edgesAlongLine(
    ({List<double> along, bool turned, List<double> strip})? placed,
    String text, {
    required List<double> axis,
  }) {
    if (placed == null || placed.along.length != text.length + 1) return null;
    final along = ocrEdgesAlong(
      placed.along,
      turned: placed.turned,
      strip: placed.strip,
      axis: axis,
    );
    return ocrEdgesTrimmed(text, along);
  }

  /// The upright strip, [_recHeight] high, that a line along [quad] (map
  /// space) reads from, padded as [_cropForRec] pads in the line's own frame:
  /// 6% of its length along it, 35% of its thickness across.
  _Strip? _stripForRec(img.Image src, List<double> quad, double sx, double sy) {
    checkCancelled?.call();
    final ux = quad[2] - quad[0], uy = quad[3] - quad[1];
    final vx = quad[6] - quad[0], vy = quad[7] - quad[1];
    final length = math.sqrt(ux * ux + uy * uy);
    final thickness = math.sqrt(vx * vx + vy * vy);
    if (length < 1 || thickness < 1) return null;
    final pu = (length * 0.06).ceil() + 1, pv = (thickness * 0.35).ceil() + 1;
    final ex = ux / length * pu, ey = uy / length * pu;
    final fx = vx / thickness * pv, fy = vy / thickness * pv;
    final padded = [
      (quad[0] - ex - fx) * sx, (quad[1] - ey - fy) * sy, // top-left
      (quad[2] + ex - fx) * sx, (quad[3] + ey - fy) * sy, // top-right
      (quad[4] + ex + fx) * sx, (quad[5] + ey + fy) * sy, // bottom-right
      (quad[6] - ex + fx) * sx, (quad[7] - ey + fy) * sy, // bottom-left
    ];
    final along = math.sqrt(
      math.pow(padded[2] - padded[0], 2) + math.pow(padded[3] - padded[1], 2),
    );
    final across = math.sqrt(
      math.pow(padded[6] - padded[0], 2) + math.pow(padded[7] - padded[1], 2),
    );
    final width = math.max(16, (along * _recHeight / across).round());
    return _Strip(
      cropStrip(src, padded, width: width, height: _recHeight),
      padded.sublist(0, 4),
    );
  }

  /// A tilted line's height in source pixels, padded as [ocrLineRect]
  /// pads a level one (8% above, 12% below, a pixel each).
  static double _alongAxisHeight(List<double> quad, double sy) {
    final vx = quad[6] - quad[0], vy = quad[7] - quad[1];
    final thickness = math.sqrt(vx * vx + vy * vy);
    return (thickness * 1.2 + 2) * sy;
  }

  /// Source-space crop for recognizing a single detected line, with a generous
  /// vertical pad (DB boxes are tight and clip glyphs → garbled recognition).
  _Strip? _cropForRec(img.Image src, DbBox b, double sx, double sy) {
    checkCancelled?.call();
    final padX = (b.width * 0.06).ceil() + 1;
    final padY = (b.height * 0.35).ceil() + 1;
    final bx = ((b.left - padX) * sx).floor().clamp(0, src.width - 1);
    final by = ((b.top - padY) * sy).floor().clamp(0, src.height - 1);
    final bw = ((b.width + padX * 2) * sx).round().clamp(1, src.width - bx);
    final bh = ((b.height + padY * 2) * sy).round().clamp(1, src.height - by);
    if (bw < 4 || bh < 4) return null;
    return _Strip(img.copyCrop(src, x: bx, y: by, width: bw, height: bh), [
      bx.toDouble(),
      by.toDouble(),
      (bx + bw).toDouble(),
      by.toDouble(),
    ]);
  }

  /// DB detection → line boxes in DB-map space, plus the DB→source scale,
  /// with joined small lines cut apart, rows split at column gutters and
  /// small lines reaching as far as their ink.
  _Detection _detectLines(img.Image src) {
    final det = _splitAtGutters(src, _splitJoinedLines(src, _detectRows(src)));
    final lines = reachSmallLines(
      det.lines,
      det.sx,
      det.sy,
      (line) => _inkColumns(src, line, det),
      mapScale: det.mapScale,
    );
    return identical(lines, det.lines)
        ? det
        : _Detection(lines, det.sx, det.sy, mapScale: det.mapScale);
  }

  /// A gap this many line heights wide ends a line: wider than word spaces,
  /// as wide as the narrowest gutter [gutterCuts] takes. Across lines it ends
  /// a block: wider than the space between its lines.
  static const _lineGap = 1.2;

  /// [region] reaching up and down to where the ink in its columns ends
  /// ([inkReach] across), over the space between lines but not a gap of
  /// [_lineGap] of its small lines' height (design §5.6): the small detector
  /// loses the first and last lines of a block of small text on a map shrunk
  /// 4×, as it loses the ends of each line. Its lines are then also those of
  /// the first pass lying wholly in the rows it reached, each under a third
  /// of a band, which its detection sees whole (review 2026-11-23): one left
  /// out was kept, and a line found again centred in it was dropped as seen,
  /// so a box the first pass joined from a line and its neighbour's
  /// descenders cost the line.
  ({int x, int y, int w, int h, List<int> lines}) _reachRows(
    img.Image src,
    ({int x, int y, int w, int h, List<int> lines}) region,
    _Detection det,
  ) {
    checkCancelled?.call();
    final heights = [
      for (final i in region.lines)
        if (isSmallLine(det.lines[i], det.sx, det.sy, mapScale: det.mapScale))
          det.lines[i].height * det.sy,
    ]..sort();
    if (heights.isEmpty) return region;
    final lineHeight = heights[heights.length ~/ 2];
    final (top, end) = inkReachWindowed(
      start: region.y,
      end: region.y + region.h,
      limit: src.height,
      across: region.w,
      gap: (_lineGap * lineHeight).ceil(),
      read: (from, to) => transposeBand(
        ocrGrayBand(src, region.x, from, region.w, to - from),
        region.w,
        to - from,
      ),
    );
    return (
      x: region.x,
      y: top,
      w: region.w,
      h: end - top,
      lines: {
        ...region.lines,
        for (final (i, b) in det.lines.indexed)
          if (b.height * det.sy < _smallTextBand / 3 &&
              b.left * det.sx >= region.x &&
              b.top * det.sy >= top &&
              (b.right + 1) * det.sx <= region.x + region.w &&
              (b.bottom + 1) * det.sy <= end)
            i,
      }.toList(),
    );
  }

  /// The map columns, left and right inclusive, that [line]'s ink spans along
  /// its rows of the picture ([inkReach]), over word spaces but not a gap of
  /// [_lineGap] line heights.
  (int, int) _inkColumns(img.Image src, DbBox line, _Detection det) {
    checkCancelled?.call();
    final y = (line.top * det.sy).floor().clamp(0, src.height - 1);
    final h = ((line.bottom + 1) * det.sy).ceil().clamp(y + 1, src.height) - y;
    final x = (line.left * det.sx).floor().clamp(0, src.width - 1);
    final r = ((line.right + 1) * det.sx).ceil().clamp(x + 1, src.width);
    final (first, end) = inkReachWindowed(
      start: x,
      end: r,
      limit: src.width,
      across: h,
      gap: (_lineGap * h).ceil(),
      read: (from, to) => ocrGrayBand(src, from, y, to - from, h),
    );
    return ((first / det.sx).floor(), (end / det.sx).ceil() - 1);
  }

  /// Cuts boxes that may be several small lines joined ([mayHoldSmallLines])
  /// at the picture's empty rows between them ([lineBands], design §5.6): on
  /// a map shrunk more than 3× the small detector reads 14 px lines 24 px
  /// apart as one block, which no crop reads. Each part is then a small line
  /// that [_withSmallLinesFound] detects again at full resolution.
  _Detection _splitJoinedLines(img.Image src, _Detection det) {
    bool mayHold(DbBox b) =>
        mayHoldSmallLines(b, det.sx, det.sy, mapScale: det.mapScale);
    if (!det.lines.any(mayHold)) return det;
    final out = <DbBox>[];
    for (final b in det.lines) {
      if (!mayHold(b)) {
        out.add(b);
        continue;
      }
      checkCancelled?.call();
      final x = (b.left * det.sx).floor().clamp(0, src.width - 1);
      final y = (b.top * det.sy).floor().clamp(0, src.height - 1);
      final w = ((b.right + 1) * det.sx).ceil().clamp(x + 1, src.width) - x;
      final h = ((b.bottom + 1) * det.sy).ceil().clamp(y + 1, src.height) - y;
      out.addAll(
        splitBoxAtBands(
          b,
          lineBands(ocrGrayBand(src, x, y, w, h), w, h),
          top: y,
          width: w,
          sy: det.sy,
        ),
      );
    }
    return _Detection(out, det.sx, det.sy, mapScale: det.mapScale);
  }

  /// Splits detected lines at the gutters [lineCuts] finds in the picture
  /// (design §5.5): the detector reads close columns as one line.
  _Detection _splitAtGutters(img.Image src, _Detection det) {
    if (det.lines.length < 2) return det;
    final lines = <OcrGutterLine>[];
    for (final b in det.lines) {
      checkCancelled?.call();
      final x = (b.left * det.sx).floor().clamp(0, src.width - 1);
      final y = (b.top * det.sy).floor().clamp(0, src.height - 1);
      final w = ((b.right + 1) * det.sx).ceil().clamp(x + 1, src.width) - x;
      final h = ((b.bottom + 1) * det.sy).ceil().clamp(y + 1, src.height) - y;
      // A tilted line's bounds hold its neighbours' ink too; it is not cut.
      final runs = b.quad != null
          ? const <(int, int)>[]
          : inkFreeRuns(ocrGrayBand(src, x, y, w, h), w, h);
      lines.add((
        left: x.toDouble(),
        right: (x + w).toDouble(),
        top: y.toDouble(),
        bottom: (y + h).toDouble(),
        runs: [
          for (final (s, e) in runs) ((x + s).toDouble(), (x + e).toDouble()),
        ],
      ));
    }
    final cuts = lineCuts(lines);
    if (cuts.every((c) => c.isEmpty)) return det;
    final out = <DbBox>[];
    for (var i = 0; i < det.lines.length; i++) {
      final b = det.lines[i];
      var left = b.left;
      for (final (start, end)
          in cuts[i]..sort((p, q) => p.$1.compareTo(q.$1))) {
        // The part before the gap ends at its last inked column; the next
        // starts at the first inked column after it.
        final right = ((start / det.sx).floor() - 1).clamp(left, b.right);
        out.add(DbBox(left, b.top, right, b.bottom));
        left = (end / det.sx).floor().clamp(left, b.right);
      }
      out.add(DbBox(left, b.top, b.right, b.bottom));
    }
    return _Detection(out, det.sx, det.sy, mapScale: det.mapScale);
  }

  _Detection _detectRows(img.Image src) {
    checkCancelled?.call();
    final wide = src.width > src.height * 2;
    if (wide || src.height > src.width * 2) {
      final lines = <DbBox>[];
      var mapScale = 1.0;
      // Keep thin crops at their native scale instead of slicing a sentence
      // into height-sized fragments. Tall strips likewise need enough height
      // to contain a complete line on narrow labels.
      final span = math.max(wide ? _detMaxSide : src.width, _detMaxSide);
      if ((wide ? src.width : src.height) <= span) return _detectTile(src);
      for (final strip in ocrStrips(
        span,
        wide ? src.width : src.height,
        overlapPixels: wide ? span ~/ 2 : null,
      )) {
        final top = strip.top;
        checkCancelled?.call();
        final height = strip.height;
        final tile = img.copyCrop(
          src,
          x: wide ? top : 0,
          y: wide ? 0 : top,
          width: wide ? height : src.width,
          height: wide ? src.height : height,
        );
        final detected = _detectTile(tile);
        mapScale = math.max(mapScale, math.max(detected.sx, detected.sy));
        // A cut-edge glyph slice is not a second line. Its neighbour sees the
        // complete line within the overlap, even when the DB boxes do not touch.
        // DB's threshold/unclip can inset these slices several map pixels from
        // the bitmap boundary. Reserve eight map pixels inside the shared band.
        final edgeTolerance = 8 * detected.sy;
        final tileLines = <DbBox>[];
        for (final box in detected.lines) {
          if (!wide &&
              ((top > 0 && box.top * detected.sy <= edgeTolerance) ||
                  (top + height < src.height &&
                      box.bottom * detected.sy >= height - edgeTolerance))) {
            final lineHeight = box.height * detected.sy;
            if (lineHeight < strip.overlap - edgeTolerance) continue;
          }
          final quad = box.quad;
          var sourceBox = DbBox(
            (wide ? top : 0) + (box.left * detected.sx).round(),
            (wide ? 0 : top) + (box.top * detected.sy).round(),
            (wide ? top : 0) + (box.right * detected.sx).round(),
            (wide ? 0 : top) + (box.bottom * detected.sy).round(),
            quad: quad == null
                ? null
                : [
                    for (var k = 0; k < 8; k += 2) ...[
                      (wide ? top : 0) + quad[k] * detected.sx,
                      (wide ? 0 : top) + quad[k + 1] * detected.sy,
                    ],
                  ],
            angle: box.angle,
          );
          // Merge detections in the shared strip before recognition: clipping
          // the bitmap first and joining recognized strings loses characters.
          // Only compare with previous tiles, never two lines in one tile.
          for (var i = lines.length - 1; i >= 0; i--) {
            final other = lines[i];
            if ((wide ? other.right : other.bottom) <= top) continue;
            final xOverlap =
                math.min(sourceBox.right, other.right) -
                math.max(sourceBox.left, other.left);
            final yOverlap =
                math.min(sourceBox.bottom, other.bottom) -
                math.max(sourceBox.top, other.top);
            final sameLine =
                xOverlap > (wide ? -2 * detected.sx : 0) &&
                yOverlap > (wide ? 0 : -2 * detected.sy) &&
                (wide
                    ? yOverlap + detected.sy >=
                              math.min(sourceBox.height, other.height) * .65 &&
                          (sourceBox.top +
                                      sourceBox.bottom -
                                      other.top -
                                      other.bottom)
                                  .abs() <=
                              math.max(sourceBox.height, other.height)
                    : xOverlap >=
                              math.min(sourceBox.width, other.width) * .65 &&
                          (sourceBox.left +
                                      sourceBox.right -
                                      other.left -
                                      other.right)
                                  .abs() <=
                              math.max(sourceBox.width, other.width));
            if (!sameLine) continue;
            sourceBox = mergeLineViews(sourceBox, other, src.width, src.height);
            lines.removeAt(i);
          }
          tileLines.add(sourceBox);
        }
        lines.addAll(tileLines);
      }
      return _Detection(lines, 1, 1, mapScale: mapScale);
    }
    return _detectTile(src);
  }

  /// A bounded detection tile; unlike [_detectLines], this never tiles again.
  _Detection _detectTile(img.Image src) {
    checkCancelled?.call();
    final w = src.width, h = src.height;
    final scale = _detMaxSide / math.max(w, h);
    final rw = scale < 1 ? w * scale : w.toDouble();
    final rh = scale < 1 ? h * scale : h.toDouble();
    final nw = math.max(32, (rw / 32).round() * 32);
    final nh = math.max(32, (rh / 32).round() * 32);
    // Shrinking more than 2× by area keeps thin strokes that nearest sampling
    // skips (14 px text in a 12 MP photo, design §5.6); at 2× or less nearest
    // reads screenshots as well, and they keep today's input.
    final resized = scale < 0.5
        ? areaResize(src, nw, nh)
        : img.copyResize(src, width: nw, height: nh);
    final input = ocrDetTensor(resized);
    return decodeOcrRun(
      _det!,
      {
        'x': DartONNXTensor.float32(data: input, shape: [1, 3, nh, nw]),
      },
      (out) {
        final prob = out.values.first.data as Float32List;
        final lines = dbBoxes(prob, nw, nh, thresh: _detThresh, minArea: 8);
        return _Detection(lines, src.width / nw, src.height / nh);
      },
      runOptions: runOptions,
    );
  }

  /// Recognition: resize crop to height 48 (keep aspect), normalize
  /// (x/255-0.5)/0.5, run CRNN, CTC-greedy-decode with the line's confidence
  /// and where each character lies along the crop (`ctcDecodePlaced`: the
  /// crop is resized whole, with nothing added beside it).
  ({String text, double confidence, List<double>? edges, int steps})
  _recognizeCrop(img.Image crop, {bool korean = false}) {
    checkCancelled?.call();
    final tw = math.max(16, (crop.width * _recHeight / crop.height).round());
    final r = img.copyResize(crop, width: tw, height: _recHeight);
    final input = ocrRecTensor(r);
    final session = korean ? _koreanSession() : _rec!;
    // A Korean recognizer that cannot be loaded reads nothing: the general
    // one's reading wins, and no later line asks for it.
    if (session == null) {
      return (text: '', confidence: 0.0, edges: null, steps: 0);
    }
    final dict = korean ? _koreanDict! : _dict;
    return decodeOcrRun(
      session,
      {
        'x': DartONNXTensor.float32(data: input, shape: [1, 3, _recHeight, tw]),
      },
      (out) {
        final t = out.values.first;
        final data = t.data as Float32List;
        final placed = ctcDecodePlaced(data, t.shape[1], t.shape[2], dict);
        return (
          text: placed.text,
          confidence: placed.confidence,
          edges: placed.edges,
          steps: t.shape[1],
        );
      },
      runOptions: runOptions,
    );
  }

  void dispose() {
    _det?.dispose();
    _rec?.dispose();
    _layout?.dispose();
    _korean?.dispose();
    _det = null;
    _rec = null;
    _layout = null;
    _korean = null;
    // Release the env only AFTER its sessions are gone.
    _env?.dispose();
    _env = null;
  }
}

/// What a line is read from: [image], and its top edge in the picture's
/// pixels, the left end then the right (`x0, y0, x1, y1`), so a place along
/// it can be found in the picture.
class _Strip {
  const _Strip(this.image, this.top);

  final img.Image image;
  final List<double> top;
}

class _Detection {
  const _Detection(this.lines, this.sx, this.sy, {this.mapScale = 1});

  /// Line boxes in DB-map pixel space.
  final List<DbBox> lines;

  /// DB-map → source-image scale factors.
  final double sx, sy;

  /// For [lines] in source pixels already (a picture detected in strips,
  /// [sx] and [sy] 1), how many source pixels one pixel of the maps they
  /// were found on took: the small-text pass needs it (review 2026-11-23).
  /// 1 for lines in map pixels.
  final double mapScale;
}
