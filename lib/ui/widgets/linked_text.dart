import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_paths.dart';

/// [text] with one tappable phrase, [link], drawn in [linkStyle] and
/// underlined; the rest is plain text. Under a [SelectionArea] the whole text
/// selects as any [Text] does, and a tap on the phrase runs [onLinkTap].
/// Tab reaches the phrase too: it draws a focus ring, and Enter or Space
/// runs [onLinkTap]; a screen reader reads it as a link named
/// [linkSemanticsLabel] (the centre's check, 2026-11-14), and its double-tap
/// runs [onLinkTap].
///
/// The phrase is kept whole on one line where it fits, moving whole to the
/// next line where it would otherwise wrap, as a Settings path does
/// ([fitSettingsPaths]; owner, 2026-11-29, REMEDY-ONE-LINE B): only a
/// phrase longer than a line, at a very large text size, still wraps.
///
/// The screen reader's stops are drawn here, not by the paragraph: the words
/// before the phrase, the phrase, the words after. A paragraph gives a
/// phrase that wraps one box around all its lines, whose centre falls on
/// the plain words between them, and Android, where it activates a node by
/// a touch, touches that centre; so the phrase's stop is its own line, or
/// its widest where it still wraps (device check 466, 2026-11-28: with
/// TalkBack, "Download a free / on-device model" in the centre opened
/// nothing).
///
/// The underline is painted here, not with [TextDecoration]: the engine draws
/// a decoration at each font's own underline position, and a phrase like
/// “Settings → Voice & speech” draws its arrow in a fallback font (Roboto has
/// no →; Noto Sans CJK SC draws it, 0.125 em below the baseline against
/// Roboto's 0.073 em), so the line stepped down under the arrow. Here each
/// line of the phrase gets one stroke at one height below that line's
/// baseline, whichever fonts its glyphs come from (owner, 2026-11-13, NOTIF-2
/// A, change 2): Roboto's height, or for a phrase with Chinese or Japanese
/// in it one below the ideographs' lowest strokes.
class LinkedText extends StatefulWidget {
  const LinkedText(
    this.text, {
    super.key,
    this.link,
    this.onLinkTap,
    this.linkSemanticsLabel,
    this.style,
    this.linkStyle,
  });

  final String text;

  /// The phrase's range in [text]; null or empty draws [text] plain.
  final TextRange? link;
  final VoidCallback? onLinkTap;

  /// What a screen reader reads for the phrase, e.g. naming the page it
  /// opens; null reads the phrase.
  final String? linkSemanticsLabel;
  final TextStyle? style;

  /// Merged over [style] for the phrase; its colour draws the underline.
  final TextStyle? linkStyle;

  /// How far below the baseline the underline's centre sits, in ems of the
  /// phrase's drawn size: Roboto's own (150 of 2048 units, centred there as
  /// the engine draws it), so a Latin phrase looks as a decorated one did.
  static const double underlineOffset = 150 / 2048;

  /// The same for a phrase with Chinese or Japanese in it: Noto Sans CJK SC's
  /// ideographs reach 0.146 em below the baseline (设, 搜, 模, 用; 置 and 型
  /// 0.093 em), into Roboto's line, so the line's top sits at 0.18 em,
  /// clear of them.
  static const double cjkUnderlineOffset = 0.18 + underlineThickness / 2;

  /// The underline's thickness in ems: Roboto's own (100 of 2048 units).
  static const double underlineThickness = 100 / 2048;

  /// The size [text] takes as a [LinkedText] with these [link], [style] and
  /// [linkStyle] in [context], at most [maxWidth] wide, its number of lines
  /// and whether [link] is on one of them: its lines as drawn, the phrase
  /// and every path kept whole included, for a layout that counts a
  /// message's height before laying it out (Call's error, UNC-172).
  static ({Size size, int lines, bool linkOnOneLine}) measure(
    BuildContext context,
    String text, {
    TextRange? link,
    TextStyle? style,
    TextStyle? linkStyle,
    double maxWidth = double.infinity,
  }) {
    var base = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      base = base.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final defaults = DefaultTextStyle.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    InlineSpan span(String drawn, TextRange? at) => at == null
        ? TextSpan(text: drawn, style: base)
        : TextSpan(
            style: base,
            children: [
              TextSpan(text: at.textBefore(drawn)),
              TextSpan(text: at.textInside(drawn), style: linkStyle),
              TextSpan(text: at.textAfter(drawn)),
            ],
          );
    final linked = _drawsLink(text, link);
    final drawn = !linked
        ? (text: text, link: null)
        : fitSettingsPaths(
            text,
            link: link,
            width: maxWidth,
            style: (base, linkStyle),
            span: span,
            textScaler: textScaler,
            textDirection: textDirection,
            locale: locale,
            textWidthBasis: defaults.textWidthBasis,
            textHeightBehavior: defaults.textHeightBehavior,
          );
    final painter = TextPainter(
      text: span(drawn.text, drawn.link),
      textAlign: defaults.textAlign ?? TextAlign.start,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior: defaults.textHeightBehavior,
    )..layout(maxWidth: maxWidth);
    final at = drawn.link;
    final measured = (
      size: painter.size,
      lines: painter.computeLineMetrics().length,
      linkOnOneLine:
          at == null ||
          painter.getLineBoundary(TextPosition(offset: at.start)).start ==
              painter.getLineBoundary(TextPosition(offset: at.end - 1)).start,
    );
    painter.dispose();
    return measured;
  }

  /// Whether [link] is a phrase of [text] to draw as one.
  static bool _drawsLink(String text, TextRange? link) =>
      link != null &&
      link.isValid &&
      !link.isCollapsed &&
      link.end <= text.length;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

/// Han, kana and the CJK compatibility ideographs.
final _cjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff]');

class _LinkedTextState extends State<LinkedText> {
  final _tap = TapGestureRecognizer();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    // A font installed while Buddy runs changes what fits a line: the paths
    // are fitted again ([fitSettingsPaths] empties its cache then too), as
    // a paragraph is laid out again (UNC-340).
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    _tap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final link = widget.link;
    if (link == null || !LinkedText._drawsLink(text, link)) {
      return Text(text, style: widget.style);
    }
    _tap.onTap = widget.onLinkTap;
    // The phrase and every Settings path in the message kept whole where
    // each fits a line ([fitSettingsPaths]; REMEDY-ONE-LINE B).
    return LayoutBuilder(
      builder: (context, constraints) {
        var base = DefaultTextStyle.of(context).style.merge(widget.style);
        if (MediaQuery.boldTextOf(context)) {
          base = base.merge(const TextStyle(fontWeight: FontWeight.bold));
        }
        final fitted = fitSettingsPaths(
          text,
          link: link,
          width: constraints.maxWidth,
          style: (base, widget.linkStyle),
          span: (drawn, at) => TextSpan(
            style: base,
            children: [
              TextSpan(text: at!.textBefore(drawn)),
              TextSpan(text: at.textInside(drawn), style: widget.linkStyle),
              TextSpan(text: at.textAfter(drawn)),
            ],
          ),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
          textWidthBasis: DefaultTextStyle.of(context).textWidthBasis,
          textHeightBehavior: DefaultTextStyle.of(context).textHeightBehavior,
        );
        final at = fitted.link!;
        return _draw(context, (
          before: at.textBefore(fitted.text),
          phrase: at.textInside(fitted.text),
          after: at.textAfter(fitted.text),
        ));
      },
    );
  }

  Widget _draw(BuildContext context, _Drawn drawn) {
    final text = widget.text;
    final link = widget.link!;
    final (:before, :phrase, :after) = drawn;
    final spoken = link.textInside(text);
    final range = TextRange(
      start: before.length,
      end: before.length + phrase.length,
    );
    final resolved = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style).merge(widget.linkStyle);
    final onTap = widget.onLinkTap;
    return FocusableActionDetector(
      enabled: onTap != null,
      // The phrase's stop is [_PhraseUnderline]'s; the focus is for the
      // keyboard.
      includeFocusSemantics: false,
      mouseCursor: MouseCursor.defer,
      onShowFocusHighlight: (show) => setState(() => _focused = show),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) => onTap?.call(),
        ),
      },
      child: _PhraseUnderline(
        range: range,
        color: resolved.color ?? Theme.of(context).colorScheme.onSurface,
        fontSize: resolved.fontSize ?? 14,
        offset: _cjk.hasMatch(spoken)
            ? LinkedText.cjkUnderlineOffset
            : LinkedText.underlineOffset,
        focusColor: _focused ? Theme.of(context).colorScheme.primary : null,
        // Read as written: the joiners around and inside paths aren't read.
        spoken: (
          before: link.textBefore(text),
          phrase: widget.linkSemanticsLabel ?? spoken,
          after: link.textAfter(text),
        ),
        onTap: onTap,
        child: ExcludeSemantics(
          child: Text.rich(
            TextSpan(
              children: [
                if (before.isNotEmpty) TextSpan(text: before),
                TextSpan(
                  text: phrase,
                  style: widget.linkStyle,
                  recognizer: _tap,
                  mouseCursor: SystemMouseCursors.click,
                ),
                if (after.isNotEmpty) TextSpan(text: after),
              ],
            ),
            style: widget.style,
          ),
        ),
      ),
    );
  }
}

/// The text before a link, the link and the text after it, as drawn.
typedef _Drawn = ({String before, String phrase, String after});

/// What a screen reader reads for the text before a link, the link and the
/// text after it.
typedef _Spoken = ({String before, String phrase, String after});

/// One line of a link: its box (words and stroke), its stroke, its words.
typedef _Line = ({Rect box, Rect stroke, Rect words});

/// Paints [range]'s underline, and a focus ring around it while
/// [focusColor] is set, over the one [RenderParagraph] below it, and gives a
/// screen reader its stops: [spoken]'s parts, the phrase a link [onTap] runs.
class _PhraseUnderline extends SingleChildRenderObjectWidget {
  const _PhraseUnderline({
    required this.range,
    required this.color,
    required this.fontSize,
    required this.offset,
    required this.focusColor,
    required this.spoken,
    required this.onTap,
    required super.child,
  });

  final TextRange range;
  final Color color;
  final double fontSize;
  final double offset;
  final Color? focusColor;
  final _Spoken spoken;
  final VoidCallback? onTap;

  @override
  _RenderPhraseUnderline createRenderObject(BuildContext context) =>
      _RenderPhraseUnderline(
        range: range,
        color: color,
        fontSize: fontSize,
        offset: offset,
        focusColor: focusColor,
        spoken: spoken,
        onTap: onTap,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPhraseUnderline renderObject,
  ) {
    renderObject
      ..range = range
      ..color = color
      ..fontSize = fontSize
      ..offset = offset
      ..focusColor = focusColor
      ..spoken = spoken
      ..onTap = onTap;
  }
}

class _RenderPhraseUnderline extends RenderProxyBox {
  _RenderPhraseUnderline({
    required this._range,
    required this._color,
    required this._fontSize,
    required this._offset,
    required this._focusColor,
    required this._spoken,
    required this._onTap,
  });

  TextRange _range;
  set range(TextRange value) {
    if (value == _range) return;
    _range = value;
    _lines = null;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  _Spoken _spoken;
  set spoken(_Spoken value) {
    if (value == _spoken) return;
    _spoken = value;
    markNeedsSemanticsUpdate();
  }

  /// Run by the phrase's stop through [_tapLink], so a new callback on each
  /// build needs no new stop; only whether there is one changes it.
  VoidCallback? _onTap;
  set onTap(VoidCallback? value) {
    final changed = (value == null) != (_onTap == null);
    _onTap = value;
    if (changed) markNeedsSemanticsUpdate();
  }

  void _tapLink() => _onTap?.call();

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  double _fontSize;
  set fontSize(double value) {
    if (value == _fontSize) return;
    _fontSize = value;
    _lines = null;
    markNeedsPaint();
  }

  double _offset;
  set offset(double value) {
    if (value == _offset) return;
    _offset = value;
    _lines = null;
    markNeedsPaint();
  }

  Color? _focusColor;
  set focusColor(Color? value) {
    if (value == _focusColor) return;
    _focusColor = value;
    markNeedsPaint();
  }

  /// Per line of the phrase, in the paragraph's coordinates, its box (its
  /// words and stroke), its stroke and its words' box; cleared by every
  /// layout.
  List<_Line>? _lines;

  @override
  void performLayout() {
    super.performLayout();
    _lines = null;
  }

  RenderParagraph? _paragraph() {
    RenderObject? node = child;
    while (node != null && node is! RenderParagraph) {
      RenderObject? only;
      node.visitChildren((c) => only ??= c);
      node = only;
    }
    return node as RenderParagraph?;
  }

  /// The paragraph's lines, laid out again with its own settings: a
  /// [RenderParagraph] gives each run's box but not each line's baseline.
  /// A space that ends a line of the phrase is left out, as a decoration
  /// leaves it.
  List<_Line> _measure(RenderParagraph paragraph) {
    final painter = TextPainter(
      text: paragraph.text,
      textAlign: paragraph.textAlign,
      textDirection: paragraph.textDirection,
      textScaler: paragraph.textScaler,
      maxLines: paragraph.maxLines,
      ellipsis: paragraph.overflow == TextOverflow.ellipsis ? '\u2026' : null,
      locale: paragraph.locale,
      strutStyle: paragraph.strutStyle,
      textWidthBasis: paragraph.textWidthBasis,
      textHeightBehavior: paragraph.textHeightBehavior,
    );
    final constraints = paragraph.constraints;
    painter.layout(
      minWidth: constraints.minWidth,
      maxWidth:
          paragraph.softWrap || paragraph.overflow == TextOverflow.ellipsis
          ? constraints.maxWidth
          : double.infinity,
    );
    final lines = painter.computeLineMetrics();
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    final size = paragraph.textScaler.scale(_fontSize);
    final offset = size * _offset;
    final thickness = size * LinkedText.underlineThickness;
    final result = <_Line>[];
    var start = _range.start;
    while (start < _range.end) {
      final line = painter.getLineBoundary(TextPosition(offset: start));
      final next = line.end > start ? line.end : start + 1;
      var end = next < _range.end ? next : _range.end;
      while (end > start && text.codeUnitAt(end - 1) == 0x20) {
        end--;
      }
      Rect? span;
      for (final box in painter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      )) {
        span = span?.expandToInclude(box.toRect()) ?? box.toRect();
      }
      if (span != null) {
        final mid = span.center.dy;
        final metrics = lines.firstWhere(
          (l) => mid <= l.baseline + l.descent,
          orElse: () => lines.last,
        );
        final stroke = Rect.fromLTWH(
          span.left,
          metrics.baseline + offset - thickness / 2,
          span.width,
          thickness,
        );
        result.add((
          box: span.expandToInclude(stroke),
          stroke: stroke,
          words: span,
        ));
      }
      start = next;
    }
    painter.dispose();
    return result;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final paragraph = _paragraph();
    if (paragraph == null || !paragraph.hasSize) return;
    final lines = _lines ??= _measure(paragraph);
    final origin =
        offset +
        MatrixUtils.transformPoint(paragraph.getTransformTo(this), Offset.zero);
    final canvas = context.canvas;
    final ink = Paint()..color = _color;
    for (final line in lines) {
      canvas.drawRect(line.stroke.shift(origin), ink);
    }
    if (_focusColor case final focus?) {
      final ring = Paint()
        ..color = focus
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      for (final line in lines) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            line.box.shift(origin).inflate(2),
            const Radius.circular(4),
          ),
          ring,
        );
      }
    }
  }

  /// The stops of the last [assembleSemanticsNode], by part (0 the text
  /// before, 1 the phrase, 2 the text after), so each keeps its id, as a
  /// paragraph keeps its own.
  Map<int, SemanticsNode> _stops = {};

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..explicitChildNodes = true;
  }

  /// The paragraph's stops, as [RenderParagraph] makes them (each part's
  /// boxes, rounded out and 4 px wider, in reading order), but for the
  /// phrase's box: one line of it, its widest where it wraps, so its centre
  /// is on the phrase.
  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    final stops = <int, SemanticsNode>{};
    final paragraph = _paragraph();
    if (paragraph != null && paragraph.hasSize) {
      final toHere = paragraph.getTransformTo(this);
      final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
      final lines = _lines ??= _measure(paragraph);
      Rect? boxOf(int start, int end) {
        if (start >= end) return null;
        Rect? box;
        for (final run in paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        )) {
          box = box?.expandToInclude(run.toRect()) ?? run.toRect();
        }
        return box;
      }

      var ordinal = 0.0;
      for (final (part, label, box) in [
        (0, _spoken.before, boxOf(0, _range.start)),
        (
          1,
          _spoken.phrase,
          lines.isEmpty
              ? null
              : lines
                    .reduce((a, b) => b.words.width > a.words.width ? b : a)
                    .words,
        ),
        (2, _spoken.after, boxOf(_range.end, drawn.length)),
      ]) {
        if (box == null || label.isEmpty) continue;
        final at = MatrixUtils.transformRect(toHere, box);
        final rect = Rect.fromLTRB(
          at.left.floorToDouble() - 4,
          at.top.floorToDouble() - 4,
          at.right.ceilToDouble() + 4,
          at.bottom.ceilToDouble() + 4,
        );
        final stop = _stops[part] ?? _newStop();
        final said = SemanticsConfiguration()
          ..sortKey = OrdinalSortKey(ordinal++)
          ..textDirection = paragraph.textDirection
          ..label = label;
        if (part == 1 && _onTap != null) {
          said
            ..isLink = true
            ..onTap = _tapLink;
        }
        if (node.parentPaintClipRect case final clip?) {
          said.isHidden = clip.intersect(rect).isEmpty && !rect.isEmpty;
        }
        stop
          ..updateWith(config: said)
          ..rect = rect;
        stops[part] = stop;
      }
    }
    _stops = stops;
    node.updateWith(
      config: config,
      childrenInInversePaintOrder: stops.values.toList(),
    );
  }

  SemanticsNode _newStop() {
    late final SemanticsNode stop;
    stop = SemanticsNode(
      showOnScreen: () => showOnScreen(descendant: this, rect: stop.rect),
    );
    return stop;
  }

  @override
  void clearSemantics() {
    super.clearSemantics();
    _stops = {};
  }
}
