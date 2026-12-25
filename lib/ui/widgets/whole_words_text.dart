import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A [Text] that never breaks inside a word (DESIGN.md §7).
///
/// It wraps between words as a [Text] does. When its longest word is wider
/// than the room on its own (a small phone at large OS text), the text is
/// drawn smaller, at the size at which that word just fits, rather than split
/// across two lines: “Museum visit” reads “Museum” / “visit”, never “Muse” /
/// “um visit”. A text whose words all fit is a plain [Text], so the default
/// text size changes nothing, and Chinese, which may break between any two
/// characters, never shrinks.
///
/// Laid out at its longest word's width and scaled to the room, which wraps
/// the same lines as laying it out smaller in a font scaled the same way. It
/// answers intrinsic measures, so a [SegmentedButton] segment can hold it.
class WholeWordsText extends StatelessWidget {
  const WholeWordsText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.softWrap,
    this.maxLines,
    this.overflow,
  });

  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final bool? softWrap;
  final int? maxLines;
  final TextOverflow? overflow;

  /// The width of [data]'s longest word as a [WholeWordsText] with [style]
  /// draws it in [context]: in less room it is drawn smaller (CALL-33).
  static double longestWord(
    BuildContext context,
    String data, {
    TextStyle? style,
  }) {
    final painter = _painter(context, data, style);
    final longest = _longestWordOf(
      painter.text!,
      textDirection: painter.textDirection!,
      textScaler: painter.textScaler,
      locale: painter.locale,
      textWidthBasis: painter.textWidthBasis,
      textHeightBehavior: painter.textHeightBehavior,
    );
    painter.dispose();
    return longest;
  }

  /// How many lines [data] takes in [width] as a [WholeWordsText] with
  /// [style] draws it in [context]: what a box sized ahead of its text, such
  /// as a grid's fixed row, must make room for.
  static int lineCount(
    BuildContext context,
    String data, {
    TextStyle? style,
    required double width,
  }) {
    final painter = _painter(context, data, style)..layout();
    if (painter.maxIntrinsicWidth > width) {
      final longest = _longestWordOf(
        painter.text!,
        textDirection: painter.textDirection!,
        textScaler: painter.textScaler,
        locale: painter.locale,
        textWidthBasis: painter.textWidthBasis,
        textHeightBehavior: painter.textHeightBehavior,
      );
      painter.layout(maxWidth: longest > width ? longest : width);
    }
    final lines = painter.computeLineMetrics().length;
    painter.dispose();
    return lines;
  }

  /// A painter for [data] in [style] as a [Text] in [context] lays it out.
  static TextPainter _painter(
    BuildContext context,
    String data,
    TextStyle? style,
  ) {
    final defaults = DefaultTextStyle.of(context);
    var resolved = defaults.style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return TextPainter(
      text: TextSpan(text: data, style: resolved),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    );
  }

  @override
  Widget build(BuildContext context) => _FitLongestWord(
    child: Text(
      data,
      style: style,
      textAlign: textAlign,
      softWrap: softWrap,
      maxLines: maxLines,
      overflow: overflow,
    ),
  );
}

/// A [WholeWordsText] of more than one style, as [Text.rich] draws it: one
/// label whose longest word, in whichever of its styles, decides the size
/// the whole label is drawn at when it is wider than the room (Call's voice
/// name and its grey note, CALL-59.1).
class WholeWordsRichText extends StatelessWidget {
  const WholeWordsRichText(this.textSpan, {super.key});

  final InlineSpan textSpan;

  @override
  Widget build(BuildContext context) =>
      _FitLongestWord(child: Text.rich(textSpan));
}

/// The width of [text]'s longest word: the narrowest it can be laid out
/// without breaking inside one.
///
/// Measured with a space after the text. For a text without a space the
/// engine gives the whole text as its narrowest width, whatever it holds:
/// all of 周末去博物馆参观, though Chinese may break between any two
/// characters, and all of “Auto-detect”, though it may break after the
/// hyphen. With a space it gives the widest part between two break
/// opportunities, and a space at the end of a line takes no room.
double _longestWordOf(
  InlineSpan text, {
  required TextDirection textDirection,
  TextAlign textAlign = TextAlign.start,
  TextScaler textScaler = TextScaler.noScaling,
  Locale? locale,
  StrutStyle? strutStyle,
  TextWidthBasis textWidthBasis = TextWidthBasis.parent,
  TextHeightBehavior? textHeightBehavior,
}) {
  final painter = TextPainter(
    text: TextSpan(
      style: text.style,
      children: [
        text,
        const TextSpan(text: ' '),
      ],
    ),
    textAlign: textAlign,
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
    strutStyle: strutStyle,
    textWidthBasis: textWidthBasis,
    textHeightBehavior: textHeightBehavior,
  )..layout();
  final longest = painter.minIntrinsicWidth;
  painter.dispose();
  return longest;
}

class _FitLongestWord extends SingleChildRenderObjectWidget {
  const _FitLongestWord({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFitLongestWord();
}

/// Lays its text out at least as wide as its longest word and scales it down
/// to the room when that is narrower.
class _RenderFitLongestWord extends RenderProxyBox {
  double _scale = 1;

  /// [_longest]'s measure, until the text or its style changes.
  double? _longestWord;

  @override
  void markNeedsLayout() {
    _longestWord = null;
    super.markNeedsLayout();
  }

  /// The width of the text's longest word ([_longestWordOf]).
  double get _longest {
    if (_longestWord case final longest?) return longest;
    final text = child! as RenderParagraph;
    return _longestWord = _longestWordOf(
      text.text,
      textAlign: text.textAlign,
      textDirection: text.textDirection,
      textScaler: text.textScaler,
      locale: text.locale,
      strutStyle: text.strutStyle,
      textWidthBasis: text.textWidthBasis,
      textHeightBehavior: text.textHeightBehavior,
    );
  }

  /// The width the text is laid out at in [maxWidth], and the scale it is
  /// drawn at there.
  ({double width, double scale}) _fitIn(double maxWidth) {
    // Unbounded, or on one line: no word can break.
    if (!maxWidth.isFinite ||
        child!.getMaxIntrinsicWidth(double.infinity) <= maxWidth) {
      return (width: maxWidth, scale: 1);
    }
    final longest = _longest;
    return longest <= maxWidth
        ? (width: maxWidth, scale: 1)
        : (width: longest, scale: maxWidth / longest);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    if (child == null) return 0;
    final fit = _fitIn(width);
    return child!.getMinIntrinsicHeight(fit.width) * fit.scale;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    if (child == null) return 0;
    final fit = _fitIn(width);
    return child!.getMaxIntrinsicHeight(fit.width) * fit.scale;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    if (child == null) return constraints.smallest;
    final fit = _fitIn(constraints.maxWidth);
    if (fit.scale == 1) return child!.getDryLayout(constraints);
    return constraints.constrain(
      child!.getDryLayout(BoxConstraints(maxWidth: fit.width)) * fit.scale,
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (child == null) return null;
    final fit = _fitIn(constraints.maxWidth);
    if (fit.scale == 1) return child!.getDryBaseline(constraints, baseline);
    final childBaseline = child!.getDryBaseline(
      BoxConstraints(maxWidth: fit.width),
      baseline,
    );
    return childBaseline == null ? null : childBaseline * fit.scale;
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final fit = _fitIn(constraints.maxWidth);
    _scale = fit.scale;
    if (_scale == 1) {
      child.layout(constraints, parentUsesSize: true);
      size = child.size;
      return;
    }
    child.layout(BoxConstraints(maxWidth: fit.width), parentUsesSize: true);
    size = constraints.constrain(child.size * _scale);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final distance = super.computeDistanceToActualBaseline(baseline);
    return distance == null ? null : distance * _scale;
  }

  Matrix4 get _transform => Matrix4.diagonal3Values(_scale, _scale, 1);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    if (_scale == 1) {
      layer = null;
      context.paintChild(child!, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      (context, offset) => context.paintChild(child!, offset),
      oldLayer: layer is TransformLayer ? layer! as TransformLayer : null,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (child == null) return false;
    return result.addWithPaintTransform(
      transform: _transform,
      position: position,
      hitTest: (result, position) => child!.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(_transform);
  }
}
