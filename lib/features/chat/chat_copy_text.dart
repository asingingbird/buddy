import '../../ui/widgets/app_markdown.dart'
    show
        citationMarkerInLink,
        citationMarkerNumbers,
        citationMarkerPattern,
        citedNumbers,
        markdownLinkLabels;
import '../../ui/widgets/markdown_patch.dart';

/// Text placed on the clipboard for a Chat message.
///
/// `[n]` citation markers are rendered as tappable badges with their sources
/// stored separately on the message. Copying those badge numbers produces
/// prose such as `2026 [1][2][3]` with no source list to make them useful.
/// Remove only citation numbers the message actually owns when supplied; this
/// preserves ordinary bracketed content such as `[draft]` and `[0]`. A marker
/// is read as the reply reads it, the same rule as the shared page's: right
/// after a word too ("October 2025[4]"), never a link's text, and kept whole
/// when a number it names has no source (owner, 2026-11-29, CITE-COPY B and
/// CITE-SHARE-SPACE A). A numbered reference-style link's part ("[1]" with
/// its "[1]: https://…", "[the notes][1]") is the link the reply draws, so
/// it is copied as typed, as an inline link "[1](https://…)" is
/// ([citationMarkerInLink]). No space is left before the punctuation that
/// followed a removed number, ASCII or Chinese, nor, where the space was the
/// number's, before a closing bracket or quote or an ellipsis, or at a
/// line's end (CHAT-32.2).
///
/// Only the gap a removed number leaves is closed: the rest of the text is
/// copied as written, its spaces before punctuation and double spaces too,
/// and code (fenced with backticks or tildes, indented, or inline) is never
/// touched, as the reply draws it (CHAT-56 line 2).
String chatClipboardText(String text, {Set<int>? citationNumbers}) {
  if (citationNumbers != null && citationNumbers.isEmpty) return text;
  final citation = RegExp(citationMarkerPattern);
  // The labels the reply links with, read only once a marker is seen.
  Set<String>? labels;
  bool defined(String label) =>
      (labels ??= markdownLinkLabels(text)).contains(label);
  const punctuation = '[,.;:!?。，；：！？、]';
  // Straight quotes are left out: one may as well open a quotation.
  const closing = '[)\\]}）】〕」』》〉”’…]';
  // Where a number was removed, and where a line of numbers alone was.
  const removed = '\uE000';
  const line = '\uE001';
  const numbers = '$removed(?:[ \t]*$removed)*';
  String cleanProse(String prose) => prose
      .replaceAllMapped(citation, (match) {
        // A reference-style link's part: the link the reply draws.
        if (citationMarkerInLink(match, defined)) return match.group(0)!;
        // The markers the reply badges: a range's every number, so a range
        // holding one the message doesn't own stays, as the reply keeps it
        // as text (owner, 2026-11-28, CHAT-57.10 A). With no sources given
        // (a saved answer keeps none), every marker of numbers from 1 goes.
        final inside = match.group(1)!;
        final named = citationNumbers == null
            ? citationMarkerNumbers(inside, limit: 1000)
            : citedNumbers(inside, citationNumbers);
        if (named == null ||
            named.isEmpty ||
            named.any((number) => number < 1)) {
          return match.group(0)!;
        }
        return removed;
      })
      // Before punctuation or a closer: no space is left.
      .replaceAll(RegExp('[ \t]*$numbers[ \t]*(?=$punctuation|$closing)'), '')
      // A line of numbers alone goes, with its line break.
      .replaceAll(
        RegExp('^[ \t]*$numbers[ \t]*(?:\n|\$)', multiLine: true),
        line,
      )
      // At a line's start, the line's own indent stays.
      .replaceAllMapped(
        RegExp('^([ \t]*)$numbers[ \t]*', multiLine: true),
        (match) => match[1]!,
      )
      // At a line's end: the spaces after it may be a Markdown hard break.
      .replaceAll(RegExp('[ \t]*$numbers(?=[ \t]*\$)', multiLine: true), '')
      // Between words: one space.
      .replaceAll(RegExp('[ \t]+$numbers[ \t]+'), ' ')
      .replaceAll(removed, '')
      // A removed line leaves at most one blank line where it stood.
      .replaceAllMapped(RegExp('\n*(?:$line\n*)+'), (match) {
        final breaks = '\n'.allMatches(match[0]!).length;
        return '\n' * (breaks < 2 ? breaks : 2);
      });

  final out = StringBuffer();
  final prose = StringBuffer();
  // Inline code is set aside while the prose around it is cleaned, so a
  // span is no line's end or start.
  final spans = <String>[];
  final span = RegExp('\uE002(\\d+)\uE003');
  void flushProse() {
    final masked = prose.toString().replaceAllMapped(markdownCodeSpan, (m) {
      spans.add(m[0]!);
      return '\uE002${spans.length - 1}\uE003';
    });
    out.write(
      cleanProse(masked).replaceAllMapped(span, (m) => spans[int.parse(m[1]!)]),
    );
    prose.clear();
    spans.clear();
  }

  for (final line in markdownLines(text)) {
    if (line.code) {
      flushProse();
      out.write(line.text);
    } else {
      prose.write(line.text);
    }
  }
  flushProse();
  return out.toString();
}
