import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Brightness;
import 'package:flutter/painting.dart' show Color, TextStyle;
import 'package:highlight/highlight.dart' show highlight;
import 'package:markdown/markdown.dart' as md;

import '../../core/photo_metadata.dart';
import '../../data/attachments/image_dimensions.dart';
import '../../domain/search/search.dart';
import '../../ui/content_palette.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart'
    show citationMarkerPattern, citedNumbers, codeLanguageLabel;
import '../../ui/widgets/markdown_patch.dart';
import 'share_conversation.dart';

/// A conversation as one self-contained web page: readable in any browser,
/// offline, with the pictures inside it and no script. Replies are rendered
/// ahead of time — markdown, highlighted code, numbered sources — and laid
/// out as the chat lays them out: prompts in bubbles on the right, replies
/// across the page with the model under them. On screen the page follows the
/// reader's light or dark setting; printed, it is light, and it is what the
/// PDF is printed from.
///
/// [codeFont], the app's monospace face, is embedded when the conversation
/// holds code, so code looks as it does in the app on any device.
///
/// The page is opened by people other than the one who shared it, so what a
/// reply contains is treated as untrusted: HTML in it is shown as text, and
/// links keep only web and mail addresses; only app attachments load images.
String shareHtml(
  ShareConversation conversation, {
  required ShareLabels labels,
  required Map<ShareImage, Uint8List> images,
  Uint8List? codeFont,
  String lang = 'en',
}) {
  // A picture whose file is gone, or that no browser can show
  // ([browserShowsPicture]), is left out (CHAT-54 line 4), but keeps its
  // place as the broken-picture glyph and a label at a thumbnail's size, so
  // the reader can tell it was there (owner, 2026-11-27, CHAT-56.5 A).
  final leftOut =
      '<span class="missing" role="img" '
      'aria-label="${_attr(labels.pictureLeftOut)}">$_brokenPicture'
      '<span>${_text(labels.pictureLeftOut)}</span></span>';
  // Every other picture goes in as it is stored, its details with it (owner,
  // 2026-11-27, ORIG-SHARE B). A prompt's thumbnail of a WebP is turned by
  // its EXIF orientation here, as Buddy shows it: Chromium (Chrome and
  // Android's WebView, which prints the PDF) ignores a WebP's, while it
  // turns a JPEG by its own. The thumbnail is square, so turning the box
  // turns the picture in place.
  String picture(ShareImage image, {bool thumbnail = false}) {
    final bytes = images[image];
    if (bytes == null || !browserShowsPicture(bytes)) return leftOut;
    final turn = thumbnail ? _orientationTurns[webpOrientation(bytes)] : null;
    final style = turn == null
        ? ''
        : ' style="image-orientation:none;transform:$turn"';
    return '<img alt=""$style src="data:${shareImageMime(bytes)};base64,'
        '${base64Encode(bytes)}">';
  }

  final body = StringBuffer();
  var deep = false;
  final turns = conversation.turns;
  for (var t = 0; t < turns.length; t++) {
    final turn = turns[t];
    final anchor = 't${t + 1}';
    body.write('<article class="turn">');
    if (turn.prompt.isNotEmpty ||
        turn.promptImages.isNotEmpty ||
        turn.promptFiles.isNotEmpty) {
      body.write('<div class="ask">');
      if (turn.promptImages.isNotEmpty) {
        body
          ..write('<div class="media">')
          ..writeAll(
            turn.promptImages.map((image) => picture(image, thumbnail: true)),
          )
          ..write('</div>');
      }
      if (turn.promptFiles.isNotEmpty) {
        body
          ..write('<div class="files">')
          ..writeAll(
            turn.promptFiles.map(
              (f) => '<span class="file">${_text(f)}</span>',
            ),
          )
          ..write('</div>');
      }
      if (turn.prompt.isNotEmpty) {
        body.write('<div class="prompt">${_text(turn.prompt)}</div>');
      }
      body.write('</div>');
    }
    body.write('<div class="reply">');
    if (turn.reply.trim().isNotEmpty) {
      body.write(
        '<div class="md">'
        '${_replyHtml(turn.reply, citations: turn.citations, anchor: anchor, codeTitle: labels.codeTitle, onDeep: () => deep = true)}'
        '</div>',
      );
    }
    if (turn.pictures.isNotEmpty) {
      body
        ..write('<div class="pictures">')
        ..writeAll(turn.pictures.map(picture))
        ..write('</div>');
    }
    if (turn.failure case final failure?) {
      body.write('<p class="failure">${_text(failure)}</p>');
    } else if (turn.stopped) {
      // Grey, as Chat marks a stopped reply (owner, 2026-11-18, CHAT-48.4 A).
      body.write('<p class="stopped">${_text(labels.stopped)}</p>');
    }
    if (turn.citations.isNotEmpty) {
      body.write(_sourcesHtml(turn.citations, labels.sources, anchor));
    }
    if (turn.model case final model?) {
      body.write('<p class="model">${_text(model)}</p>');
    }
    body.write('</div></article>');
  }
  final content = body.toString();
  final font = codeFont != null && content.contains('<code')
      ? '@font-face{font-family:"Buddy Mono";'
            'src:url(data:font/ttf;base64,${base64Encode(codeFont)}) '
            'format("truetype")}'
      : '';

  return (StringBuffer()
        ..write('<!doctype html><html lang="${_attr(lang)}"><head>')
        ..write('<meta charset="utf-8">')
        ..write(
          '<meta name="viewport" content="width=device-width,initial-scale=1">',
        )
        ..write('<meta name="generator" content="Buddy">')
        ..write('<title>${_text(conversation.title)}</title>')
        // The deep-nesting rule only where a reply nests past it, so every
        // other page is as it was.
        ..write('<style>$font$_css${deep ? _deepCss : ''}</style></head><body>')
        ..write('<header class="bar"><h1>${_text(conversation.title)}</h1>')
        ..write(
          '<p>${_text(labels.subtitle)} · ${_text(labels.disclaimer)}</p>'
          '</header>',
        )
        ..write('<main>$content</main>')
        ..write('<footer>${_text(labels.footer)}</footer></body></html>'))
      .toString();
}

/// The app's broken-picture glyph (`AppIcons.pictureMissing`, Material's
/// broken_image_outlined) as inline SVG, in the text's colour.
const _brokenPicture =
    '<svg viewBox="0 0 24 24" width="28" height="28" aria-hidden="true">'
    '<path fill="currentColor" d="M18.98 3H5.02C3.89 3 3 3.89 3 5.02V18.98'
    'C3 20.11 3.89 21 5.02 21H18.98C20.11 21 21 20.11 21 18.98V5.02'
    'C21 3.89 20.11 3 18.98 3ZM18.98 18.98H5.02V14.44L6 15.42L9.98 11.39'
    'L13.97 15.42L18 11.44L18.98 12.42V18.98ZM18.98 9.61 18 8.58 13.97 12.61'
    ' 9.98 8.58 6 12.61 5.02 11.58V5.02H18.98V9.61Z"/></svg>';

/// The CSS transform that shows a picture stored with EXIF orientation 2 to
/// 8 upright, once the browser's own turning is off
/// (`image-orientation:none`).
const _orientationTurns = {
  2: 'scaleX(-1)',
  3: 'rotate(180deg)',
  4: 'scaleY(-1)',
  5: 'rotate(90deg) scaleY(-1)',
  6: 'rotate(90deg)',
  7: 'rotate(270deg) scaleY(-1)',
  8: 'rotate(270deg)',
};

/// The MIME type of an image, from its first bytes; JPEG when unknown.
String shareImageMime(Uint8List bytes) {
  bool starts(List<int> magic) =>
      bytes.length >= magic.length &&
      Iterable<int>.generate(magic.length).every((i) => bytes[i] == magic[i]);
  if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts(const [0x47, 0x49, 0x46])) return 'image/gif';
  if (bytes.length > 12 &&
      starts(const [0x52, 0x49, 0x46, 0x46]) &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
    return 'image/webp';
  }
  if (starts(const [0x42, 0x4D])) return 'image/bmp';
  return 'image/jpeg';
}

/// Whether a browser can show [bytes], a picture going into a shared page as
/// it is stored, nothing removed from it (owner, 2026-11-27, ORIG-SHARE B:
/// "the attachment is added / uploaded by user, we just accept, we do not
/// take the responsibility to remove the sensitive data, leave that to
/// user"): a JPEG, PNG, GIF, WebP or BMP, every browser's picture types, whose
/// header gives its size ([imageDimensions]). Any other file (a HEIC, or one
/// cut before its size) is left out of the page, marked as such (CHAT-56.5
/// A).
bool browserShowsPicture(Uint8List bytes) => imageDimensions(bytes) != null;

// ------------------------------- Replies ------------------------------------

/// A citation marker in a reply: `[1]`, `[1, 2]` or `[1-3]` (1, 2 and 3),
/// read where the chat renders and Copy reads one, right after a word too
/// (owner, 2026-11-29, CITE-SHARE-SPACE A).
final _citationMarker = RegExp(citationMarkerPattern);

/// The zero-width space [patchMarkdown] writes beside a bold or italic span
/// next to CJK text or punctuation, only so the parser can open and close
/// it. Once the reply is parsed the span is markup and needs it no more, so
/// the page's prose drops it, and a copy from the page or its PDF holds no
/// invisible characters, as a copy in the app holds none (CHAT-51 lines 4
/// and 8). Code keeps every character it holds.
const _zwsp = '\u200B';

/// [onDeep] is called when the reply nests lists and quotes past
/// [_flatDepth], so the page takes the deep-nesting rule ([_deepCss]).
String _replyHtml(
  String markdown, {
  required Map<int, Citation> citations,
  required String anchor,
  required String codeTitle,
  required void Function() onDeep,
}) {
  final doc = md.Document(
    extensionSet: md.ExtensionSet.none,
    blockSyntaxes: replyBlockSyntaxes(md.ExtensionSet.gitHubWeb),
    inlineSyntaxes: [
      ...md.ExtensionSet.gitHubWeb.inlineSyntaxes,
      UnbrokenRunSyntax(),
    ],
    encodeHtml: true,
  );
  return replyOrTyped(
    () {
      final nodes = _clean(
        doc.parseLines(patchMarkdown(markdown).split('\n')),
        citations: citations,
        anchor: anchor,
        codeTitle: codeTitle,
      );
      final deep = _markDeep(nodes);
      final html = md.renderToHtml(nodes);
      if (deep) onDeep();
      return html;
    },
    // As typed: escaped, its lines kept (owner, 2026-11-19, Markdown family
    // A).
    () => '<p>${_typedHtml.convert(markdown).replaceAll('\n', '<br>\n')}</p>\n',
  );
}

const _typedHtml = HtmlEscape(
  HtmlEscapeMode(escapeLtGt: true, escapeQuot: true),
);

/// [nodes] made safe to publish and finished for the page: raw HTML turned
/// to text, unsafe link and image addresses dropped, citation markers linked
/// to their sources, code highlighted, and zero-width spaces ([_zwsp])
/// dropped from the prose.
List<md.Node> _clean(
  List<md.Node> nodes, {
  required Map<int, Citation> citations,
  required String anchor,
  required String codeTitle,
}) {
  final out = <md.Node>[];
  for (final node in nodes) {
    // A paragraph shown as typed is escaped already, its markers included
    // (owner, 2026-11-19, CHAT-51.1 A).
    if (node is TypedText) {
      out.add(TypedText(node.text.replaceAll(_zwsp, '')));
      continue;
    }
    if (node is md.Text) {
      out.addAll(
        _textWithCitations(node.text.replaceAll(_zwsp, ''), citations, anchor),
      );
      continue;
    }
    if (node is! md.Element) {
      out.add(node);
      continue;
    }
    switch (node.tag) {
      case 'img':
        // A remote picture is a link, never a request made on opening the file.
        final source = node.attributes['src'];
        final replacement = md.Element('a', [
          md.Text(
            (node.attributes['alt'] ?? '')
                .replaceAll(_zwsp, '')
                .replaceAll('<', '&lt;')
                .replaceAll('>', '&gt;'),
          ),
        ]);
        if (source != null && _isWebOrMail(_unescape(source))) {
          replacement.attributes['href'] = source;
        }
        out.add(replacement);
        continue;
      case 'pre':
        _highlightCode(node, codeTitle);
      case 'code':
        // Inline code: its text is already escaped and is not prose, so its
        // brackets are not citations.
        break;
      default:
        if (node.tag == 'a') _keepSafeUrl(node, 'href');
        if (node.tag == 'input' && node.attributes['type'] == 'checkbox') {
          node.attributes['disabled'] = '';
        }
        final children = node.children;
        if (children != null && children.isNotEmpty) {
          final cleaned = _clean(
            children,
            citations: citations,
            anchor: anchor,
            codeTitle: codeTitle,
          );
          children.clear();
          // A list or table holds only elements, in a list typed so;
          // cleaning never turns an element into text, so they go back as
          // elements.
          if (children is List<md.Element>) {
            children.addAll(cleaned.cast<md.Element>());
          } else {
            children.addAll(cleaned);
          }
        }
    }
    // A heading goes in a wrapper that print keeps whole with room for the
    // first lines under it, so a heading never ends a page alone.
    out.add(
      _headings.contains(node.tag)
          ? (md.Element('div', [node])..attributes['class'] = 'keep')
          : node,
    );
  }
  return out;
}

const _headings = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

/// How many lists and quotes, nested in one another, a shared page indents;
/// those nested deeper stop indenting ([_deepCss]). The app stops where a
/// level's text would keep less than 6 ems, but a page can't measure the
/// room left, so it stops at a fixed depth: the one that keeps 6 ems on a
/// 390 px phone, whose reply is 358 px wide. A list indents 32 px and a
/// quote 20, so 8 levels take at most 256 px and leave 102 px, 6.4 ems of
/// the page's 16 px text; a 9th list would leave 70 px, 4.4 ems (owner,
/// 2026-11-26, shared page deep nesting A).
const _flatDepth = 8;

const _nesting = {'ul', 'ol', 'blockquote'};

/// Marks `deep` each list and quote nested past [_flatDepth], and `opens`
/// each item whose marker would be drawn on its outer item's
/// ([_markOpening]), for [_deepCss]; true when it marked any. [depth] is
/// how many lists and quotes hold [nodes].
bool _markDeep(List<md.Node> nodes, [int depth = 0]) {
  var marked = false;
  for (final node in nodes) {
    if (node is! md.Element) continue;
    var level = depth;
    if (_nesting.contains(node.tag) && ++level > _flatDepth) {
      _addClass(node, 'deep');
      marked = true;
    }
    final children = node.children;
    if (children != null && _markDeep(children, level)) marked = true;
    if (node.tag == 'li') _markOpening(node);
  }
  return marked;
}

/// Marks `opens` the first item of a deep list that opens [item]'s first
/// line, as `- - text` does, directly or through deep quotes that open it
/// in turn (`- > - text`): it stops indenting, so its marker would be drawn
/// on [item]'s, and it draws none; the outermost marker is the one kept, as
/// in the app (owner, 2026-11-26, CHAT-51.9 markers A).
void _markOpening(md.Element item) {
  var inner = _firstBlock(item);
  while (inner != null && inner.tag == 'blockquote' && _isDeep(inner)) {
    inner = _firstBlock(inner);
  }
  if (inner == null || (inner.tag != 'ul' && inner.tag != 'ol')) return;
  if (!_isDeep(inner)) return;
  final first = inner.children?.whereType<md.Element>().firstOrNull;
  if (first != null) _addClass(first, 'opens');
}

/// [parent]'s first child when it is an element, ahead of any text but
/// white space; null when text comes first.
md.Element? _firstBlock(md.Element parent) {
  for (final child in parent.children ?? const <md.Node>[]) {
    if (child is md.Element) return child;
    if (child is md.Text && child.text.trim().isEmpty) continue;
    return null;
  }
  return null;
}

bool _isDeep(md.Element element) =>
    (element.attributes['class'] ?? '').split(' ').contains('deep');

void _addClass(md.Element element, String name) {
  final classes = element.attributes['class'];
  element.attributes['class'] = classes == null ? name : '$classes $name';
}

/// Prose text as nodes. Escaped text never holds a literal `<`, so one that
/// does is raw HTML from the reply, and is escaped here to show as text.
/// Citation markers become round number badges, as in the chat, each a link
/// to its source under the reply.
List<md.Node> _textWithCitations(
  String text,
  Map<int, Citation> citations,
  String anchor,
) {
  final safe = text.replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  if (citations.isEmpty) return [md.Text(safe)];
  final sources = citations.keys.toSet();
  final out = <md.Node>[];
  var at = 0;
  for (final m in _citationMarker.allMatches(safe)) {
    // A range names every number in it: [3-5] links 3, 4 and 5 (owner,
    // 2026-11-28, CHAT-57.10 A). A marker naming a number with no source
    // stays text, as in the reply and Copy, where the page linked the
    // others (owner, 2026-11-29, CITE-COPY B).
    final numbers = citedNumbers(m[1]!, sources);
    if (numbers == null) continue;
    if (m.start > at) out.add(md.Text(safe.substring(at, m.start)));
    for (final n in numbers) {
      out.add(
        md.Element('a', [md.Text('$n')])
          ..attributes['class'] = 'cite'
          ..attributes['href'] = '#$anchor-s$n',
      );
    }
    at = m.end;
  }
  if (at < safe.length) out.add(md.Text(safe.substring(at)));
  return out;
}

void _keepSafeUrl(md.Element element, String attribute) {
  final value = element.attributes[attribute];
  if (value == null) return;
  if (!_isWebOrMail(_unescape(value))) element.attributes.remove(attribute);
}

bool _isWebOrMail(String url) {
  final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https' || scheme == 'mailto';
}

/// Highlights a fenced code block's code ahead of time with the app's own
/// grammars and colors, and labels the block with its language.
void _highlightCode(md.Element pre, String codeTitle) {
  final children = pre.children;
  if (children == null ||
      children.length != 1 ||
      children.first is! md.Element ||
      (children.first as md.Element).tag != 'code') {
    return;
  }
  final code = children.first as md.Element;
  final language = (code.attributes['class'] ?? '').replaceFirst(
    RegExp(r'^language-'),
    '',
  );
  final source = _unescape(code.textContent);
  final body = highlight
      .parse(
        source,
        language: language.isEmpty
            ? 'plaintext'
            : language == 'objective-c'
            ? 'objectivec'
            : language,
      )
      .toHtml();
  code.children!
    ..clear()
    ..add(md.Text(body));
  pre.attributes['data-lang'] = codeLanguageLabel(language) ?? codeTitle;
}

String _sourcesHtml(Map<int, Citation> citations, String title, String anchor) {
  final b = StringBuffer('<section class="sources"><p>${_text(title)}</p><ol>');
  for (final n in citations.keys.toList()..sort()) {
    final source = citations[n]!;
    final host = Uri.tryParse(source.url)?.host ?? '';
    final name = source.title.trim().isEmpty ? host : source.title.trim();
    b.write('<li id="$anchor-s$n" value="$n">');
    if (_isWebOrMail(source.url)) {
      b.write(
        '<a href="${_attr(source.url)}" rel="noopener noreferrer">'
        '${_text(name)}</a>',
      );
    } else {
      b.write(_text(name));
    }
    if (host.isNotEmpty && host != name) {
      b.write(' <span class="host">${_text(host)}</span>');
    }
    b.write('</li>');
  }
  return (b..write('</ol></section>')).toString();
}

// ------------------------------- Escaping -----------------------------------

String _text(String s) => const HtmlEscape(HtmlEscapeMode.element).convert(s);

String _attr(String s) => const HtmlEscape(HtmlEscapeMode.attribute).convert(s);

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&');

// --------------------------------- Style ------------------------------------

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Syntax colors from the themes the app's code blocks use.
String _syntaxCss(Map<String, TextStyle> theme) => [
  for (final e in theme.entries)
    if (e.value.color != null && e.key != 'root')
      '.hljs-${e.key}{color:${_hex(e.value.color!)}}',
].join();

String _rgba(Color color, double opacity) =>
    'rgba(${(color.r * 255).round()},${(color.g * 255).round()},'
    '${(color.b * 255).round()},$opacity)';

String _paletteCss(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final accent = AppColors.accent(brightness);
  final hairline = AppColors.hairline(brightness);
  final muted = AppColors.secondaryText(brightness);
  return '--bg:${_hex(AppColors.canvas(brightness))};'
      '--fg:${_hex(AppColors.ink(brightness))};'
      '--muted:${_hex(muted)};--hair:${_hex(hairline)};'
      '--accent:${_hex(accent)};--bubble:${_rgba(accent, 0.12)};'
      // A badge's number is the app's accessible accent ink on its pill.
      '--badge:${_rgba(accent, 0.14)};'
      '--badge-fg:${_hex(AppColors.accentText(brightness))};'
      '--link:${_hex(accent)};'
      '--code-bg:${_hex(CodeHighlightPalette.surface(dark: dark))};'
      '--code-border:${_hex(CodeHighlightPalette.border(dark: dark))};'
      '--code-fg:${_hex(CodeHighlightPalette.ink(dark: dark))};'
      '--code-header-fg:${_hex(CodeHighlightPalette.headerInk(dark: dark))};'
      '--code-header-bg:${_hex(CodeHighlightPalette.headerSurface(dark: dark))};'
      '--chip-fg:${_hex(CodeHighlightPalette.inlineInk(dark: dark))};'
      '--chip-bg:${_rgba(CodeHighlightPalette.inlineSurface(dark: dark), 0)};'
      '--chip-border:${_hex(CodeHighlightPalette.border(dark: dark))};--rule:${_hex(hairline)};'
      '--quote-side:${_hex(hairline)};--quote-fg:${_hex(muted)};'
      '--table:${_hex(hairline)};--error:${_hex(AppColors.error(brightness))};';
}

/// The page's look, in the app's own values: its palette, the chat's bubble
/// and reply layout, and the type, rules, quotes, tables and code blocks the
/// chat draws replies with. Dark colors are for the screen only, so a page
/// printed (and the PDF printed from it) is light.
final _css = () {
  final light = CodeHighlightPalette.theme(dark: false);
  final dark = CodeHighlightPalette.theme(dark: true);
  return ':root{color-scheme:light dark;${_paletteCss(Brightness.light)}}'
      '${_syntaxCss(light)}'
      '@media screen and (prefers-color-scheme:dark){'
      ':root{${_paletteCss(Brightness.dark)}}${_syntaxCss(dark)}}'
      // The page: the app's canvas and type.
      '*{box-sizing:border-box}'
      'html{-webkit-text-size-adjust:100%}'
      'body{margin:0;background:var(--bg);color:var(--fg);'
      'font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,'
      '"Helvetica Neue","PingFang SC","Hiragino Sans GB","Noto Sans CJK SC",'
      '"Microsoft YaHei",sans-serif}'
      // The top bar: the title over the date, as the app's bar holds them.
      '.bar{position:sticky;top:0;z-index:1;text-align:center;'
      'padding:10px 16px 9px;background:var(--bg);'
      'background:color-mix(in srgb,var(--bg) 85%,transparent);'
      '-webkit-backdrop-filter:saturate(180%) blur(20px);'
      'backdrop-filter:saturate(180%) blur(20px);'
      'border-bottom:1px solid var(--hair)}'
      '.bar h1{margin:0;font-size:17px;line-height:1.3;font-weight:600;'
      'overflow:hidden;text-overflow:ellipsis;white-space:nowrap}'
      // The date, the turns and the AI disclaimer: on a phone it takes two
      // lines, and the second is never one word alone. (Balancing them split
      // "AI-generated" at its hyphen instead.) Chinese breaks at its spaces
      // and punctuation, as English does, so 仅供参考 is never cut in two.
      '.bar p{margin:2px 0 0;font-size:12px;color:var(--muted);'
      'text-wrap:pretty;word-break:keep-all;overflow-wrap:break-word}'
      'main{max-width:760px;margin:0 auto;padding:8px 16px 24px}'
      // A prompt: what was attached, then the bubble, on the right.
      '.ask{display:flex;flex-direction:column;align-items:flex-end;gap:6px;'
      'margin-top:8px}'
      '.media,.files{display:flex;flex-wrap:wrap;justify-content:flex-end;'
      'gap:4px}'
      '.media img{width:96px;height:96px;object-fit:cover;border-radius:10px;'
      'display:block}'
      // A picture left out: its glyph and label in a thumbnail's box; in a
      // Draw card's results, a square cell (CHAT-56.5 A).
      '.missing{box-sizing:border-box;width:96px;height:96px;display:flex;'
      'flex-direction:column;align-items:center;justify-content:center;'
      'gap:4px;padding:4px;border:1px solid var(--hair);border-radius:10px;'
      'color:var(--muted);font-size:11px;line-height:1.2;text-align:center}'
      '.pictures .missing{width:100%;height:auto;aspect-ratio:1}'
      '.file{font-size:13px;color:var(--muted);border:1px solid var(--hair);'
      'border-radius:999px;padding:3px 10px}'
      '.prompt{max-width:min(560px,85%);background:var(--bubble);'
      'border-radius:10px;padding:10px 16px;white-space:pre-wrap;'
      'overflow-wrap:anywhere}'
      // A reply: across the page, as the chat draws markdown.
      '.reply{margin-top:16px;padding:10px 0;overflow-wrap:anywhere}'
      '.md>:first-child,.md>.keep:first-child>*{margin-top:0}'
      '.md>:last-child{margin-bottom:0}'
      '.md p{margin:8px 0}'
      '.md h1,.md h2,.md h3,.md h4,.md h5,.md h6{margin:16px 0 4px;'
      'font-weight:700}'
      '.md h1{font-size:32px;line-height:40px;padding-bottom:5px;'
      'border-bottom:1px solid var(--rule)}'
      '.md h2{font-size:24px;line-height:30px;padding-bottom:4px;'
      'border-bottom:1px solid var(--rule)}'
      '.md h3{font-size:20px;line-height:25px;padding-bottom:2px;'
      'border-bottom:1px solid var(--rule)}'
      '.md h4,.md h5,.md h6{font-size:16px;line-height:20px}'
      '.md a{color:var(--link)}'
      '.md ul,.md ol{margin:8px 0;padding-left:${_listIndent}px}'
      // A list item's first paragraph sits by its marker; each one after
      // another block of the item is a paragraph's gap below it, as at the
      // top level and in a quote (owner, 2026-11-26, C).
      '.md li{margin-bottom:4px}.md li>p{margin:0}'
      '.md li>*+p{margin-top:8px}'
      '.md blockquote{margin:8px 0;'
      'padding:2px 0 2px ${_quoteInset - _quoteBar}px;'
      'border-left:${_quoteBar}px solid var(--quote-side);'
      'color:var(--quote-fg)}'
      '.md hr{border:0;border-top:2px solid var(--quote-side);margin:16px 0}'
      '.md table{width:100%;border-collapse:collapse;margin:8px 0}'
      '.md th,.md td{border:1px solid var(--table);padding:10px 14px;'
      'text-align:center}'
      '.md img{max-width:100%;border-radius:10px}'
      '.md code{font-family:"Buddy Mono",ui-monospace,"SF Mono",Menlo,'
      'Consolas,"Liberation Mono",monospace}'
      '.md :not(pre)>code{font-size:14.5px;color:var(--chip-fg);'
      'background:var(--chip-bg);'
      'border:1px solid var(--chip-border);border-radius:5px;'
      'padding:1px 5px;margin:0 1px}'
      '.md pre{margin:8px 0;background:var(--code-bg);'
      'border:1px solid var(--code-border);border-radius:8px;'
      'padding:10px 14px 12px;overflow-x:auto;font-size:15px;'
      'line-height:1.45;color:var(--code-fg)}'
      // Static HTML/PDF exports omit interactive actions, but retain the header.
      '.md pre::before{content:attr(data-lang);display:block;text-align:left;'
      'font:12px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,'
      'sans-serif;color:var(--code-header-fg);background:var(--code-header-bg);'
      'border-bottom:1px solid var(--code-border);'
      'margin:-10px -14px 10px;padding:8px 14px}'
      '.md pre code{font-size:inherit}'
      'a.cite{display:inline-block;min-width:1.5em;margin:0 1.5px;'
      'padding:1px 5px;border-radius:9px;background:var(--badge);'
      'color:var(--badge-fg);font-size:13px;line-height:1.1;font-weight:600;'
      'text-align:center;text-decoration:none;vertical-align:1px}'
      '.pictures{display:grid;grid-template-columns:repeat(2,1fr);gap:8px;'
      'margin-top:8px}'
      '@media (min-width:640px){.pictures{grid-template-columns:'
      'repeat(3,1fr)}}'
      '.pictures img{width:100%;display:block;border-radius:10px}'
      '.failure{color:var(--error);margin:8px 0}'
      '.stopped{margin:8px 0 0;font-size:12px;color:var(--muted)}'
      '.sources{margin-top:12px;font-size:13px;color:var(--muted)}'
      '.sources p{margin:0 0 2px;font-weight:600}'
      '.sources ol{margin:0;padding-left:22px}.sources li{margin:2px 0}'
      '.sources a{color:var(--accent);text-decoration:none;'
      'overflow-wrap:anywhere}'
      '.host{margin-left:4px}'
      ':target{background:var(--bubble);border-radius:4px}'
      // On that tint the accent link and muted site name read below 4.5:1 in
      // light, so the highlighted source takes the badge's ink and the text
      // colour; print, which drops the tint, keeps the list's own colours
      // (XC-50.17).
      '@media screen{.sources li:target{color:var(--fg)}'
      '.sources li:target a{color:var(--badge-fg)}}'
      '.model{margin:8px 0 0;font-size:12px;color:var(--muted)}'
      'footer{max-width:760px;margin:0 auto;padding:16px;text-align:center;'
      'font-size:12px;color:var(--muted);border-top:1px solid var(--hair)}'
      // Printed (and so in the PDF): light, backgrounds kept, type at a
      // document's size rather than a phone's, code wrapped rather than cut
      // off, and nothing split that reads badly split.
      '@media print{html{zoom:.8}'
      '*{-webkit-print-color-adjust:exact;print-color-adjust:exact}'
      '.bar{position:static;background:none;-webkit-backdrop-filter:none;'
      'backdrop-filter:none;text-align:left;padding:0 0 10px}'
      '.bar h1{white-space:normal;font-size:20px}'
      'main{max-width:none;padding:0}'
      'footer{max-width:none;padding:12px 0 0;margin-top:16px}'
      '.md pre{white-space:pre-wrap;overflow:visible}'
      '.ask,.prompt,.media,.pictures img,.missing,.md img,.md tr,'
      '.md blockquote,a.cite{break-inside:avoid}'
      // A heading's wrapper (see _clean) is kept whole with 72px of room
      // under the heading, so the heading moves to the next page rather
      // than end one alone; its negative margin gives the room back, and
      // the gap after the heading stays as on screen.
      '.keep{break-inside:avoid;padding-bottom:72px;margin-bottom:-76px}'
      '.pictures{grid-template-columns:repeat(3,1fr)}'
      ':target{background:none}}';
}();

/// How far a nested list indents its items: the column its markers are
/// drawn in.
const _listIndent = 32;

/// How far a quote indents its text: its bar, then a gap.
const _quoteInset = 20;

const _quoteBar = 4;

/// The page's deep-nesting rule, for the lists and quotes nested past
/// [_flatDepth] ([_markDeep] marks them `deep`): they stop indenting, as in
/// the app, so a deep reply keeps its text on a phone (owner, 2026-11-26,
/// shared page deep nesting A).
///
/// A list in a list item draws its markers in the item's marker column, by
/// the item's later lines, its text starting where the item's does. A quote
/// in a quote draws its bar over that quote's, its text starting where that
/// quote's does; a quote in a list item draws its bar at the start of the
/// item's marker column, its text where the item's is. A quote's room,
/// `--room`, is what lies left of its text: its bar and gap while it
/// indents, else the column it stopped in, which the quotes in it share. A
/// list in a quote hangs its markers into that room, so where the quote
/// still indents they stay clear of its bar. An item marked `opens` draws
/// no marker, which would be drawn on its outer item's.
const _deepCss =
    '.md li>ul.deep,.md li>ol.deep{padding-left:0}'
    '.md blockquote>ul.deep,.md blockquote>ol.deep{'
    'padding-left:calc(${_listIndent}px - var(--room,${_quoteInset}px))}'
    '.md blockquote>blockquote.deep{'
    'margin-left:calc(-1 * var(--room,${_quoteInset}px));'
    'padding-left:calc(var(--room,${_quoteInset}px) - ${_quoteBar}px)}'
    '.md li>blockquote.deep{--room:${_listIndent}px;'
    'margin-left:-${_listIndent}px;'
    'padding-left:${_listIndent - _quoteBar}px}'
    '.md li.opens{list-style-type:none}';
