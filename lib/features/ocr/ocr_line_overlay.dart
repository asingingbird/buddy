import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/ocr/ocr_line_join.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import 'ocr_screen_controller.dart' show OcrLineBox, ocrKeepsLines;

/// A picture's lines as text to select (owner, 2026-11-24): each line's
/// text laid over its box, its glyphs clear and stretched to the box (along
/// its slant when it is tilted), all in one selection area. A drag across
/// the picture selects the lines under it in reading order, part of a line
/// or several; a double-click or double-tap a word; a long press on a
/// phone, with handles. Copy (⌘C or Ctrl+C, or the menu) takes the text
/// selected, a block's lines joined as its paragraph (a column of short
/// labels keeping its lines), blocks a blank line apart, as the card's own
/// Copy gives it.
///
/// Laid over the picture as drawn, its size. A tap on it that selects
/// nothing, with nothing selected before, is [onTap]'s: the picture's
/// viewer opens as from a picture with no text.
class OcrLineOverlay extends StatefulWidget {
  const OcrLineOverlay({
    super.key,
    required this.blocks,
    required this.boxes,
    this.onTap,
  });

  /// The text, block by block and line by line in reading order.
  final List<List<String>> blocks;

  /// Where each line of [blocks] lies in the picture, as [blocks] has them.
  final List<List<OcrLineBox>> boxes;

  final VoidCallback? onTap;

  @override
  State<OcrLineOverlay> createState() => _OcrLineOverlayState();
}

class _OcrLineOverlayState extends State<OcrLineOverlay> {
  final _delegate = OcrLineSelectionDelegate();
  final _registrars = <_LineRegistrar>[];

  /// Focused by a press on the picture, so ⌘C or Ctrl+C reaches the
  /// selection; no stop of its own for Tab, which stops on the picture.
  final _focus = FocusNode(debugLabel: 'OcrLineOverlay', skipTraversal: true);
  final _area = GlobalKey<SelectionAreaState>();

  /// The list the card is in: as it scrolls, a phone's selection handles
  /// and its menu go, as they would out of view (they are drawn over the
  /// list, not in it); the selection stays.
  ScrollPosition? _list;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final list = Scrollable.maybeOf(context)?.position;
    if (list != _list) {
      _list?.removeListener(_scrolled);
      _list = list?..addListener(_scrolled);
    }
  }

  void _scrolled() => _area.currentState?.selectableRegion.hideToolbar();

  /// The tap being watched, from its press: where and when it went down,
  /// whether anything was selected then, and whether it has moved since.
  int? _pointer;
  Offset? _downAt;
  Duration? _downTime;
  bool _selectedAtDown = false;
  bool _moved = false;

  /// A tap waits out a double tap's window before it opens the viewer: a
  /// second press selects a word instead.
  Timer? _tap;

  @override
  void dispose() {
    _list?.removeListener(_scrolled);
    _tap?.cancel();
    _delegate.dispose();
    _focus.dispose();
    super.dispose();
  }

  _LineRegistrar _registrar(int line) {
    while (_registrars.length <= line) {
      _registrars.add(_LineRegistrar(_delegate, _registrars.length));
    }
    return _registrars[line];
  }

  bool get _selected => _delegate.value.status == SelectionStatus.uncollapsed;

  void _down(PointerDownEvent event) {
    _tap?.cancel();
    _tap = null;
    if (_pointer != null) {
      // A second finger: no tap.
      _pointer = -1;
      return;
    }
    _pointer = event.pointer;
    _downAt = event.position;
    _downTime = event.timeStamp;
    _moved = event.buttons != kPrimaryButton;
    _selectedAtDown =
        _selected ||
        HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
  }

  void _move(PointerMoveEvent event) {
    if (event.pointer != _pointer || _downAt == null) return;
    final slop = event.kind == PointerDeviceKind.mouse
        ? kPrecisePointerHitSlop
        : kTouchSlop;
    if ((event.position - _downAt!).distance > slop) _moved = true;
  }

  void _up(PointerUpEvent event) {
    final pointer = _pointer;
    if (pointer == null) return;
    if (event.pointer != pointer && pointer != -1) return;
    _pointer = null;
    final held = _downTime == null ? null : event.timeStamp - _downTime!;
    final tap =
        pointer == event.pointer &&
        !_moved &&
        !_selectedAtDown &&
        held != null &&
        held < kLongPressTimeout &&
        widget.onTap != null;
    if (!tap) return;
    _tap = Timer(kDoubleTapTimeout, () {
      _tap = null;
      // A double tap, or a press held to select, chose words instead.
      if (mounted && !_selected) widget.onTap?.call();
    });
  }

  void _cancel(PointerCancelEvent event) {
    if (event.pointer == _pointer) _pointer = null;
  }

  @override
  Widget build(BuildContext context) {
    final lines = <({int block, String text, OcrLineBox box})>[
      for (final (b, block) in widget.blocks.indexed)
        if (b < widget.boxes.length && widget.boxes[b].length == block.length)
          for (final (i, text) in block.indexed)
            (block: b, text: text, box: widget.boxes[b][i]),
    ];
    _delegate.blocks = [for (final line in lines) line.block];
    _delegate.keepsLines = {
      for (final (b, block) in widget.blocks.indexed)
        if (b < widget.boxes.length &&
            widget.boxes[b].length == block.length &&
            ocrKeepsLines(widget.boxes[b]))
          b,
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _cancel,
          // The detected-text button reads the text; here it is only to be
          // selected.
          child: ExcludeSemantics(
            child: DefaultSelectionStyle(
              // Seen over any picture, light or dark.
              selectionColor: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: 0.4),
              child: SelectionArea(
                key: _area,
                focusNode: _focus,
                contextMenuBuilder: appSelectionContextMenu,
                child: SelectionContainer(
                  delegate: _delegate,
                  child: SizedBox.fromSize(
                    size: size,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (final (i, line) in lines.indexed)
                          _placed(
                            context,
                            i,
                            line.text,
                            line.box,
                            size,
                            _registrar(i),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The size the line's text is laid out at before it is stretched over
  /// its box: a unit of the picture's layout, not a type size, so it does
  /// not follow the UI's text size setting.
  static const _layoutUnit = 20.0;

  /// The line's text: transparent, a line high in its own units, to be
  /// stretched over its box.
  static const _style = TextStyle(
    fontSize: _layoutUnit,
    height: 1.2,
    color: Colors.transparent,
  );

  /// Each placed line's text as laid out last, so a frame that only moves
  /// or resizes the picture measures nothing.
  final _laid =
      <
        int,
        ({
          String text,
          List<double> edges,
          TextStyle base,
          ({InlineSpan span, double shift}) laid,
        })
      >{};

  /// [text] over [box] in a picture drawn [size], registered as line
  /// [line] by [registrar]. Where the recognizer placed its characters
  /// ([OcrLineBox.edges]), its text spans from the first's start to the
  /// last's end, each character as wide as its place; else it is stretched
  /// evenly over the whole box.
  Widget _placed(
    BuildContext context,
    int line,
    String text,
    OcrLineBox box,
    Size size,
    _LineRegistrar registrar,
  ) {
    final edges = ocrUsableEdges(text, box.edges);
    final laid = edges == null ? null : _spanOf(context, line, text, edges);
    final from = laid == null ? 0.0 : edges!.first;
    final to = laid == null ? 1.0 : edges!.last;
    final words = SelectionRegistrarScope(
      registrar: registrar,
      child: FittedBox(
        fit: BoxFit.fill,
        child: laid == null
            ? Text(
                text,
                maxLines: 1,
                softWrap: false,
                textScaler: TextScaler.noScaling,
                style: _style,
              )
            // Its first character back to the text's start: letter spacing
            // sets every character off by half of the first's.
            : Transform.translate(
                offset: Offset(-laid.shift, 0),
                child: Text.rich(
                  laid.span,
                  maxLines: 1,
                  softWrap: false,
                  textScaler: TextScaler.noScaling,
                  style: _style,
                ),
              ),
      ),
    );
    final quad = box.quad;
    if (quad != null && quad.length == 8) {
      final p = [
        for (var k = 0; k < 4; k++)
          Offset(quad[2 * k] * size.width, quad[2 * k + 1] * size.height),
      ];
      final along = p[1] - p[0], across = p[3] - p[0];
      if (along.distance >= 1 && across.distance >= 1) {
        final length = along.distance * (to - from);
        final centre = p[0] + along * ((from + to) / 2) + across / 2;
        return Positioned(
          left: centre.dx - length / 2,
          top: centre.dy - across.distance / 2,
          width: math.max(1, length),
          height: across.distance,
          child: Transform.rotate(
            angle: math.atan2(along.dy, along.dx),
            child: words,
          ),
        );
      }
    }
    final r = box.rect;
    return Positioned(
      left: (r[0] + r[2] * from) * size.width,
      top: r[1] * size.height,
      width: math.max(1, r[2] * (to - from) * size.width),
      height: math.max(1, r[3] * size.height),
      child: words,
    );
  }

  /// [text] as spans, a character each, spaced so that each takes the
  /// share of the text's width its [edges] give it: the text measured in
  /// its font, each character's letter spacing the difference between its
  /// place and its own width; and how far the spacing sets the first
  /// character off the text's start. Null when the text cannot be measured
  /// left to right.
  ({InlineSpan span, double shift})? _spanOf(
    BuildContext context,
    int line,
    String text,
    List<double> edges,
  ) {
    final base = DefaultTextStyle.of(context).style.merge(_style);
    final kept = _laid[line];
    if (kept != null &&
        kept.text == text &&
        identical(kept.edges, edges) &&
        kept.base == base) {
      return kept.laid;
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: base),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    try {
      // Where each character begins in the text as its font sets it.
      final starts = <int>[0];
      for (final c in text.characters) {
        starts.add(starts.last + c.length);
      }
      final xs = [
        for (final o in starts)
          painter.getOffsetForCaret(TextPosition(offset: o), Rect.zero).dx,
      ];
      final natural = xs.last - xs.first;
      final placed = edges.last - edges.first;
      if (natural <= 0 || placed <= 0) return null;
      final children = <InlineSpan>[];
      for (var k = 0; k + 1 < starts.length; k++) {
        final own = xs[k + 1] - xs[k];
        if (own < 0) return null;
        final share =
            (edges[starts[k + 1]] - edges[starts[k]]) / placed * natural;
        children.add(
          TextSpan(
            text: text.substring(starts[k], starts[k + 1]),
            style: TextStyle(letterSpacing: share - own),
          ),
        );
      }
      final span = TextSpan(children: children);
      // Measured, not assumed: where the spaced text's first character
      // begins.
      final spaced = TextPainter(
        text: TextSpan(style: base, children: [span]),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        maxLines: 1,
      )..layout();
      final first = spaced.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: starts[1]),
      );
      spaced.dispose();
      final laid = (
        span: span as InlineSpan,
        shift: first.isEmpty ? 0.0 : first.first.left,
      );
      _laid[line] = (text: text, edges: edges, base: base, laid: laid);
      return laid;
    } finally {
      painter.dispose();
    }
  }
}

/// [edges] when they place every code unit of [text] (one more edge than
/// code units, each in the line and none before the last): else null, and
/// the text is stretched over its box.
@visibleForTesting
List<double>? ocrUsableEdges(String text, List<double>? edges) {
  if (edges == null || text.isEmpty || edges.length != text.length + 1) {
    return null;
  }
  for (var i = 0; i < edges.length; i++) {
    final e = edges[i];
    if (!e.isFinite || e < 0 || e > 1) return null;
    if (i > 0 && e < edges[i - 1]) return null;
  }
  return edges.last > edges.first ? edges : null;
}

/// Registers a line's text with [delegate] as line [line] in reading
/// order.
class _LineRegistrar implements SelectionRegistrar {
  _LineRegistrar(this.delegate, this.line);

  final OcrLineSelectionDelegate delegate;
  final int line;

  @override
  void add(Selectable selectable) {
    delegate._lineOf[selectable] = line;
    delegate.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    delegate.remove(selectable);
    if (delegate._lineOf[selectable] == line) {
      delegate._lineOf.remove(selectable);
    }
  }
}

/// The selection over an [OcrLineOverlay]'s lines, in reading order rather
/// than in the order the lines lie on screen: a picture of two columns
/// reads one column, then the next.
///
/// An edge dragged to a point goes to the line nearest it; every line
/// between that line and the other edge's, in reading order, is selected
/// whole, and no other line. Flutter's own selection walks its lines from
/// the edge's last line toward the point by their places on screen, which
/// stops short, or skips lines, where reading order is not screen order.
@visibleForTesting
class OcrLineSelectionDelegate
    extends MultiSelectableSelectionContainerDelegate {
  /// The block each line is in, by its place in reading order.
  List<int> blocks = const [];

  /// The blocks whose lines a copy keeps as lines (`ocrKeepsLines`).
  Set<int> keepsLines = const {};

  final _lineOf = <Selectable, int>{};

  int _line(Selectable selectable) => _lineOf[selectable] ?? 0;

  int _blockOf(Selectable selectable) {
    final line = _line(selectable);
    return line < blocks.length ? blocks[line] : line;
  }

  @override
  Comparator<Selectable> get compareOrder =>
      (a, b) => _line(a).compareTo(_line(b));

  /// Lines come in only while the card is built anew, with nothing
  /// selected.
  @override
  void ensureChildUpdated(Selectable selectable) {}

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    if (selectables.isEmpty) return SelectionResult.none;
    final isEnd = event.type == SelectionEventType.endEdgeUpdate;
    final at = _nearest(event.globalPosition);
    if (isEnd) {
      currentSelectionEndIndex = at;
    } else {
      currentSelectionStartIndex = at;
    }
    final start = currentSelectionStartIndex, end = currentSelectionEndIndex;
    if (start == -1 || end == -1) {
      // The first edge: its line takes it, and no other line has any.
      for (var i = 0; i < selectables.length; i++) {
        if (i != at) {
          dispatchSelectionEventToChild(
            selectables[i],
            const ClearSelectionEvent(),
          );
        }
      }
      dispatchSelectionEventToChild(selectables[at], event);
      return SelectionResult.end;
    }
    final forward = end >= start;
    final other = isEnd ? start : end;
    for (var i = 0; i < selectables.length; i++) {
      final selectable = selectables[i];
      if (i < math.min(start, end) || i > math.max(start, end)) {
        dispatchSelectionEventToChild(selectable, const ClearSelectionEvent());
      } else if (i == at) {
        // Its other edge runs to its start or end, toward the other line.
        if (start != end) {
          dispatchSelectionEventToChild(
            selectable,
            isEnd
                ? _edge(selectable, isEnd: false, atStart: forward)
                : _edge(selectable, isEnd: true, atStart: !forward),
          );
        }
        dispatchSelectionEventToChild(selectable, event);
      } else if (i == other) {
        // The other edge's line keeps that edge; its side toward this
        // edge runs to its end, or to its start when the selection runs
        // back.
        dispatchSelectionEventToChild(
          selectable,
          isEnd
              ? _edge(selectable, isEnd: true, atStart: !forward)
              : _edge(selectable, isEnd: false, atStart: forward),
        );
      } else {
        // Between them: the whole line, in the selection's direction.
        dispatchSelectionEventToChild(
          selectable,
          _edge(selectable, isEnd: false, atStart: forward),
        );
        dispatchSelectionEventToChild(
          selectable,
          _edge(selectable, isEnd: true, atStart: !forward),
        );
      }
    }
    return SelectionResult.end;
  }

  /// An edge update for [selectable] at its text's start ([atStart]) or
  /// end: a point just above its first glyph, or just below its last.
  SelectionEdgeUpdateEvent _edge(
    Selectable selectable, {
    required bool isEnd,
    required bool atStart,
  }) {
    final bounds = _bounds(selectable);
    final local = atStart
        ? Offset(bounds.center.dx, bounds.top - 1)
        : Offset(bounds.center.dx, bounds.bottom + 1);
    final global = MatrixUtils.transformPoint(
      selectable.getTransformTo(null),
      local,
    );
    return isEnd
        ? SelectionEdgeUpdateEvent.forEnd(globalPosition: global)
        : SelectionEdgeUpdateEvent.forStart(globalPosition: global);
  }

  static Rect _bounds(Selectable selectable) {
    final boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return Rect.zero;
    return boxes.skip(1).fold(boxes.first, (a, b) => a.expandToInclude(b));
  }

  /// The index of the line nearest [global]: the first whose box holds it,
  /// or the one closest to it.
  int _nearest(Offset global) {
    var best = 0;
    var bestDistance = double.infinity;
    for (var i = 0; i < selectables.length; i++) {
      final selectable = selectables[i];
      final bounds = _bounds(selectable);
      final transform = selectable.getTransformTo(null);
      final corners = [
        for (final corner in [
          bounds.topLeft,
          bounds.topRight,
          bounds.bottomRight,
          bounds.bottomLeft,
        ])
          MatrixUtils.transformPoint(transform, corner),
      ];
      final distance = _distanceTo(corners, global);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = i;
        if (distance == 0) break;
      }
    }
    return best;
  }

  /// How far [point] is from the quadrilateral [corners], 0 inside it.
  static double _distanceTo(List<Offset> corners, Offset point) {
    var inside = true;
    double? sign;
    var nearest = double.infinity;
    for (var k = 0; k < corners.length; k++) {
      final a = corners[k], b = corners[(k + 1) % corners.length];
      final edge = b - a, to = point - a;
      final cross = edge.dx * to.dy - edge.dy * to.dx;
      if (cross != 0) {
        sign ??= cross.sign;
        if (cross.sign != sign) inside = false;
      }
      final length = edge.distanceSquared;
      final t = length == 0
          ? 0.0
          : ((to.dx * edge.dx + to.dy * edge.dy) / length).clamp(0.0, 1.0);
      nearest = math.min(nearest, (point - (a + edge * t)).distance);
    }
    return inside ? 0 : nearest;
  }

  /// The text selected, in reading order: a block's lines joined as its
  /// paragraph (`joinOcrLines`), or one a line in a block that keeps them
  /// ([keepsLines]), blocks a blank line apart.
  @override
  SelectedContent? getSelectedContent() {
    final paragraphs = <String>[];
    var lines = <String>[];
    int? block;
    String paragraph() => keepsLines.contains(block)
        ? [for (final line in lines) line.trim()].join('\n')
        : joinOcrLines(lines);
    for (final selectable in selectables) {
      final text = selectable.getSelectedContent()?.plainText ?? '';
      if (text.trim().isEmpty) continue;
      final its = _blockOf(selectable);
      if (block != null && its != block && lines.isNotEmpty) {
        paragraphs.add(paragraph());
        lines = [];
      }
      block = its;
      lines.add(text);
    }
    if (lines.isNotEmpty) paragraphs.add(paragraph());
    if (paragraphs.isEmpty) return null;
    return SelectedContent(plainText: paragraphs.join('\n\n'));
  }
}
