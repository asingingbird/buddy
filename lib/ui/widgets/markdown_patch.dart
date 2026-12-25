/// Preprocessing patches for markdown source before it hits the renderer.
///
/// The `markdown` package follows CommonMark strictly, and a few of its rules
/// produce wrong output for the content Buddy actually renders (LLM replies,
/// often bilingual zh+en). Rather than scatter one-off `replaceAll`s at each
/// call site, every such workaround lives here and is applied once by
/// [AppMarkdown]. Add new patches as small, well-commented, individually-tested
/// steps in [patchMarkdown]. A fault of the parser itself that no patch of the
/// source can avoid is worked around in the syntaxes it parses with
/// ([replyBlockSyntaxes]).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:markdown/markdown.dart' as m;

import '../../core/log.dart';

/// Zero-width space. Inserted next to `**`/`*`/`_` delimiters that sit against
/// CJK text so CommonMark's "flanking delimiter run" rules can open/close the
/// emphasis. It renders as nothing.
const String _zwsp = '\u200B';

/// Applies all markdown render-issue patches to [src], in order. Pure and
/// idempotent-ish (safe to run once per render). Keep each step isolated and
/// commented so the list stays auditable.
///
/// Code is never patched: fenced blocks and inline code spans reach the
/// renderer byte for byte, since what they hold is copied and saved as is.
String patchMarkdown(String src) {
  if (src.isEmpty) return src;
  final out = StringBuffer();
  final prose = StringBuffer();
  void flushProse() {
    out.write(_patchProse(prose.toString()));
    prose.clear();
  }

  // Fenced code blocks are block boundaries that emphasis never crosses, so
  // the prose between them is patched piece by piece and the blocks skipped.
  for (final line in markdownLines(src)) {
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

/// [src]'s lines, each with its line break, in order, and whether it is
/// code: a fenced block's lines (its fences too) or an indented block's (four
/// columns past the content of the list it is in, if any). Every other line
/// is prose, blank ones too. [patchMarkdown] leaves the code alone, and so
/// does Copy's citation cleanup (`chatClipboardText`).
Iterable<({String text, bool code})> markdownLines(String src) sync* {
  String? fence;
  final listIndents = <int>[];
  for (final line in RegExp(r'[^\n]*\n|[^\n]+$').allMatches(src)) {
    final text = line[0]!;
    if (fence == null) {
      final expanded = text.replaceAll('\t', '    ');
      final indent = expanded.length - expanded.trimLeft().length;
      if (text.trim().isNotEmpty) {
        while (listIndents.isNotEmpty && indent < listIndents.last) {
          listIndents.removeLast();
        }
      }
      final codeIndent = (listIndents.isEmpty ? 0 : listIndents.last) + 4;
      if (indent >= codeIndent && text.trim().isNotEmpty) {
        yield (text: text, code: true);
        continue;
      }
      final item = RegExp(r'^( *)(?:[-+*]|\d{1,9}[.)]) +').firstMatch(expanded);
      if (item != null) listIndents.add(item.end);
      final open = _fenceOpen.firstMatch(text);
      if (open == null) {
        yield (text: text, code: false);
        continue;
      }
      fence = open[1];
    } else {
      final close = _fenceClose.firstMatch(text);
      if (close != null &&
          close[1]![0] == fence[0] &&
          close[1]!.length >= fence.length) {
        fence = null;
      }
    }
    yield (text: text, code: true);
  }
}

/// A line opening a fenced code block: three or more backticks or tildes,
/// indented any amount (fences inside list items are indented). A backtick
/// fence's info string may not contain a backtick - `` ```a``` `` on one line
/// is inline code, not a fence.
final RegExp _fenceOpen = RegExp(r'^[ \t]*(`{3,}(?=[^`]*$)|~{3,})');

/// A line that can close a fenced code block: only the fence characters.
final RegExp _fenceClose = RegExp(r'^[ \t]*(`{3,}|~{3,})[ \t]*\r?\n?$');

/// An inline code span: a run of backticks, the code, and a run of the same
/// length.
final RegExp _codeSpan = RegExp(r'(?<!`)(`+)(?!`)[^]*?(?<!`)\1(?!`)');

/// An inline code span in prose ([markdownLines]): a run of backticks, the
/// code, and a run of the same length.
RegExp get markdownCodeSpan => _codeSpan;

/// Code, math, addresses, link destinations and escapes, which emphasis
/// repairs leave alone. An inline formula's content is spelled out a run of
/// backslashes at a time, as Chat's formula pattern (`_LatexSyntax` in
/// app_markdown.dart) spells it, so a "$" with no formula after it is passed
/// at once however many "\\" follow: `(?:\\.|[^$])*?`, as it was, tried
/// every way to split each run before it failed.
final RegExp _protectedSpan = RegExp(
  '${_codeSpan.pattern}|'
  r'(?<!\\)\$\$[^]*?\$\$|(?<!\\)\$(?![\s\d])'
  r'(?:[^$\\]|(?:\\\\)*\\\$|\\(?:\\\\)*(?=\$)|\\(?:\\\\)*(?![\\$])'
  r'|(?:\\\\)+(?!\\)|\\(?:\\\\)*\\\$)*?(?<!\s)\$(?!\d)|'
  r'\\\([^]*?\\\)|\\\[[^]*?\\\]|'
  r'<(?:[A-Za-z][A-Za-z0-9+.-]*:[^<>\s]*|[^<>\s]+@[^<>\s]+)>|'
  r'(?:https?://|mailto:|www\.)[^\s<>*，。！？；、]+|\]\(|'
  r'^[ \t]{0,3}\[[^\]\n]+\]:[^\n]*|\\[*_]+',
  multiLine: true,
);

/// [_protectedSpan], for tests.
@visibleForTesting
RegExp get protectedSpanPattern => _protectedSpan;

/// Stands in for protected code, math, addresses, destinations and escapes.
/// Backticks preserve code-like boundaries without exposing emphasis markers.
final RegExp _codePlaceholder = RegExp('`\uE000(\\d+)\uE001`');

/// Sets aside code, math and addresses before repairing prose emphasis.
String _patchProse(String text) {
  if (text.isEmpty) return text;
  final spans = <String>[];
  String mask(String value) {
    spans.add(value);
    return '`\uE000${spans.length - 1}\uE001`';
  }

  final protected = StringBuffer();
  var at = 0;
  while (at < text.length) {
    final matches = _protectedSpan.allMatches(text, at).iterator;
    if (!matches.moveNext()) break;
    final match = matches.current;
    var end = match.end;
    if (match[0] == '](') {
      var depth = 1;
      for (; end < text.length && text[end] != '\n' && depth > 0; end++) {
        if (text[end] == '\\' &&
            end + 1 < text.length &&
            text[end + 1] != '\n') {
          end++;
        } else if (text[end] == '(') {
          depth++;
        } else if (text[end] == ')') {
          depth--;
        }
      }
    } else if (RegExp(r'^(?:https?://|mailto:|www\.)').hasMatch(match[0]!)) {
      // A parenthesis outside the URL belongs to the surrounding prose.
      var depth = 0;
      for (var pos = match.start; pos < end; pos++) {
        if (text[pos] == '(') depth++;
        if (text[pos] == ')') {
          if (depth == 0) {
            end = pos;
            break;
          }
          depth--;
        }
      }
    }
    protected.write(text.substring(at, match.start));
    protected.write(mask(text.substring(match.start, end)));
    at = end;
  }
  protected.write(text.substring(at));
  final patched = _patchCjkEmphasisFlanking(protected.toString());
  if (spans.isEmpty) return patched;
  return patched.replaceAllMapped(
    _codePlaceholder,
    (m) => spans[int.parse(m[1]!)],
  );
}

/// Repairs the flanking boundaries of an emphasis span whose delimiters sit
/// against non-ASCII text, so CommonMark can open and close it.
///
/// Works on whole SPANS rather than on individual delimiters. The earlier
/// version patched an opening delimiter preceded by CJK and a closing one
/// followed by CJK, which meant every new context needed a new rule — and it
/// still missed `理解为：**“…征途。”**`, where the closing `**` ends the line
/// (nothing follows it) and the character before it is `”` (U+201D, General
/// Punctuation, not in any CJK block). Both delimiters of one span are now
/// considered together, so a span is repaired wherever it sits: mid-sentence,
/// at end of line, or wrapped in curly quotes, guillemets, brackets or emoji.
///
/// Why a zero-width space fixes it: CommonMark decides whether a delimiter run
/// may open or close by looking at the characters on either side, and it
/// classifies only ASCII whitespace and ASCII punctuation. Every other
/// character — CJK, `”`, `》`, emoji — counts as an ordinary letter, so a run
/// wedged between two of them looks intraword and is left as literal
/// asterisks. A ZWSP is Unicode whitespace, restoring a valid boundary while
/// rendering as nothing.
///
/// Pure-ASCII emphasis (`a **b** c`) already flanks correctly and is untouched.
String _patchCjkEmphasisFlanking(String src) {
  // A delimiter run, the span it wraps, and the matching closing run. The body
  // is lazy and may not start or end with whitespace (CommonMark's own rule),
  // and `[^]` spans newlines so a span broken across lines is still matched.
  final span = RegExp(
    r'(\*\*|\*|(?<![A-Za-z0-9_])__|(?<![A-Za-z0-9_])_)(?![\s])'
    r'((?:(?!\1)[^])+?)(?<![\s])\1',
    multiLine: true,
  );

  return src.replaceAllMapped(span, (m) {
    final delim = m[1]!;
    final body = m[2]!;
    final start = m.start;
    final end = m.end;

    // Four boundaries decide whether the two runs can open and close, and each
    // is repaired independently:
    //
    //   …前 ** 体… …体 ** 后…
    //      ^  ^      ^  ^
    //   outer inner  inner outer
    //
    // The OUTER ones (the text around the span) are the familiar case. The
    // INNER ones matter just as much and were missed before: a closing run
    // needs a non-punctuation character in front of it, so `**（星期四）**`
    // fails on the `）` even when both outer sides are already fixed. That is
    // why `**“…征途。”**` stayed literal — its body ends in `。”`.
    final before = start > 0 ? src[start - 1] : '';
    final after = end < src.length ? src[end] : '';
    var repairedDelim = delim;
    if (delim == '__' || delim == '_') {
      // Only non-ASCII outer boundaries need the intraword underscore repair.
      final nonAsciiOuter =
          (before.isNotEmpty && before.codeUnitAt(0) > 0x7F) ||
          (after.isNotEmpty && after.codeUnitAt(0) > 0x7F);
      final asciiWord = RegExp(r'[a-zA-Z0-9_]');
      if (!nonAsciiOuter ||
          asciiWord.hasMatch(before) ||
          asciiWord.hasMatch(after)) {
        return m[0]!;
      }
      // ASCII names wedged into CJK prose are identifiers, not emphasis.
      if (before.isNotEmpty &&
          after.isNotEmpty &&
          before.codeUnitAt(0) > 0x7F &&
          after.codeUnitAt(0) > 0x7F &&
          RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(body)) {
        return m[0]!;
      }
      repairedDelim = delim == '__' ? '**' : '*';
    }
    final bodyFirst = body[0];
    final bodyLast = body[body.length - 1];

    // A boundary is fine when it is the string edge, ASCII whitespace, or ASCII
    // punctuation — exactly what CommonMark classifies. Anything else (CJK,
    // curly quotes, fullwidth brackets, emoji) reads as a letter to the parser.
    //
    // Outside a delimiter a LETTER is the problem; inside it, PUNCTUATION is:
    // a run may not close when preceded by punctuation it doesn't recognise,
    // nor open when followed by it.
    final lead = before.isNotEmpty && !_asciiBoundary(before) ? _zwsp : '';
    final tail = after.isNotEmpty && !_asciiBoundary(after) ? _zwsp : '';
    //
    // Only NON-ASCII punctuation needs the inner repair. An ASCII letter or
    // digit already lets the run close, and ASCII punctuation is understood by
    // the parser — so `a **bold** word` and `**"quoted"**` are left exactly as
    // written, and only characters like `）` `”` `》` get a ZWSP.
    final innerLead = _needsInnerRepair(bodyFirst) ? _zwsp : '';
    final innerTail = _needsInnerRepair(bodyLast) ? _zwsp : '';
    if (lead.isEmpty &&
        tail.isEmpty &&
        innerLead.isEmpty &&
        innerTail.isEmpty) {
      return '$repairedDelim$body$repairedDelim';
    }
    return '$lead$repairedDelim$innerLead$body$innerTail$repairedDelim$tail';
  });
}

/// Whether [ch], sitting just inside a delimiter, stops the run from opening or
/// closing.
///
/// Only non-ASCII PUNCTUATION does. A letter or digit of any script is fine —
/// `**粗体**` closes happily — and ASCII punctuation is what the parser already
/// understands. This keeps the repair off spans that never needed it.
bool _needsInnerRepair(String ch) {
  final c = ch.codeUnitAt(0);
  if (c <= 0x7F) return false;
  return _nonAsciiPunctuation.hasMatch(ch);
}

/// Punctuation, symbol and quote characters outside ASCII: CJK and fullwidth
/// forms, curly quotes, dashes and the emoji planes.
final RegExp _nonAsciiPunctuation = RegExp(
  r'[\u2010-\u205E' // general punctuation: — “ ” ‘ ’ … ‹ ›
  r'\u3000-\u303F' // CJK punctuation: 。 、 《 》 【 】 （ ）
  r'\uFF01-\uFF20' // fullwidth ！ ＂ ＃ … ＠
  r'\uFF3B-\uFF40' // fullwidth ［ ＼ ］ ＾ ＿ ｀
  r'\uFF5B-\uFF65' // fullwidth ｛ ｜ ｝ ～ ｡ ｢ ｣ ､ ･
  r'\u2E80-\u2EFF' // CJK radicals supplement
  r'\u2190-\u2BFF]', // arrows, math operators, misc symbols, dingbats
);

/// Whether [ch] is a boundary CommonMark already treats as flanking: ASCII
/// whitespace or ASCII punctuation. Everything else — including CJK, fullwidth
/// and curly punctuation — counts as a letter to the parser.
bool _asciiBoundary(String ch) {
  final c = ch.codeUnitAt(0);
  if (c > 0x7F) return false;
  // Space, tab, newline, carriage return, form feed.
  if (c == 0x20 || (c >= 0x09 && c <= 0x0D)) return true;
  // ASCII punctuation ranges: !-/ :-@ [-` {-~
  return (c >= 0x21 && c <= 0x2F) ||
      (c >= 0x3A && c <= 0x40) ||
      (c >= 0x5B && c <= 0x60) ||
      (c >= 0x7B && c <= 0x7E);
}

/// The block syntaxes a reply is parsed with: [extensionSet]'s, then the
/// markdown package's own in the order its BlockParser tries them, with
/// three texts the package threw on parsed as it means to parse them: a
/// link reference definition it cannot read is no definition
/// ([_ReadableLinkDefinitionSyntax], CHAT-50), a line the table declined is
/// not offered to it again ([_OnceTableSyntax]), and a footnote ending in a
/// list can take its backlink ([_FootnoteDefSyntax]); and with a
/// paragraph's, a heading's or a table cell's text too long and too full of
/// marks to format in time shown as typed ([_typeSlowTexts]); a reply
/// nested past [maxReplyNesting] throws, to be shown as typed too. Pass it as
/// `blockSyntaxes` with `extensionSet:
/// ExtensionSet.none` and the extension's inline syntaxes after the
/// caller's own: the Document's syntaxes are then this list, and the
/// defaults a BlockParser appends after it are never tried, as its
/// paragraph syntax takes every line that reaches it. Every other text
/// parses as before.
List<m.BlockSyntax> replyBlockSyntaxes(m.ExtensionSet extensionSet) => [
  for (final syntax in extensionSet.blockSyntaxes)
    switch (syntax) {
      m.TableSyntax() => const _OnceTableSyntax(),
      m.FootnoteDefSyntax() => const _FootnoteDefSyntax(),
      m.HeaderWithIdSyntax() => const _TypedHeaderWithIdSyntax(),
      m.SetextHeaderWithIdSyntax() => const _TypedSetextHeaderWithIdSyntax(),
      m.UnorderedListWithCheckboxSyntax() =>
        const _NestedUnorderedCheckboxListSyntax(),
      m.AlertBlockSyntax() => const _NestedAlertBlockSyntax(),
      _ => syntax,
    },
  const m.EmptyBlockSyntax(),
  const m.HtmlBlockSyntax(),
  const _TypedSetextHeaderSyntax(),
  const _TypedHeaderSyntax(),
  const m.CodeBlockSyntax(),
  const _NestedBlockquoteSyntax(),
  const m.HorizontalRuleSyntax(),
  const _NestedUnorderedListSyntax(),
  const m.OrderedListSyntax(),
  const _ReadableLinkDefinitionSyntax(),
  const _TypedParagraphSyntax(),
];

/// How deep a reply's quotes, lists, footnotes and alerts may nest before
/// the reply is shown as typed. Flutter's own build overflows its stack
/// drawing a reply nested a few hundred deep (10,000 quotes or 1,000 lists
/// showed an error box, CHAT-51 line 7), and a phone's stack may hold less;
/// no reply written to be read nests past a handful.
const maxReplyNesting = 20;

/// Thrown while a reply is parsed when its blocks nest past
/// [maxReplyNesting], so that [replyOrTyped] shows it as typed, as any
/// reply the parser throws on (owner, 2026-11-19, Markdown family A).
class ReplyNestedTooDeep implements Exception {
  const ReplyNestedTooDeep();

  @override
  String toString() => 'A reply nested past $maxReplyNesting blocks';
}

/// How many blocks that hold blocks (quotes, lists, footnotes, alerts) are
/// being parsed now, each inside the one before.
var _nesting = 0;

/// [parse] of a block that holds blocks, one level deeper; past
/// [maxReplyNesting] it throws [ReplyNestedTooDeep] instead.
T _nested<T>(T Function() parse) {
  if (_nesting >= maxReplyNesting) throw const ReplyNestedTooDeep();
  _nesting++;
  try {
    return parse();
  } finally {
    _nesting--;
  }
}

/// markdown 7.3.1's quote, counted as a level of nesting ([_nested]).
class _NestedBlockquoteSyntax extends m.BlockquoteSyntax {
  const _NestedBlockquoteSyntax();

  @override
  m.Node parse(m.BlockParser parser) => _nested(() => super.parse(parser));
}

/// markdown 7.3.1's list, counted as a level of nesting ([_nested]). Its
/// pattern takes numbered lines too, so the numbered list's syntax after it
/// is never reached.
class _NestedUnorderedListSyntax extends m.UnorderedListSyntax {
  const _NestedUnorderedListSyntax();

  @override
  m.Node parse(m.BlockParser parser) => _nested(() => super.parse(parser));
}

/// GitHub's list with task boxes, counted as a level of nesting
/// ([_nested]); numbered lists too, as [_NestedUnorderedListSyntax].
class _NestedUnorderedCheckboxListSyntax
    extends m.UnorderedListWithCheckboxSyntax {
  const _NestedUnorderedCheckboxListSyntax();

  @override
  m.Node parse(m.BlockParser parser) => _nested(() => super.parse(parser));
}

/// GitHub's alert (`> [!NOTE]`), counted as a level of nesting ([_nested]).
class _NestedAlertBlockSyntax extends m.AlertBlockSyntax {
  const _NestedAlertBlockSyntax();

  @override
  m.Node parse(m.BlockParser parser) => _nested(() => super.parse(parser));
}

/// markdown 7.3.1's link reference definition, except where its LinkParser
/// reads past the end of the lines: a backslash that ends them inside the
/// label, the destination or the title (`[\`, `[abc\`, `- [\`, `[a]: <b\`)
/// threw a RangeError, so Chat could neither draw, search nor share the
/// reply. Such lines are no definition, as any it cannot read: they go back
/// to the parser, and a paragraph takes them.
class _ReadableLinkDefinitionSyntax extends m.LinkReferenceDefinitionSyntax {
  const _ReadableLinkDefinitionSyntax();

  @override
  m.Node? parse(m.BlockParser parser) {
    final first = parser.current;
    try {
      return super.parse(parser);
    } on RangeError {
      // It threw after the definition took its lines: give them all back.
      do {
        parser.retreat();
      } while (!identical(parser.current, first));
      return null;
    }
  }
}

/// markdown 7.3.1's table, except that a line it declined as a table's head
/// (its cells are not as many as the delimiter row's) is not offered to it
/// again. The BlockParser remembers only the last syntax that declined a
/// line, so when the link definition declined it too (`[a] | b | c` over
/// `|---|---|`), the two took turns until the parser threw that it was not
/// advancing; the line now goes on to a paragraph, as a declined head does
/// when only the table declines it.
class _OnceTableSyntax extends m.TableSyntax {
  const _OnceTableSyntax();

  /// The lines the table declined.
  static final _declined = Expando<bool>();

  @override
  bool canParse(m.BlockParser parser) =>
      _declined[parser.current] == null && super.canParse(parser);

  @override
  m.Node? parse(m.BlockParser parser) {
    final line = parser.current;
    final table = super.parse(parser);
    if (table == null) _declined[line] = true;
    return _typeSlowTexts(table, parser);
  }
}

/// markdown 7.3.1's footnote definition, except that a definition ending in
/// a list (`[^1]: - item`) ends in a copy of it whose items can take the
/// backlink the Document appends to the footnote's last block once the
/// footnote is referenced: the list syntax keeps them in a list that holds
/// only elements, and appending the backlink threw a TypeError.
class _FootnoteDefSyntax extends m.FootnoteDefSyntax {
  const _FootnoteDefSyntax();

  @override
  m.Node? parse(m.BlockParser parser) {
    final footnote = _nested(() => super.parse(parser));
    final blocks = footnote is m.Element ? footnote.children : null;
    final last = blocks == null || blocks.isEmpty ? null : blocks.last;
    if (last is m.Element && last.children is List<m.Element>) {
      blocks!.last = m.Element(last.tag, <m.Node>[...last.children!])
        ..attributes.addAll(last.attributes)
        ..generatedId = last.generatedId
        ..footnoteLabel = last.footnoteLabel;
    }
    return footnote;
  }
}

/// A paragraph's text shown as typed, every mark in it visible
/// ([_TypedParagraphSyntax]); the share page leaves its citation markers as
/// typed too.
class TypedText extends m.Text {
  TypedText(super.text);
}

/// How far a paragraph's formatting marks times its length in characters
/// may go before it is shown as typed: markdown 7.3.1's inline parser takes
/// time in proportion to both, and at this limit about a tenth of a second
/// (owner, 2026-11-19, CHAT-51.1 A).
const typedParagraphLimit = 50000000;

/// The formatting marks counted: backticks, `*`, `_`, `~`, `[` and web
/// addresses.
final RegExp _formattingMark = RegExp(r'[`*_~\[]|https?://|www\.');

/// Escapes typed text for a page as the parser escapes prose.
const _typedHtml = HtmlEscape(
  HtmlEscapeMode(escapeLtGt: true, escapeQuot: true),
);

/// [block] with each text the inline parser would take seconds over shown
/// as typed: one whose formatting marks times its length pass
/// [typedParagraphLimit], its marks visible and no code, emphasis, link,
/// formula or citation drawn in it (CHAT-51 line 1). A paragraph's, a
/// heading's and a table cell's text, as the inline parser would read it.
m.Node? _typeSlowTexts(m.Node? block, m.BlockParser parser) {
  final children = block is m.Element ? block.children : null;
  if (children == null) return block;
  for (var i = 0; i < children.length; i++) {
    final child = children[i];
    if (child is m.Element) {
      _typeSlowTexts(child, parser);
      continue;
    }
    if (child is! m.UnparsedContent) continue;
    final text = child.textContent;
    if (kDebugMode && (debugFailParsing?.call(text) ?? false)) {
      throw StateError('debugFailParsing');
    }
    // A text holds no more marks than characters.
    if (text.length * text.length <= typedParagraphLimit ||
        _formattingMark.allMatches(text).length * text.length <=
            typedParagraphLimit) {
      continue;
    }
    children[i] = TypedText(
      parser.document.encodeHtml ? _typedHtml.convert(text) : text,
    );
  }
  return block;
}

/// markdown's paragraph, with its text shown as typed past the limit
/// ([_typeSlowTexts]).
class _TypedParagraphSyntax extends m.ParagraphSyntax {
  const _TypedParagraphSyntax();

  @override
  m.Node? parse(m.BlockParser parser) =>
      _typeSlowTexts(super.parse(parser), parser);
}

/// markdown's headings, with their text shown as typed past the limit
/// ([_typeSlowTexts]).
class _TypedHeaderSyntax extends m.HeaderSyntax {
  const _TypedHeaderSyntax();

  @override
  m.Node parse(m.BlockParser parser) =>
      _typeSlowTexts(super.parse(parser), parser)!;
}

class _TypedHeaderWithIdSyntax extends m.HeaderWithIdSyntax {
  const _TypedHeaderWithIdSyntax();

  @override
  m.Node parse(m.BlockParser parser) =>
      _typeSlowTexts(super.parse(parser), parser)!;
}

class _TypedSetextHeaderSyntax extends m.SetextHeaderSyntax {
  const _TypedSetextHeaderSyntax();

  @override
  m.Node? parse(m.BlockParser parser) =>
      _typeSlowTexts(super.parse(parser), parser);
}

class _TypedSetextHeaderWithIdSyntax extends m.SetextHeaderWithIdSyntax {
  const _TypedSetextHeaderWithIdSyntax();

  @override
  m.Node parse(m.BlockParser parser) =>
      _typeSlowTexts(super.parse(parser), parser)!;
}

/// Passes a run of 64 or more letters and digits not followed by a space in
/// one step, where markdown's inline parser tried each of its characters in
/// turn, each try reading to the run's end: a 20,000-letter run with no
/// space after it (base64 data, a hash) took ten seconds. Every text is
/// parsed the same: markdown's own text syntax takes a run only when a space
/// follows it, and no syntax starts inside such a run but GitHub's e-mail
/// autolink, which, as the run cannot start a web address, would have
/// matched from its start already. Goes last among a Document's own inline
/// syntaxes, just before markdown's text syntax.
class UnbrokenRunSyntax extends m.InlineSyntax {
  UnbrokenRunSyntax() : super(r'[A-Za-z0-9]{64,}');

  static final _space = RegExp(r'\s');

  @override
  bool tryMatch(m.InlineParser parser, [int? startMatchPos]) {
    final source = parser.source;
    final run = pattern.matchAsPrefix(source, parser.pos);
    if (run == null) return false;
    if (run.end < source.length && _space.hasMatch(source[run.end])) {
      return false;
    }
    parser.advanceBy(run.end - parser.pos);
    return true;
  }

  @override
  bool onMatch(m.InlineParser parser, Match match) => false;
}

/// What [convert] makes of a reply, or, when the markdown package throws on
/// the reply for any reason, what [typed] makes of it: the reply is then
/// shown, searched and shared as typed (owner, 2026-11-19, Markdown family
/// A). Every place a reply is parsed goes through it: AppMarkdown,
/// markdownSearchText and shareHtml, in Chat, the Workshop and Share. The
/// error is logged (a debug build's log; nothing in a release build).
T replyOrTyped<T>(T Function() convert, T Function() typed) {
  try {
    return convert();
  } catch (e, s) {
    AppLog.error('markdown', 'reply shown as typed', e, s);
    return typed();
  }
}

/// Makes the markdown package throw while it parses a reply with a
/// paragraph this answers true for, so tests reach [replyOrTyped]'s typed
/// side with any reply, not only one nested past [maxReplyNesting].
@visibleForTesting
bool Function(String paragraph)? debugFailParsing;
