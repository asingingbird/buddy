import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';

/// Every Settings path the catalogs name (“Settings → Web access”, “设置 →
/// 通用”), in either language, whatever the app's: a notice keeps the
/// language it was raised in.
final RegExp _paths = () {
  final pages = <String>{};
  final roots = <String>{};
  for (final locale in AppLocalizations.supportedLocales) {
    final l = lookupAppLocalizations(locale);
    roots.add(l.settingsTitle);
    pages.addAll([
      l.generalTitle,
      l.settingsNotifications,
      l.settingsProviders,
      l.settingsVoice,
      l.agentsTitle,
      l.agentsTabSkills,
      l.mcpSettingsTitle,
      l.settingsWebSearch,
      // The proxy's page (owner, 2026-11-27, XC-71.1 A).
      l.settingsNetwork,
      l.settingsNavBar,
      l.settingsBackup,
      l.settingsAbout,
    ]);
  }
  // Longest first, so “Providers & models” wins over a shorter page name.
  String any(Iterable<String> names) =>
      (names.toList()..sort((a, b) => b.length.compareTo(a.length)))
          .map(RegExp.escape)
          .join('|');
  // A deeper step (“Settings → General → Font”) is one word on.
  return RegExp(
    '(?:${any(roots)}) → (?:${any(pages)})'
    '(?: → [^\\s.,;:!?“”"()（）。，、；：！？]+)*',
  );
}();

/// The Settings paths in [text], in order.
List<TextRange> settingsPathRanges(String text) => [
  for (final m in _paths.allMatches(text))
    TextRange(start: m.start, end: m.end),
];

/// Opening quotes and brackets, in English and Chinese.
final _opening = RegExp('[“‘"\'(\\[（【「『《〈]');

/// Closing quotes and brackets, and the punctuation that ends a clause.
final _closing = RegExp('[”’"\')\\]）】」』》〉。，、；：！？.,;:!?]');

/// Han, kana and the CJK compatibility ideographs.
final _cjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff]');

/// A line of one English word (and its comma or stop), not the first.
final _loneWord = RegExp(r'^\s*[A-Za-z]+[,.;:]?\s*$');

/// A space, or a joiner a path fitted before left.
final _blank = RegExp(r'[\s\u200b\u2060]');

/// What ends a clause: a stop, comma, colon or mark before a space, or
/// their Chinese forms.
final _clauseEnd = RegExp(r'[.,;:!?](?=\s)|[。，、；：！？]');

/// Where the clause holding the word that ends at [end] in [text] starts:
/// past the last [_clauseEnd] before it, or else [floor] (where the text
/// after the path before starts), and its spaces; null when the word is its
/// clause's first.
int? _clauseStart(String text, int end, int floor) {
  var start = floor;
  for (final m in _clauseEnd.allMatches(text.substring(0, end), floor)) {
    start = m.end;
  }
  while (start < end && _blank.hasMatch(text[start])) {
    start++;
  }
  return text.substring(start, end).contains(' ') ? start : null;
}

/// [path] joined: a no-break space for each space and a word joiner
/// (U+2060) between its characters, so no line ends after its arrow or
/// between two Chinese letters (as DESIGN.md joins the history line's dot).
String _joined(String path) => path.runes
    .map((c) => c == 0x20 ? '\u00a0' : String.fromCharCode(c))
    .join('\u2060');

/// Where [path]'s character at [offset] is in [_joined] of it.
int _joinedOffset(String path, int offset) =>
    offset == 0 ? 0 : _joined(path.substring(0, offset)).length + 1;

/// [text] as drawn in lines [width] wide, with every Settings path in it
/// kept whole where it fits (owner, 2026-11-15, REG-263.22 B, and the
/// owner's answer the same day: every path, in the centre and in pop-ups),
/// and [link] too, whatever it says: a remedy phrase such as “Download a
/// free on-device model” moves whole to the next line as a path does
/// (owner, 2026-11-29, REMEDY-ONE-LINE B). A link that is part of a
/// longer path (“设置 → 通用” of “设置 → 通用 → 模型下载”) goes whole with
/// its path and stays only itself: the rest of the path is not linked
/// (found 2026-12-01, where at 320 px the whole path was underlined). Each
/// is drawn as the first of
/// these that keeps its characters on one line:
/// - joined with the quote or bracket that opens it and the closing quotes
///   and punctuation after it, so none of them is left alone at a line's
///   end or start (DESIGN.md §7), a zero-width space (U+200B) outside them
///   letting the line break there (a Chinese quote beside a joiner would
///   otherwise keep the next letter with it);
/// - for a Chinese path, joined alone between zero-width spaces (a quote
///   may then stand at a line's edge, as no line holds both);
/// - as written, breaking at its spaces, never inside a word (large text);
///   an English path that doesn't fit with its stop comes here rather than
///   leave a lone “.”.
///
/// Where moving a path to a new line would leave one English word alone on
/// the line above (“or” between two paths), the word goes down with it (a
/// no-break space between them) where that line holds both; else the words
/// of its clause (from the last stop or comma before it) go down together
/// to a line of their own, no-break spaces between them, where that line
/// holds them and leaves no word alone above it (“Add it in” over
/// “Settings → MCP servers.”, owner, 2026-11-29, XC723-320 C); else the
/// word stays alone, the path whole.
///
/// [span] builds the text to lay out (the link in its own style), with
/// [textScaler], [textDirection] and [locale] as it is drawn; [style] is
/// what [span] draws with (its base and link styles), the part of the
/// cache's key [span] can't give. Returns the drawn text and [link]'s range
/// in it. The joiners are invisible; what is read aloud and copied should be
/// [text] itself.
///
/// Fitted texts are kept (the last [_cacheSize]), so rebuilding a page of
/// notices at the same width lays none of them out again (the check of
/// REG-263.22 B). The cache is keyed on the style, not on the fonts the
/// engine found for it, so it is emptied when the system's fonts change: a
/// font installed while Buddy runs no longer draws a fit made with the
/// fallback that stood in for it (UNC-340).
({String text, TextRange? link}) fitSettingsPaths(
  String text, {
  TextRange? link,
  required double width,
  required InlineSpan Function(String text, TextRange? link) span,
  required Object style,
  required TextScaler textScaler,
  required TextDirection textDirection,
  Locale? locale,
  TextWidthBasis textWidthBasis = TextWidthBasis.parent,
  TextHeightBehavior? textHeightBehavior,
}) {
  if (link == null && !text.contains('→')) return (text: text, link: link);
  final key = (
    text,
    link,
    width,
    style,
    textScaler,
    textDirection,
    locale,
    textWidthBasis,
    textHeightBehavior,
  );
  final kept = _cache.remove(key);
  if (kept != null) return _cache[key] = kept;
  if (!_watchingFonts) {
    PaintingBinding.instance.systemFonts.addListener(_cache.clear);
    _watchingFonts = true;
  }
  final fitted = _fit(
    text,
    link: link,
    width: width,
    span: span,
    textScaler: textScaler,
    textDirection: textDirection,
    locale: locale,
    textWidthBasis: textWidthBasis,
    textHeightBehavior: textHeightBehavior,
  );
  _cache[key] = fitted;
  if (_cache.length > _cacheSize) _cache.remove(_cache.keys.first);
  return fitted;
}

/// How many fitted texts [fitSettingsPaths] keeps, the least recently used
/// going first: a page of notices at two widths, and the pop-up's.
const _cacheSize = 256;

final _cache = <Object, ({String text, TextRange? link})>{};

/// Whether [_cache] is emptied on [PaintingBinding.systemFonts] yet.
var _watchingFonts = false;

({String text, TextRange? link}) _fit(
  String text, {
  TextRange? link,
  required double width,
  required InlineSpan Function(String text, TextRange? link) span,
  required TextScaler textScaler,
  required TextDirection textDirection,
  Locale? locale,
  TextWidthBasis textWidthBasis = TextWidthBasis.parent,
  TextHeightBehavior? textHeightBehavior,
}) {
  final paths = settingsPathRanges(text);
  // The link is fitted as a path is, whether it names one or not; one
  // inside a longer path goes with it ([inPath] below).
  if (link != null &&
      !paths.any((p) => p.start == link.start && p.end == link.end)) {
    paths
      ..add(link)
      ..sort((a, b) => a.start.compareTo(b.start));
  }
  if (paths.isEmpty || !width.isFinite) return (text: text, link: link);

  // Most often the text as written already keeps each path with its quotes
  // and stop on one line: one layout, and nothing to change.
  final plain = TextPainter(
    text: span(text, link),
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
    textWidthBasis: textWidthBasis,
    textHeightBehavior: textHeightBehavior,
  )..layout(maxWidth: width);
  int lineOf(int offset) =>
      plain.getLineBoundary(TextPosition(offset: offset)).start;
  final asWritten = paths.every((path) {
    var start = path.start;
    var end = path.end;
    if (start > 0 && _opening.hasMatch(text[start - 1])) start--;
    while (end < text.length && _closing.hasMatch(text[end])) {
      end++;
    }
    return lineOf(start) == lineOf(end - 1);
  });
  plain.dispose();
  if (asWritten) return (text: text, link: link);

  var out = text;
  var outLink = link;

  /// Whether [drawn]'s characters from [start] to [end] share a line
  /// ([_Fit.whole]), and if so whether the line above, when it starts at or
  /// after [floor] (past the path before), is one English word that moving
  /// them down left alone (“or” between two paths).
  _Fit oneLine(
    String drawn,
    TextRange? drawnLink,
    int start,
    int end, {
    int floor = 0,
  }) {
    if (!width.isFinite) return _Fit.whole;
    final painter = TextPainter(
      text: span(drawn, drawnLink),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
    )..layout(maxWidth: width);
    final first = painter.getLineBoundary(TextPosition(offset: start));
    final last = painter.getLineBoundary(TextPosition(offset: end - 1));
    var fit = first.start == last.start ? _Fit.whole : _Fit.split;
    if (fit == _Fit.whole && first.start > 0) {
      final above = painter.getLineBoundary(
        TextPosition(offset: first.start - 1),
      );
      if (above.start > 0 &&
          above.start >= floor &&
          _loneWord.hasMatch(
            drawn
                .substring(above.start, first.start)
                .replaceAll(RegExp('[\u200b\u2060]'), ''),
          )) {
        fit = _Fit.lonely;
      }
    }
    painter.dispose();
    return fit;
  }

  // Where each path is in [out]: its offset grows by what the paths before
  // it added.
  var shift = 0;
  var lastEnd = -1;
  // Where the text after the last path fitted starts, in [out].
  var floor = 0;
  for (final path in paths) {
    if (path.start < lastEnd) continue; // inside one already fitted
    lastEnd = path.end;
    final s = path.start + shift;
    final e = path.end + shift;
    final written = out.substring(s, e);
    final joined = _joined(written);
    final isLink =
        outLink != null && link!.start == path.start && link.end == path.end;
    // The link is part of this longer path: its characters in [joined].
    final inPath =
        outLink != null &&
        !isLink &&
        link!.start >= path.start &&
        link.end <= path.end;
    final open = s > 0 && _opening.hasMatch(out[s - 1]);
    var close = 0;
    while (e + close < out.length && _closing.hasMatch(out[e + close])) {
      close++;
    }

    /// [out] with [s, e) replaced, the link moved to match; null when the
    /// form leaves the path's characters split across lines.
    ({String text, TextRange? link})? attempt(
      int from,
      int to,
      String replacement,
      int pathAt,
      int checkFrom,
      int checkTo,
    ) {
      final drawn = out.replaceRange(from, to, replacement);
      final delta = replacement.length - (to - from);
      TextRange? drawnLink = outLink;
      if (outLink != null) {
        if (isLink) {
          drawnLink = TextRange(start: pathAt, end: pathAt + joined.length);
        } else if (inPath) {
          final at = pathAt + _joinedOffset(written, link.start - path.start);
          drawnLink = TextRange(
            start: at,
            end: at + _joined(link.textInside(text)).length,
          );
        } else if (outLink.start >= to) {
          drawnLink = TextRange(
            start: outLink.start + delta,
            end: outLink.end + delta,
          );
        } else if (outLink.end >= to) {
          drawnLink = TextRange(start: outLink.start, end: outLink.end + delta);
        }
      }
      final fit = oneLine(drawn, drawnLink, checkFrom, checkTo, floor: floor);
      if (fit == _Fit.whole) return (text: drawn, link: drawnLink);
      if (fit == _Fit.split) return null;
      // A word left alone above goes down with the path, a no-break space
      // for the space between them, where the line holds both; else the
      // words of its clause go down together to a line of their own, where
      // it holds them and no word is left alone above them (owner,
      // 2026-11-29, XC723-320 C); else the word stays alone and the path
      // whole (a whole path matters more).
      if (from > 0 && drawn[from - 1] == ' ') {
        final tied = drawn.replaceRange(from - 1, from, '\u00a0');
        final again = oneLine(
          tied,
          drawnLink,
          checkFrom,
          checkTo,
          floor: floor,
        );
        if (again == _Fit.whole) {
          return (text: tied, link: drawnLink);
        }
        final word = from - 1;
        if (_clauseStart(drawn, word, floor) case final clause?) {
          // The same length: every range found so far still holds.
          final kept = drawn.replaceRange(
            clause,
            word,
            drawn.substring(clause, word).replaceAll(' ', '\u00a0'),
          );
          if (oneLine(kept, drawnLink, checkFrom, checkTo, floor: floor) ==
                  _Fit.whole &&
              oneLine(kept, drawnLink, clause, word, floor: floor) ==
                  _Fit.whole) {
            return (text: kept, link: drawnLink);
          }
        }
      }
      return (text: drawn, link: drawnLink);
    }

    ({String text, TextRange? link})? fitted;
    if (open || close > 0) {
      final from = open ? s - 1 : s;
      final to = e + close;
      final head = open ? '\u200b${out[s - 1]}\u2060' : '';
      final tail = close > 0
          ? '\u2060${out.substring(e, e + close)}'
                '${to < out.length ? '\u200b' : ''}'
          : '';
      final pathAt = from + head.length;
      fitted = attempt(
        from,
        to,
        '$head$joined$tail',
        pathAt,
        open ? pathAt - 2 : pathAt,
        pathAt + joined.length + (close > 0 ? 1 + close : 0),
      );
      if (fitted == null && _cjk.hasMatch(written)) {
        final at = s + 1;
        fitted = attempt(
          s,
          e,
          '\u200b$joined\u200b',
          at,
          at,
          at + joined.length,
        );
      }
    } else {
      fitted = attempt(s, e, joined, s, s, s + joined.length);
    }
    if (fitted != null) {
      shift += fitted.text.length - out.length;
      out = fitted.text;
      outLink = fitted.link;
    }
    // A path left as written keeps its place; either way the next path's
    // lone-word check starts after this one.
    floor = path.end + shift;
  }
  return (text: out, link: outLink);
}

/// How a form of a path lays out.
enum _Fit {
  /// On one line.
  whole,

  /// Across lines.
  split,

  /// On one line, leaving one word alone on the line above.
  lonely,
}

/// [text], a screen's own sentence, with its Settings paths kept whole where
/// they fit a line ([fitSettingsPaths]), as pop-ups and Settings ›
/// Notifications keep them (owner, 2026-11-16, UNC-341 A): Call's Voice
/// tab, the voice list with no imported voices, the empty Skills sheet, Chat
/// with no provider and Draw with no model. A sentence whose paths fit as
/// written is drawn as written. A screen reader and a finder read [text]
/// itself, without the joiners.
class SettingsPathText extends StatefulWidget {
  const SettingsPathText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.phrase,
  });

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;

  /// One more phrase of [text] kept whole where it fits a line, as its
  /// paths are, whatever it says: a model's name, which a line would
  /// otherwise break at its hyphen ("gpt-" / "image-2").
  final TextRange? phrase;

  @override
  State<SettingsPathText> createState() => _SettingsPathTextState();
}

class _SettingsPathTextState extends State<SettingsPathText> {
  @override
  void initState() {
    super.initState();
    // A font installed while Buddy runs changes what fits a line: the paths
    // are fitted again, as [LinkedText] fits them (UNC-340).
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final phrase = widget.phrase;
    if (!text.contains('→') && phrase == null) {
      return Text(text, style: widget.style, textAlign: widget.textAlign);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final inherited = DefaultTextStyle.of(context);
        var base = inherited.style.merge(widget.style);
        if (MediaQuery.boldTextOf(context)) {
          base = base.merge(const TextStyle(fontWeight: FontWeight.bold));
        }
        final fitted = fitSettingsPaths(
          text,
          link: phrase,
          width: constraints.maxWidth,
          style: base,
          span: (drawn, _) => TextSpan(text: drawn, style: base),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
          textWidthBasis: inherited.textWidthBasis,
          textHeightBehavior: inherited.textHeightBehavior,
        ).text;
        // The plain sentence is the span's label, so it is what a screen
        // reader says and what a finder matches, as in the pop-up.
        return Text.rich(
          TextSpan(text: fitted, semanticsLabel: fitted == text ? null : text),
          style: widget.style,
          textAlign: widget.textAlign,
        );
      },
    );
  }
}
