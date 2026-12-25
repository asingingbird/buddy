import 'ocr_document.dart';
import 'ocr_line_join.dart';
import 'ocr_text_role.dart';

export 'ocr_line_join.dart' show joinOcrLines;
export 'ocr_text_role.dart' show OcrTextRole;

/// Lines of a picture taken together: a chain that may be one text flow
/// (`ocrChains`), or a unit the translation model read as one sentence,
/// item or label ([ocrUnitGroup]). It keeps its source lines, so drawing
/// knows their geometry.
class OcrTextGroup {
  const OcrTextGroup({
    required this.id,
    required this.regionId,
    required this.role,
    required this.lines,
    required this.regionRect,
  });

  final String id;
  final String regionId;
  final OcrTextRole role;
  final List<OcrTextLine> lines;

  /// Bounds of the real layout region containing this group. This is wider than
  /// [rect] for aligned labels and controls, and is therefore the correct frame
  /// of reference for source alignment.
  final List<double> regionRect;

  List<double> get rect => unionOcrRects(lines.map((l) => l.rect));
  double get medianLineHeight {
    final heights = lines.map((l) => l.estimatedLineHeight).toList()..sort();
    return heights[heights.length ~/ 2];
  }

  String get sourceText => joinOcrLines(lines.map((l) => l.text).toList());
}

/// The group for a unit of [lines], one sentence, item or label, in
/// [region]: classified (label, button, paragraph …) on its own lines and
/// [text], by default theirs joined.
OcrTextGroup ocrUnitGroup(
  String id,
  List<OcrTextLine> lines,
  OcrLayoutRegion region, {
  String? text,
}) => OcrTextGroup(
  id: id,
  regionId: region.id,
  role: classifyOcrTextRole(
    OcrRoleInput(
      text: text ?? joinOcrLines([for (final l in lines) l.text]),
      lines: lines,
      region: region,
      regionLineCount: region.lineIds.length,
    ),
  ),
  lines: lines,
  regionRect: region.rect,
);
