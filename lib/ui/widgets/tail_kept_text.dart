import 'package:flutter/widgets.dart';

/// "[lead][separator][tail]" in at most [maxLines] lines, [tail] never cut.
///
/// When the whole fits it is a plain [Text]. When it doesn't, [lead] is cut
/// at a whole character and ends "…" so that "lead… · tail" fits, measured at
/// the row's width, text style and text scale: a skill's long description
/// never hides the token count or "Used by" after it (owner, 2026-11-15).
/// When less than [lead]'s first word would be left ("R… · 1 skill"), [tail]
/// is drawn alone, in as many lines as it takes, or, with [leadFirst], under
/// [lead]'s first words.
/// The dot ends the lead's line and never opens one, as HistoryDetailLine.
///
/// The cut is measured once per text, width, style and text scale and kept
/// across rebuilds, so a list rebuilding its rows (a switch toggled) lays out
/// nothing more than plain [Text]s would.
class TailKeptText extends StatefulWidget {
  const TailKeptText({
    super.key,
    required this.lead,
    required this.tail,
    this.separator = '\u00A0· ',
    this.style,
    this.maxLines = 2,
    this.leadFirst = false,
  });

  final String lead;
  final String tail;
  final String separator;
  final TextStyle? style;
  final int maxLines;

  /// Where [tail]'s whole parts would leave [lead] no room, [lead]'s first
  /// words keep the first line, ending "… ·", and [tail] the lines under
  /// it: its first part (an agent's model) beside the rest, drawn smaller,
  /// down to [smallestScale] of its size, to fit there; where even that
  /// doesn't fit, on a line of its own (smaller where wider than the line)
  /// and the rest on a third (owner, 2026-11-18, REG-303.30 C). Settings ›
  /// Agents' rows only.
  final bool leadFirst;

  /// The smallest share of its size [leadFirst] draws the model at, as
  /// History's detail lines are (UNC-187): one wider than its line even
  /// then wraps between its words at that size.
  static const smallestScale = 0.6;

  /// More characters than two lines of a row ever show (about 430 on a
  /// 1280 px window at the smallest text). A longer text is laid out by its
  /// head alone, so a description of megabytes costs what this many do.
  static const maxShown = 1000;

  /// [text]'s first [maxShown] characters, or [text] when it is no longer:
  /// what a row drawing it in a line or two needs to lay out. At most
  /// [maxShown] × 4 UTF-16 units too, ending at a whole character, so
  /// characters each made of thousands of combining marks cost no more
  /// (REG-278).
  static String shownHead(String text) {
    if (text.length <= maxShown) return text;
    const maxUnits = maxShown * 4;
    var count = 0;
    var units = 0;
    for (final c in text.characters) {
      if (count == maxShown || units + c.length > maxUnits) break;
      units += c.length;
      count++;
    }
    return text.substring(0, units);
  }

  @override
  State<TailKeptText> createState() => _TailKeptTextState();
}

/// [TailKeptText.leadFirst]'s lines: [first] (the lead's first words and the
/// dot), then [part] (the model) at [scale] of its size, and [rest] beside
/// it or on the line under it.
typedef _Stacked = ({
  String first,
  String part,
  double scale,
  String rest,
  bool beside,
});

/// Everything the cut depends on.
typedef _Measure = ({
  String lead,
  String tail,
  String separator,
  int maxLines,
  bool leadFirst,
  double width,
  TextStyle style,
  TextScaler scaler,
  TextDirection direction,
  Locale? locale,
  TextWidthBasis widthBasis,
  TextHeightBehavior? heightBehavior,
});

class _TailKeptTextState extends State<TailKeptText> {
  _Measure? _measured;

  /// What [_measured] gave: the text to draw, or null for [TailKeptText.tail]
  /// alone (or [_stacked]), and the tail as drawn at its width.
  String? _drawn;
  String _fittedTail = '';
  _Stacked? _stacked;
  String? _tailSource;
  String _drawnTail = '';

  /// [data] drawn, read by a screen reader as the whole text: the cut is
  /// only what fits the row's lines, as a `Text` cut by its ellipsis is
  /// (REG-265).
  static String _spoken(String text) =>
      text.replaceAll('\u2060', '').replaceAll('\u00a0', ' ');

  Text _text(String data, {String? whole}) {
    final spoken = _spoken(whole ?? data);
    return Text(
      data,
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
      semanticsLabel: spoken == data ? null : spoken,
    );
  }

  @override
  Widget build(BuildContext context) {
    final TailKeptText(:lead, :tail, :separator, :maxLines) = widget;
    // The owner's AGT-47.12 A keeps each model/count/Used by part whole.
    // Joiners affect line breaking only; semantics retains the original text.
    if (tail != _tailSource) {
      _tailSource = tail;
      _drawnTail = tail.split(' · ').map(_glue).join('\u00A0· ');
    }
    final drawnTail = _drawnTail;
    if (tail.isEmpty) return _text(lead);
    // The tail alone is never cut, even when it needs more lines.
    final whole = '$lead$separator$tail';
    Text tailOnly(String drawn) => Text(
      drawn,
      style: widget.style,
      semanticsLabel: _spoken(lead.isEmpty ? tail : whole),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) {
          return lead.isEmpty
              ? tailOnly(drawnTail)
              : _text('$lead$separator$drawnTail', whole: whole);
        }
        final defaults = DefaultTextStyle.of(context);
        var style = defaults.style.merge(widget.style);
        if (MediaQuery.boldTextOf(context)) {
          style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
        }
        final measure = (
          lead: lead,
          tail: tail,
          separator: separator,
          maxLines: maxLines,
          leadFirst: widget.leadFirst,
          width: constraints.maxWidth,
          style: style,
          scaler: MediaQuery.textScalerOf(context),
          direction: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
          widthBasis: defaults.textWidthBasis,
          heightBehavior:
              defaults.textHeightBehavior ??
              DefaultTextHeightBehavior.maybeOf(context),
        );
        if (measure != _measured) {
          _fittedTail = _fit(measure);
          _drawn = lead.isEmpty ? null : _cut(measure, _fittedTail);
          _stacked = _drawn == null && lead.isNotEmpty && widget.leadFirst
              ? _stack(measure)
              : null;
          _measured = measure;
        }
        final drawn = _drawn;
        final stacked = _stacked;
        if (stacked != null) {
          final size = measure.style.fontSize ?? 14;
          return Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '${stacked.first}\n'),
                TextSpan(
                  text: stacked.part,
                  style: TextStyle(fontSize: size * stacked.scale),
                ),
                if (stacked.rest.isNotEmpty)
                  TextSpan(
                    text: '${stacked.beside ? ' ' : '\n'}${stacked.rest}',
                  ),
              ],
            ),
            style: widget.style,
            semanticsLabel: _spoken(whole),
          );
        }
        return drawn == null
            ? tailOnly(_fittedTail)
            : _text(drawn, whole: whole);
      },
    );
  }

  /// [part] joined so that it never breaks inside: word joiners between its
  /// characters, and no-break spaces for its spaces, as the engine still
  /// breaks at an ordinary space where the line ends on it (AGT-47 line
  /// 13). Drawing only: screen readers read the text as it is ([_spoken]).
  static String _glue(String part) =>
      part.characters.map((c) => c == ' ' ? '\u00A0' : c).join('\u2060');

  /// [m]'s tail as drawn at its width: each part joined so that it never
  /// breaks inside where it fits a line with the dot after it (AGT-47.12
  /// A), and a part wider than a line left to wrap between its words, as
  /// it did before, never inside one (REG-303 line 1).
  static String _fit(_Measure m) {
    final parts = m.tail.split(' · ');
    final painter = TextPainter(
      maxLines: 1,
      textDirection: m.direction,
      textScaler: m.scaler,
      locale: m.locale,
      textWidthBasis: m.widthBasis,
      textHeightBehavior: m.heightBehavior,
    );
    try {
      final drawn = <String>[];
      for (final (i, part) in parts.indexed) {
        final glued = _glue(part);
        painter
          ..text = TextSpan(
            text: i < parts.length - 1 ? '$glued\u00A0·' : glued,
            style: m.style,
          )
          ..layout(maxWidth: m.width);
        drawn.add(painter.didExceedMaxLines ? part : glued);
      }
      return drawn.join('\u00A0· ');
    } finally {
      painter.dispose();
    }
  }

  /// The text that fits [m]'s lines with [tail] drawn after the lead, or
  /// null for the tail alone.
  static String? _cut(_Measure m, String tail) {
    final painter = TextPainter(
      maxLines: m.maxLines,
      textDirection: m.direction,
      textScaler: m.scaler,
      locale: m.locale,
      textWidthBasis: m.widthBasis,
      textHeightBehavior: m.heightBehavior,
    );
    bool fits(String data) {
      painter
        ..text = TextSpan(text: data, style: m.style)
        ..layout(maxWidth: m.width);
      return !painter.didExceedMaxLines;
    }

    try {
      // A lead longer than two lines can show is measured by its head and
      // is always cut.
      final head = TailKeptText.shownHead(m.lead);
      final chars = head.characters.toList();
      final long = head.length < m.lead.length;
      if (!long) {
        final whole = '${m.lead}${m.separator}$tail';
        if (fits(whole)) return whole;
      }
      if (chars.isEmpty) return null;
      String cut(int n) =>
          '${chars.take(n).join().trimRight()}…${m.separator}$tail';
      // The most whole characters of the lead that still fit.
      var low = 0;
      var high = chars.length - 1;
      while (low < high) {
        final mid = (low + high + 1) ~/ 2;
        if (fits(cut(mid))) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      // Less than the first word says nothing: the tail alone instead.
      return _keepsFirstWord(painter, m, chars, low) && fits(cut(low))
          ? cut(low)
          : null;
    } finally {
      painter.dispose();
    }
  }

  /// Whether [kept] of [chars] hold the lead's first word: less says
  /// nothing. A Chinese or Japanese word can be a single character to the
  /// engine; one character is still a sliver there, so keep at least two.
  static bool _keepsFirstWord(
    TextPainter painter,
    _Measure m,
    List<String> chars,
    int kept,
  ) {
    painter
      ..text = TextSpan(text: chars.join(), style: m.style)
      ..layout();
    final firstWord = painter
        .getWordBoundary(const TextPosition(offset: 0))
        .end;
    final minimum = _cjk.hasMatch(chars.first) ? 2 : 1;
    return kept >= minimum && chars.take(kept).join().length >= firstWord;
  }

  /// [TailKeptText.leadFirst]'s lines for [m], whose tail alone would
  /// otherwise be drawn: the lead's first words, then the tail's first part
  /// beside the rest or on a line of its own. Null where not even the
  /// lead's first word fits a line with "… ·".
  static _Stacked? _stack(_Measure m) {
    final painter = TextPainter(
      maxLines: 1,
      textDirection: m.direction,
      textScaler: m.scaler,
      locale: m.locale,
      textWidthBasis: m.widthBasis,
      textHeightBehavior: m.heightBehavior,
    );
    bool fits(InlineSpan span) {
      painter
        ..text = span
        ..layout(maxWidth: m.width);
      return !painter.didExceedMaxLines;
    }

    TextSpan plain(String text) => TextSpan(text: text, style: m.style);
    try {
      // The dot ends the lead's line.
      final dot = m.separator.trimRight();
      final head = TailKeptText.shownHead(m.lead);
      final chars = head.characters.toList();
      if (chars.isEmpty) return null;
      final String first;
      if (head.length == m.lead.length && fits(plain('${m.lead}$dot'))) {
        first = '${m.lead}$dot';
      } else {
        String cut(int n) => '${chars.take(n).join().trimRight()}…$dot';
        var low = 0;
        var high = chars.length - 1;
        while (low < high) {
          final mid = (low + high + 1) ~/ 2;
          if (fits(plain(cut(mid)))) {
            low = mid;
          } else {
            high = mid - 1;
          }
        }
        if (!_keepsFirstWord(painter, m, chars, low) ||
            !fits(plain(cut(low)))) {
          return null;
        }
        first = cut(low);
      }
      // Each part whole where it fits a line with the dot after it, as
      // [_fit] keeps it.
      final parts = m.tail.split(' · ');
      String kept(String part, {required bool dotted}) {
        final glued = _glue(part);
        return fits(plain(dotted ? '$glued$dot' : glued)) ? glued : part;
      }

      final rest = [
        for (final (i, part) in parts.indexed.skip(1))
          kept(part, dotted: i < parts.length - 1),
      ].join('\u00A0· ');
      final model = rest.isEmpty ? parts.first : '${parts.first}$dot';
      final glued = '${_glue(parts.first)}${rest.isEmpty ? '' : dot}';
      final size = m.style.fontSize ?? 14;
      // The largest share of its size, down to [smallestScale], at which
      // the model and [after] fit one line; null where none does.
      double? scale({String after = ''}) {
        TextSpan line(double scale) => TextSpan(
          style: m.style,
          children: [
            TextSpan(
              text: glued,
              style: TextStyle(fontSize: size * scale),
            ),
            if (after.isNotEmpty) TextSpan(text: after),
          ],
        );
        if (fits(line(1))) return 1;
        if (!fits(line(TailKeptText.smallestScale))) return null;
        var low = TailKeptText.smallestScale;
        var high = 1.0;
        for (var i = 0; i < 10; i++) {
          final mid = (low + high) / 2;
          if (fits(line(mid))) {
            low = mid;
          } else {
            high = mid;
          }
        }
        return low;
      }

      if (rest.isNotEmpty) {
        final beside = scale(after: ' $rest');
        if (beside != null) {
          return (
            first: first,
            part: glued,
            scale: beside,
            rest: rest,
            beside: true,
          );
        }
      }
      final alone = scale();
      return (
        first: first,
        // Wider than its line even at the smallest scale: between its words.
        part: alone == null ? model : glued,
        scale: alone ?? TailKeptText.smallestScale,
        rest: rest,
        beside: false,
      );
    } finally {
      painter.dispose();
    }
  }

  /// Han, kana and Hangul: scripts written without spaces between words.
  static final _cjk = RegExp(
    r'[\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uAC00-\uD7AF]',
  );
}
