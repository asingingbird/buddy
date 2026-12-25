import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/image_content_palette.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/control_hit_target.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/named_slider.dart';
import '../../ui/widgets/top_bar.dart';

/// What the annotation editor produces on Apply.
enum AnnotationMode {
  /// Freehand/shape markup flattened ONTO a copy of the image, sent as a normal
  /// reference image (works on any vendor).
  annotate,

  /// An alpha-channel mask (painted region → transparent "edit here" holes) for
  /// OpenAI inpainting. The original image is untouched; only the mask is sent.
  mask,
}

/// Result of an annotation session.
class AnnotationResult {
  const AnnotationResult({required this.mode, required this.bytes});
  final AnnotationMode mode;

  /// PNG bytes: the flattened annotated image (annotate) or the mask (mask).
  final Uint8List bytes;
}

enum _Tool { brush, circle, arrow }

class _Stroke {
  _Stroke(this.tool, this.color, this.width, this.points, this.mode);
  final _Tool tool;
  final Color color;
  final double width;
  final List<Offset> points; // brush: path; circle/arrow: [start, end]
  final AnnotationMode mode;
}

/// Full-screen editor to annotate a reference image (brush/circle/arrow) or
/// paint an inpainting mask. Returns an [AnnotationResult] via Navigator.pop,
/// or null if cancelled. Coordinates are tracked in the image's pixel space so
/// the flatten is pixel-accurate regardless of on-screen scale.
class AnnotationEditor extends ConsumerStatefulWidget {
  const AnnotationEditor({
    super.key,
    required this.imageBytes,
    this.allowMask = false,
  });

  final Uint8List imageBytes;

  /// Whether to offer the OpenAI mask mode (only for models that support it).
  final bool allowMask;

  @override
  ConsumerState<AnnotationEditor> createState() => _AnnotationEditorState();
}

class _AnnotationEditorState extends ConsumerState<AnnotationEditor> {
  ui.Image? _image;
  Object? _decodeError;
  final List<_Stroke> _strokes = [];
  _Stroke? _active;

  _Tool _tool = _Tool.brush;
  AnnotationMode _mode = AnnotationMode.annotate;
  Color _color = ImageContentPalette.annotationRed;
  double _width = 8;
  double _maskWidth = 40;
  bool _busy = false;

  static const _palette = ImageContentPalette.annotationInks;

  /// What a screen reader calls ink [c]'s swatch: its name, or its hex code
  /// for one outside the palette (owner, 2026-11-28, SET-54.16 A).
  static String _inkLabel(AppLocalizations l10n, Color c) {
    final hex = c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2);
    return l10n.annotateColorLabel(
      ImageContentPalette.inkName(l10n, c) ?? '#${hex.toUpperCase()}',
    );
  }

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.imageBytes);
      try {
        final frame = await codec.getNextFrame();
        if (mounted) {
          setState(() => _image = frame.image);
        } else {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (e, stack) {
      if (!mounted) return;
      setState(() => _decodeError = e);
      final notice = describeErrorNotice(
        AppLocalizations.of(context),
        e,
        context: ErrorContext.tool,
      );
      Report.errorFrom(
        ref,
        'draw',
        notice.message,
        summary: notice.summary,
        error: e,
        stack: stack,
      );
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  /// Maps a local tap position (within the fitted image box) to image pixels.
  Offset _toImageSpace(Offset local, Size boxSize) {
    final img = _image!;
    final scale = _fitScale(img, boxSize);
    final drawnW = img.width * scale;
    final drawnH = img.height * scale;
    final dx = (boxSize.width - drawnW) / 2;
    final dy = (boxSize.height - drawnH) / 2;
    return Offset((local.dx - dx) / scale, (local.dy - dy) / scale);
  }

  static double _fitScale(ui.Image img, Size box) {
    final sx = box.width / img.width;
    final sy = box.height / img.height;
    return sx < sy ? sx : sy;
  }

  void _onDown(Offset img, double scale) {
    // Mask mode always paints as a broad brush; annotate uses the chosen tool.
    final tool = _mode == AnnotationMode.mask ? _Tool.brush : _tool;
    final w = _mode == AnnotationMode.mask ? _maskWidth : _width;
    _active = _Stroke(tool, _color, w / scale, [img, img], _mode);
    setState(() {});
  }

  void _onMove(Offset img) {
    final s = _active;
    if (s == null) return;
    if (s.tool == _Tool.brush) {
      s.points.add(img);
    } else {
      s.points[1] = img; // circle/arrow: drag the end point
    }
    setState(() {});
  }

  void _onUp() {
    if (_active != null) {
      _strokes.add(_active!);
      _active = null;
      setState(() {});
    }
  }

  void _undo() {
    final index = _strokes.lastIndexWhere((stroke) => stroke.mode == _mode);
    if (index >= 0) setState(() => _strokes.removeAt(index));
  }

  Future<void> _apply() async {
    final img = _image;
    if (img == null || !_strokes.any((stroke) => stroke.mode == _mode)) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _busy = true);
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final size = Size(img.width.toDouble(), img.height.toDouble());

      if (_mode == AnnotationMode.mask) {
        // Mask: opaque white base = keep; painted strokes punch transparent holes
        // = the region to regenerate (OpenAI /images/edits convention).
        canvas.drawRect(
          Offset.zero & size,
          Paint()..color = ImageContentPalette.maskKeep,
        );
        final clear = Paint()
          ..blendMode = BlendMode.clear
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        for (final s in _strokes.where((s) => s.mode == _mode)) {
          _paintStroke(canvas, s, clear, maskClear: true);
        }
      } else {
        // Annotate: draw the original image, then the markup on top.
        canvas.drawImage(img, Offset.zero, Paint());
        for (final s in _strokes.where((s) => s.mode == _mode)) {
          _paintStroke(canvas, s, Paint());
        }
      }

      final picture = recorder.endRecording();
      try {
        final out = await picture.toImage(img.width, img.height);
        try {
          final data = await out.toByteData(format: ui.ImageByteFormat.png);
          if (!mounted) return;
          Navigator.of(context).pop(
            data == null
                ? null
                : AnnotationResult(
                    mode: _mode,
                    bytes: data.buffer.asUint8List(),
                  ),
          );
        } finally {
          out.dispose();
        }
      } finally {
        picture.dispose();
      }
    } catch (e, stack) {
      if (mounted) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          e,
          context: ErrorContext.tool,
        );
        Report.errorFrom(
          ref,
          'draw',
          notice.message,
          summary: notice.summary,
          error: e,
          stack: stack,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _paintStroke(
    Canvas canvas,
    _Stroke s,
    Paint base, {
    bool maskClear = false,
  }) {
    final p = base
      ..color = maskClear ? ImageContentPalette.maskClearInk : s.color
      ..strokeWidth = s.width
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (s.tool) {
      case _Tool.brush:
        final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
        for (final pt in s.points.skip(1)) {
          path.lineTo(pt.dx, pt.dy);
        }
        canvas.drawPath(path, p);
      case _Tool.circle:
        // The drag defines the DIAMETER: start and end points are opposite
        // ends of the circle, so the center is their midpoint.
        final center = (s.points[0] + s.points[1]) / 2;
        final r = (s.points[1] - s.points[0]).distance / 2;
        canvas.drawCircle(center, r, p);
      case _Tool.arrow:
        _drawArrow(canvas, s.points[0], s.points[1], p);
    }
  }

  void _drawArrow(Canvas canvas, Offset a, Offset b, Paint p) {
    canvas.drawLine(a, b, p);
    final angle = (b - a).direction;
    // Arrow head scales with stroke width (min 16 so thin lines still show one).
    final head = (p.strokeWidth * 3).clamp(16.0, 96.0);
    const spread = 0.5;
    canvas.drawLine(b, b - Offset.fromDirection(angle - spread, head), p);
    canvas.drawLine(b, b - Offset.fromDirection(angle + spread, head), p);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final img = _image;
    return Scaffold(
      backgroundColor: cs.surface,
      extendBodyBehindAppBar: false,
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
        elevation: 0,
        leadingWidth: topBarLeadingWidth(1),
        leading: TopBarCluster.leading(
          children: [
            TopBarIconButton(
              icon: const Icon(AppIcons.close),
              tooltip: l10n.actionCancel,
              color: cs.onSurface,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        title: Text(
          _mode == AnnotationMode.mask
              ? l10n.annotatePaintMask
              : l10n.annotateModeAnnotate,
          style: TextStyle(color: cs.onSurface, fontWeight: FontWeight.w600),
        ),
        actions: [
          TopBarCluster.actions(
            children: [
              TopBarIconButton(
                icon: const Icon(AppIcons.undo),
                tooltip: l10n.annotateUndo,
                color: cs.onSurface,
                onPressed:
                    !_strokes.any((stroke) => stroke.mode == _mode) || _busy
                    ? null
                    : _undo,
              ),
              // The filled pill ends 16 px in, as the icon-button circles do.
              Padding(
                padding: const EdgeInsetsDirectional.only(end: AppSpacing.sm),
                child: TextButton(
                  onPressed: _busy || _decodeError != null ? null : _apply,
                  style: TextButton.styleFrom(
                    backgroundColor: cs.primary,
                    foregroundColor: cs.onPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                  child: Text(
                    l10n.annotateApply,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      // Clear of a side system bar or cutout, so the picture and the tools
      // centre under the title (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            // Canvas fills the space ABOVE the toolbar, so the tool panel never
            // overlaps the image and you can't draw underneath it.
            Expanded(
              child: Container(
                color: cs.surface,
                child: img == null
                    ? Center(
                        child: _decodeError == null
                            ? const CircularProgressIndicator()
                            : Text(
                                describeError(
                                  l10n,
                                  _decodeError,
                                  context: ErrorContext.tool,
                                ),
                                style: TextStyle(color: cs.onSurface),
                              ),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final box = constraints.biggest;
                          return GestureDetector(
                            onPanStart: (d) => _onDown(
                              _toImageSpace(d.localPosition, box),
                              _fitScale(img, box),
                            ),
                            onPanUpdate: (d) =>
                                _onMove(_toImageSpace(d.localPosition, box)),
                            onPanEnd: (_) => _onUp(),
                            child: CustomPaint(
                              size: box,
                              painter: _EditorPainter(
                                image: img,
                                strokes: [
                                  for (final stroke in [..._strokes, ?_active])
                                    if (stroke.mode == _mode) stroke,
                                ],
                                mask: _mode == AnnotationMode.mask,
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                MediaQuery.paddingOf(context).bottom + AppSpacing.md,
              ),
              child: _toolbar(l10n),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(AppLocalizations l10n) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.xl),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 15, sigmaY: 15),
            child: Container(
              decoration: BoxDecoration(
                color: cs.surfaceContainer,
                border: Border.all(color: cs.outlineVariant, width: 0.5),
                borderRadius: BorderRadius.circular(AppRadius.xl),
              ),
              padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.sm,
                horizontal: AppSpacing.md,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.allowMask) ...[
                    SegmentedButton<AnnotationMode>(
                      style: SegmentedButton.styleFrom(
                        backgroundColor: cs.surfaceContainerHighest,
                        selectedBackgroundColor: cs.primary,
                        foregroundColor: cs.onSurface,
                        selectedForegroundColor: cs.onPrimary,
                        side: BorderSide.none,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                        ),
                      ),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: AnnotationMode.annotate,
                          icon: const Icon(AppIcons.annotateHeader, size: 18),
                          label: Text(
                            l10n.annotateModeAnnotate,
                            style: TextStyle(
                              fontSize: AppTypography.scaled(context, 1.0),
                            ),
                          ),
                        ),
                        ButtonSegment(
                          value: AnnotationMode.mask,
                          icon: const Icon(AppIcons.toolFill, size: 18),
                          label: Text(
                            l10n.annotateModeMask,
                            style: TextStyle(
                              fontSize: AppTypography.scaled(context, 1.0),
                            ),
                          ),
                        ),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (s) =>
                          setState(() => _mode = s.first),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  // Wrap the invisible targets on narrow screens without growing
                  // the painted swatches. Hidden mask colours keep their layout
                  // space, but expose neither hit targets nor semantics. Every
                  // row starts at the left with the targets touching, so the
                  // dots keep one 48 px pitch on every row (REG-247.7).
                  Wrap(
                    alignment: WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: AppSpacing.xs,
                    children: [
                      _toolButton(_Tool.brush, AppIcons.toolBrush),
                      _toolButton(_Tool.circle, AppIcons.toolCircle),
                      _toolButton(_Tool.arrow, AppIcons.toolArrow),
                      Container(width: 1, height: 24, color: cs.outlineVariant),
                      for (final c in _palette)
                        Visibility(
                          visible: _mode == AnnotationMode.annotate,
                          maintainState: true,
                          maintainAnimation: true,
                          maintainSize: true,
                          child: Semantics(
                            label: _inkLabel(l10n, c),
                            button: true,
                            selected: _color == c,
                            child: ControlHitTarget(
                              child: Material(
                                type: MaterialType.transparency,
                                shape: CircleBorder(
                                  side: BorderSide(
                                    color: _color == c
                                        ? cs.onSurface
                                        : Colors.transparent,
                                    width: 2,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  onTap: () => setState(() => _color = c),
                                  customBorder: const CircleBorder(),
                                  child: SizedBox(
                                    width: 28,
                                    height: 28,
                                    child: Center(
                                      child: Ink(
                                        width: 20,
                                        height: 20,
                                        decoration: BoxDecoration(
                                          color: c,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: cs.outlineVariant,
                                            width: 0.5,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Row(
                    children: [
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          color: cs.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: cs.primary,
                            inactiveTrackColor: cs.outlineVariant,
                            thumbColor: cs.primary,
                            overlayColor: cs.primary.withValues(alpha: 0.2),
                          ),
                          child: NamedSlider(
                            label: l10n.brushWidth,
                            child: Slider(
                              value: _mode == AnnotationMode.mask
                                  ? _maskWidth
                                  : _width,
                              min: _mode == AnnotationMode.mask ? 8 : 2,
                              max: _mode == AnnotationMode.mask ? 120 : 48,
                              semanticFormatterCallback: (v) => l10n
                                  .pixelsSemanticValue(v.round().toString()),
                              onChanged: (v) => setState(() {
                                if (_mode == AnnotationMode.mask) {
                                  _maskWidth = v;
                                } else {
                                  _width = v;
                                }
                              }),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: cs.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolButton(_Tool t, IconData icon) {
    final selected = _tool == t;
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final label = switch (t) {
      _Tool.brush => l10n.annotateToolBrush,
      _Tool.circle => l10n.annotateToolCircle,
      _Tool.arrow => l10n.annotateToolArrow,
    };
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      // One stop named once: the tooltip names it, so a label too would be
      // read twice on iOS and older Android (REG-303 line 18).
      child: MergeSemantics(
        child: Semantics(
          selected: selected,
          child: IconButton(
            tooltip: label,
            onPressed: _mode == AnnotationMode.mask && t != _Tool.brush
                ? null
                : () => setState(() => _tool = t),
            style: IconButton.styleFrom(
              backgroundColor: selected ? cs.primary : Colors.transparent,
              foregroundColor: selected ? cs.onPrimary : cs.onSurfaceVariant,
            ),
            icon: Icon(icon, size: 18),
          ),
        ),
      ),
    );
  }
}

class _EditorPainter extends CustomPainter {
  _EditorPainter({
    required this.image,
    required this.strokes,
    required this.mask,
  });
  final ui.Image image;
  final List<_Stroke> strokes;
  final bool mask;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = _AnnotationEditorState._fitScale(image, size);
    final drawnW = image.width * scale;
    final drawnH = image.height * scale;
    final dx = (size.width - drawnW) / 2;
    final dy = (size.height - drawnH) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);
    // Base image.
    canvas.drawImage(image, Offset.zero, Paint());
    // In mask mode, dim painted regions with a translucent overlay so the user
    // sees what they've selected (the real mask is built on Apply).
    for (final s in strokes) {
      final p = Paint()
        ..color = mask ? ImageContentPalette.maskPreview : s.color
        ..strokeWidth = s.width
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      switch (s.tool) {
        case _Tool.brush:
          final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
          for (final pt in s.points.skip(1)) {
            path.lineTo(pt.dx, pt.dy);
          }
          canvas.drawPath(path, p);
        case _Tool.circle:
          final center = (s.points[0] + s.points[1]) / 2;
          final r = (s.points[1] - s.points[0]).distance / 2;
          canvas.drawCircle(center, r, p);
        case _Tool.arrow:
          canvas.drawLine(s.points[0], s.points[1], p);
          final angle = (s.points[1] - s.points[0]).direction;
          final head = (s.width * 3).clamp(16.0, 96.0);
          canvas.drawLine(
            s.points[1],
            s.points[1] - Offset.fromDirection(angle - 0.5, head),
            p,
          );
          canvas.drawLine(
            s.points[1],
            s.points[1] - Offset.fromDirection(angle + 0.5, head),
            p,
          );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EditorPainter old) =>
      old.strokes != strokes || old.image != image || old.mask != mask;
}
