import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as m;
import 'package:markdown_widget/markdown_widget.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell.dart';
import '../../domain/search/search.dart';
import '../../l10n/app_localizations.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../app_icons.dart';
import '../content_palette.dart';
import '../text/flag_text.dart';
import '../tokens.dart';
import 'app_picker_sheet.dart';
import 'app_text_context_menu.dart';
import 'copy_button.dart';
import 'markdown_patch.dart';
import 'markdown_remote_content.dart';
import 'reaching_target.dart';
import 'text_search.dart';
import 'top_bar.dart';

/// A zero-width space, as markdown_patch.dart's CJK repair writes it.
const _zwsp = '\u200B';

/// The bundled monospace font for all code (blocks + inline). Droid Sans Mono
/// (Apache-2.0) is shipped as an asset (see pubspec `fonts:`), so it renders
/// identically on every platform regardless of what the OS has installed; we
/// fall back to the platform `monospace` alias only if the asset fails to load.
const _codeFont = 'DroidSansMono';
const _codeFallback = ['monospace'];

/// Lines a folded chat code block shows before "Show all".
const _previewLines = 10;

/// The code panel "Show all" opens reaches up to this far below the bottom
/// of the top bar (on Chat, its model line): a long block wants most of the
/// screen, while the whole bar stays in sight above it, on a phone and a
/// desktop alike.
const _codePanelGap = AppSpacing.sm;

/// ...and this much of the width of the text panel the block is read in (the
/// chat's message list), centred over it. On a narrow screen (the shell's
/// compact layout) it takes that panel's full width instead.
const _codePanelWidthFraction = 0.88;

/// Padding around a code block's lines, shared by the line-number gutter in
/// the panel so each number sits level with its line.
const _codePadding = EdgeInsets.fromLTRB(14, 10, 14, 12);

/// The room above and below each block of a reply (markdown_widget's own),
/// so two paragraphs are 16 px apart; a quote's or a list item's paragraphs
/// too ([_blocks]).
const _linesMargin = EdgeInsets.symmetric(vertical: AppSpacing.sm);

/// Renders assistant markdown (chat) with:
///  - GitHub-flavoured markdown: headings, lists, task lists, tables, quotes.
///  - Syntax-highlighted code blocks + styled inline code (custom theme/font).
///  - LaTeX math (`$inline$`, `$$block$$`) via flutter_math_fork.
///  - Web-search citation badges: `[2]`, `[3, 5]` and `[3-5]` → circled
///    numbers (one circle for each number named, a range's included).
///  - Native text selection / partial copy (markdown_widget `selectable`).
///  - Under a [SearchHighlight], the search's matches numbered and marked;
///    [markdownSearchCount] counts the same ones.
///
/// [fontSize] is the size of its prose; the whole tree scales from it, except
/// headings, which follow the app's Text size (see [_headingStyle]).
class AppMarkdown extends StatelessWidget {
  const AppMarkdown({
    super.key,
    required this.data,
    required this.fontSize,
    this.citations = const {},
    this.onWordTap,
    this.wordMarkers = false,
    this.textColor,
    this.collapsibleCodeBlocks = false,
    this.selectable = true,
  });

  final String data;
  final double fontSize;

  /// Tints prose, for a block that should read as distinct from a normal reply —
  /// the reasoning panel, which is accent-coloured. Null keeps the theme's own
  /// colour, which is what a normal answer wants.
  final Color? textColor;

  /// Global citation number → source. When a `[n]` badge's number is present
  /// here, the badge becomes tappable and opens the source URL.
  final Map<int, Citation> citations;
  final ValueChanged<String>? onWordTap;

  /// Whether `[[word]]` is read as Lookup's marker of a word to look up,
  /// drawn as the word alone (tappable with [onWordTap], which implies it).
  /// Only Lookup's own results set it: in every other reply the brackets
  /// are the reply's own text, shown as typed, and `[[1]](url)` is a link
  /// whose text is [1] (owner, 2026-11-28, CHAT-57.9 A).
  final bool wordMarkers;
  final bool collapsibleCodeBlocks;

  /// False for markdown shown as a preview to pick from (the share screen's
  /// turns), where a tap picks rather than selects text.
  final bool selectable;

  @override
  Widget build(BuildContext context) =>
      _WordTaps(onWordTap: onWordTap, builder: _build);

  Widget _build(
    BuildContext context,
    _WordTapFor? wordTap,
    _WordTapFor linkTap,
    FocusNode selectionFocus,
  ) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final base = TextStyle(fontSize: fontSize, color: textColor);
    final baseConfig = dark
        ? MarkdownConfig.darkConfig
        : MarkdownConfig.defaultConfig;
    TextStyle heading(HeadingConfig config) =>
        _headingStyle(context, config.style);
    // Under a conversation search, the matches in the reply are numbered and
    // marked.
    final search = SearchHighlight.maybeOf(context);
    final block = MarkdownBlock(
      data: patchMarkdown(data),
      // Selectable under the app's own area below, for the app's menu (R9).
      selectable: false,
      generator: _generator(
        _Look(
          dark: dark,
          scheme: scheme,
          fontSize: fontSize,
          accent: context.appAccent,
          accentText: context.appAccentText,
          citations: citations,
          wordTap: wordTap,
          wordMarkers: wordMarkers || onWordTap != null,
          collapsibleCodeBlocks: collapsibleCodeBlocks,
          japaneseDocument: _isJapaneseDocument(data),
        ),
        search == null ? null : _Matches(search.query, current: search.current),
        linkTap,
        data,
      ),
      config: baseConfig.copy(
        configs: [
          PConfig(textStyle: base),
          H1Config(style: heading(baseConfig.h1)),
          H2Config(style: heading(baseConfig.h2)),
          H3Config(style: heading(baseConfig.h3)),
          H4Config(style: heading(baseConfig.h4)),
          H5Config(style: heading(baseConfig.h5)),
          H6Config(style: heading(baseConfig.h6)),
          // The package's default checkbox uses negative top padding when
          // prose is small (as in Share previews). Keep it inline at text size.
          CheckBoxConfig(
            builder: (checked) => Semantics(
              checked: checked,
              enabled: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(
                  checked ? AppIcons.squareCheckOn : AppIcons.squareCheckOff,
                  size: fontSize,
                  color: textColor,
                ),
              ),
            ),
          ),
          LinkConfig(onTap: (url) => openMarkdownLink(context, url)),
          ImgConfig(
            builder: (url, attributes) {
              final uri = Uri.tryParse(url);
              if (uri?.scheme == 'http' || uri?.scheme == 'https') {
                return MarkdownRemoteImage(
                  url: url,
                  alt: attributes['alt'] ?? '',
                );
              }
              return Text(attributes['alt'] ?? '');
            },
          ),
          // Roomy cell padding and a border; the wrapper sizes the columns
          // ([_ReplyTable]): the reply's full width shared out when the
          // words fit, else the content's width, scrolling sideways.
          TableConfig(
            defaultColumnWidth: const FlexColumnWidth(),
            headPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 10,
            ),
            bodyPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 10,
            ),
            // The code blocks' 8 px outer corners; the inner grid lines are
            // unchanged (owner, 2026-11-15, R7 A).
            border: TableBorder.all(
              color: scheme.outlineVariant,
              borderRadius: BorderRadius.circular(8),
            ),
            // A selection copies each row on a line of its own, a tab
            // between its cells. Its words stay whole at their full size: a
            // table whose words can't all fit the reply scrolls sideways in
            // its own box, as a code block does (owner, 2026-11-30,
            // CHAT-59 A).
            wrapper: (table) => table is Table && table.children.isNotEmpty
                ? _ReplyTable(table: table)
                : _BlockLines(
                    child: SizedBox(width: double.infinity, child: table),
                  ),
          ),
        ],
      ),
    );
    return selectable
        ? SelectionArea(
            // Not a Tab stop: Tab goes to the reply's links and badges
            // instead, which it drew nothing for and opened nothing from
            // (owner, 2026-11-25, XC-70.14 A).
            focusNode: selectionFocus,
            contextMenuBuilder: appSelectionContextMenu,
            child: _BlockLines(root: true, child: block),
          )
        : block;
  }
}

/// A reply's table, in a box of its own that scrolls sideways when its
/// words can't all fit the reply's width, as a code block does (owner,
/// 2026-11-30, CHAT-59 A): its columns take the widths
/// [_replyColumnWidths] gives at the width the box is laid out in.
class _ReplyTable extends SingleChildRenderObjectWidget {
  _ReplyTable({required Table table}) : this._(table, _TableRoom());

  _ReplyTable._(Table table, _TableRoom room)
    : _room = room,
      super(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          // Inside the scroll, as a code block's lines are: the scroll's
          // own selection container copies what this one gives.
          child: _BlockLines(
            columns: _columnsOf(table),
            child: Table(
              columnWidths: {
                for (var x = 0; x < _columnsOf(table); x++)
                  x: _ReplyColumnWidth(room, x),
              },
              textDirection: table.textDirection,
              border: table.border,
              defaultVerticalAlignment: table.defaultVerticalAlignment,
              textBaseline: table.textBaseline,
              children: table.children,
            ),
          ),
        ),
      );

  final _TableRoom _room;

  static int _columnsOf(Table table) =>
      table.children.isEmpty ? 0 : table.children.first.children.length;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReplyTable(_room);

  @override
  void updateRenderObject(BuildContext context, _RenderReplyTable render) =>
      render.room = _room;
}

/// The width a reply's table is laid out in, for its columns to read.
class _TableRoom {
  double width = double.infinity;
}

/// Column [column] of a reply's table, as wide as [_replyColumnWidths]
/// gives it at [room]'s width.
class _ReplyColumnWidth extends TableColumnWidth {
  const _ReplyColumnWidth(this.room, this.column);
  final _TableRoom room;
  final int column;

  double _width(Iterable<RenderBox> cells) {
    final table = cells.firstOrNull?.parent;
    if (table is! RenderTable) return 0;
    final widths = _replyColumnWidths(table, room.width);
    return column < widths.length ? widths[column] : 0;
  }

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      _width(cells);

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      _width(cells);
}

/// The widths of [table]'s columns in a reply [room] wide. When the widest
/// word of every column fits the room together, the table is the room's
/// width: its columns share it equally, as they always did, but a column
/// whose widest word is wider than its share takes that word's width and
/// the others share the rest, so no word is split. When they don't fit,
/// each column is as wide as its content, at least its widest word and at
/// most 60% of the room, a longer cell wrapping between words, and the
/// table scrolls sideways (owner, 2026-11-30, CHAT-59 A). A cell's widths
/// include its padding.
List<double> _replyColumnWidths(RenderTable table, double room) {
  final words = <double>[];
  final content = <double>[];
  for (var x = 0; x < table.columns; x++) {
    var word = 0.0;
    var whole = 0.0;
    for (final cell in table.column(x)) {
      word = math.max(word, _widestWord(cell));
      whole = math.max(whole, cell.getMaxIntrinsicWidth(double.infinity));
    }
    words.add(word);
    content.add(whole);
  }
  if (!room.isFinite) return content;
  if (words.fold(0.0, (a, b) => a + b) > room) {
    return [
      for (var x = 0; x < words.length; x++)
        math.max(words[x], math.min(content[x], room * 0.6)),
    ];
  }
  final widths = List<double?>.filled(words.length, null);
  var left = room;
  var open = words.length;
  for (var fixed = true; fixed && open > 0;) {
    fixed = false;
    final share = left / open;
    for (var x = 0; x < words.length; x++) {
      if (widths[x] == null && words[x] > share) {
        widths[x] = words[x];
        left -= words[x];
        open--;
        fixed = true;
      }
    }
  }
  // Rounded down to 1/64 px, so the columns never add up to a hair more
  // than the room, which would let the box scroll by it.
  final share = open == 0 ? 0.0 : (left / open * 64).floorToDouble() / 64;
  return [for (final width in widths) width ?? share];
}

/// The widest piece of [cell] a line can't break inside, its padding
/// included. Flutter measures a text's least width between its spaces, so
/// Chinese or Japanese with no space reads there as one piece, though a line
/// breaks between any two of their letters (owner, 2026-11-10, XC-45.12): a
/// table of them looked too wide to fit and scrolled. In such a text each of
/// those letters, and each run of other letters between them and the
/// spaces, is measured in its own style.
double _widestWord(RenderBox cell) {
  final least = cell.getMinIntrinsicWidth(double.infinity);
  final paragraph = _paragraphIn(cell);
  if (paragraph == null) return least;
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  // A picture or chip in the text has no width a painter can measure.
  if (!_breaksAnywhere.hasMatch(text) || text.contains('\uFFFC')) {
    return least;
  }
  final cached = _widestPieces[paragraph];
  final double widest;
  if (cached != null &&
      identical(cached.text, paragraph.text) &&
      cached.scaler == paragraph.textScaler) {
    widest = cached.width;
  } else {
    var width = 0.0;
    for (final piece in _unbrokenPiece.allMatches(text)) {
      final painter = TextPainter(
        text: _styledPiece(paragraph.text, piece.start, piece.end),
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        locale: paragraph.locale,
      )..layout();
      width = math.max(width, painter.width);
      painter.dispose();
    }
    widest = width;
    _widestPieces[paragraph] = (
      text: paragraph.text,
      scaler: paragraph.textScaler,
      width: widest,
    );
  }
  final padding = least - paragraph.getMinIntrinsicWidth(double.infinity);
  return math.min(least, padding + widest);
}

/// Letters a line may break between, no space needed: Han, kana and their
/// punctuation.
const _anywhereLetters =
    r'\u3000-\u303F\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF'
    r'\uFF00-\uFFEF';
final _breaksAnywhere = RegExp('[$_anywhereLetters]');

/// One such letter, or a run of other letters up to a space or one of them.
final _unbrokenPiece = RegExp('[$_anywhereLetters]|[^\\s$_anywhereLetters]+');

/// [_widestWord]'s measure of a paragraph's text, kept while its text and
/// text size stay the same.
final _widestPieces =
    Expando<({InlineSpan text, TextScaler scaler, double width})>();

/// The first paragraph in [box], itself included, that holds text: a
/// paragraph holding only another, as a markdown block's text holds its
/// own, is passed through.
RenderParagraph? _paragraphIn(RenderObject box) {
  if (box is RenderParagraph &&
      box.text.toPlainText(includeSemanticsLabels: false) != '\uFFFC') {
    return box;
  }
  RenderParagraph? found;
  box.visitChildren((child) => found ??= _paragraphIn(child));
  return found;
}

/// The characters [start] to [end] of [root]'s text, each in the style it
/// is drawn in.
TextSpan _styledPiece(InlineSpan root, int start, int end) {
  final parts = <TextSpan>[];
  var at = 0;
  void visit(InlineSpan span, TextStyle? inherited) {
    final style = inherited?.merge(span.style) ?? span.style;
    if (span is! TextSpan) {
      at += 1;
      return;
    }
    final text = span.text ?? '';
    final from = math.max(start, at);
    final to = math.min(end, at + text.length);
    if (from < to) {
      parts.add(
        TextSpan(text: text.substring(from - at, to - at), style: style),
      );
    }
    at += text.length;
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, style);
    }
  }

  visit(root, null);
  return TextSpan(children: parts);
}

/// Lays a reply's table out in the reply's width and lets its columns know
/// that width ([_TableRoom]), laying the table out again when it changes:
/// inside its sideways scroll the table itself is given no width. Its
/// intrinsic widths are none, as the full-width table's were.
class _RenderReplyTable extends RenderProxyBox {
  _RenderReplyTable(this._room);

  _TableRoom _room;
  set room(_TableRoom value) {
    if (identical(value, _room)) return;
    value.width = _room.width;
    _room = value;
    markNeedsLayout();
  }

  RenderTable? _table(RenderObject from) {
    RenderTable? found;
    from.visitChildren((child) {
      found ??= child is RenderTable ? child : _table(child);
    });
    return found;
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) => 0;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final height = child?.getDryLayout(constraints).height ?? 0;
    return constraints.constrain(Size(constraints.maxWidth, height));
  }

  @override
  void performLayout() {
    final child = this.child!;
    final width = constraints.maxWidth;
    if (_room.width != width) {
      invokeLayoutCallback<BoxConstraints>((_) {
        _room.width = width;
        _table(child)?.markNeedsLayout();
      });
    }
    child.layout(constraints, parentUsesSize: true);
    size = constraints.constrain(
      Size(width.isFinite ? width : child.size.width, child.size.height),
    );
  }
}

/// The reply's blocks under one selection whose copied text starts a new
/// line where a selected block does (a paragraph, a heading, each line of a
/// code block), which the selection's own copy ran together (CHAT-38 line
/// 4); and, inside a table or a list, where a row or an item does, which
/// the text holding the table or the list ran together (CHAT-51 line 2).
/// Around a table of [columns] columns, the cells of a row are copied with a
/// tab between them, one more for each empty cell they skip (owner,
/// 2026-11-19, CHAT-51.2 A). Under no selection it adds nothing.
class _BlockLines extends StatefulWidget {
  const _BlockLines({required this.child, this.columns, this.root = false});
  final Widget child;
  final int? columns;

  /// Whether this is the reply's own, which a copy is taken from: a copy of
  /// more than one line takes its list items' bullets and numbers, and a
  /// word or a line alone none ([_CopyMarker]).
  final bool root;

  @override
  State<_BlockLines> createState() => _BlockLinesState();
}

class _BlockLinesState extends State<_BlockLines> {
  late final _delegate = _BlockLinesDelegate(
    () => widget.columns,
    () => context.findRenderObject(),
    root: widget.root,
  );

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionContainer.maybeOf(context) == null
      ? widget.child
      : SelectionContainer(delegate: _delegate, child: widget.child);
}

/// The selection's own delegate, whose copied text puts a line break before
/// a selected piece that starts below the one before it. Pieces on one line
/// (a paragraph's inline code or link) stay together, except a table's
/// cells, which take a tab between them for each column they are apart; a
/// row's first cell takes one for each column before it.
class _BlockLinesDelegate extends StaticSelectionContainerDelegate {
  _BlockLinesDelegate(this._columns, this._box, {this.root = false});

  /// The table's columns, null when this is no table.
  final int? Function() _columns;

  /// What the table is drawn in, the table itself or a box holding it.
  final RenderObject? Function() _box;

  /// See [_BlockLines.root].
  final bool root;

  /// While the reply's selection takes a copy: what starts a line in it,
  /// unless the copy or a line starts there. A block drawn inside a text (a
  /// quote's list, a list item's code, table or quote) is copied on lines of
  /// its own, though the text holding it ran it on. A character the copy's
  /// own text does not hold, so the reply's text never reads as one.
  static String? _lineStart;

  /// While the reply's selection takes a copy: the copy's own, in which
  /// each delegate works out where its selection runs once ([getSelection]).
  static Object? _copy;

  /// The copy [_range] was worked out in.
  Object? _rangeIn;
  SelectedContentRange? _range;

  /// Where the selection runs in what this delegate holds; in a copy, worked
  /// out once and given again, as it does not change while the copy is taken.
  ///
  /// Each list item's copy asks where its selection runs ([_CopyMarker]),
  /// and Flutter's delegate asks a lone selectable under it twice (where its
  /// selection runs, then which way). Each level of a nested list stacks
  /// three delegates holding a lone selectable (the list's, the item's and
  /// the outer of the two its text is drawn in), so each level under an
  /// item made it ask eight times as often: Select all and Copy took 2
  /// seconds on a list nested 8 deep and over 2 minutes on one nested 10
  /// deep. Every level of a list or a quote holds one of these, which
  /// answers the levels above it from what it worked out, so a copy of a
  /// list nested 20 deep takes milliseconds.
  @override
  SelectedContentRange? getSelection() {
    final copy = _copy;
    if (copy == null) return super.getSelection();
    if (!identical(_rangeIn, copy)) {
      _range = super.getSelection();
      _rangeIn = copy;
    }
    return _range;
  }

  @override
  SelectedContent? getSelectedContent() {
    if (!root) {
      final content = _content();
      final lineStart = _lineStart;
      return content == null || content.plainText.isEmpty || lineStart == null
          ? content
          : SelectedContent(plainText: '$lineStart${content.plainText}');
    }
    try {
      _copy = Object();
      final text = _content()?.plainText;
      if (text == null) return null;
      _lineStart = _absentFrom(text);
      // The zero-width spaces the CJK emphasis repair puts beside a bold or
      // italic span are no part of what the reply says (CHAT-51 line 4):
      // search's text drops them too.
      final line = _lines(_content()!.plainText).replaceAll(_zwsp, '');
      if (!line.contains('\n')) return SelectedContent(plainText: line);
      // A copy of more than one line takes its list items' bullets and
      // numbers, and a table's empty leading cells.
      _CopyMarker._marked = true;
      return SelectedContent(
        plainText: _lines(_content()!.plainText).replaceAll(_zwsp, ''),
      );
    } finally {
      _copy = null;
      _lineStart = null;
      _CopyMarker._marked = false;
    }
  }

  /// A private-use character [text] does not hold.
  static String _absentFrom(String text) {
    var code = 0xE000;
    while (text.contains(String.fromCharCode(code))) {
      code++;
    }
    return String.fromCharCode(code);
  }

  /// [text] with each [_lineStart] a line break, or nothing at the start of
  /// the copy or of a line.
  static String _lines(String text) {
    final lineStart = RegExp.escape(_lineStart!);
    return text
        .replaceAllMapped(RegExp('(^|\n)(?:$lineStart)+'), (match) => match[1]!)
        .replaceAll(RegExp('(?:$lineStart)+'), '\n');
  }

  SelectedContent? _content() {
    final text = StringBuffer();
    Rect? last;
    int? lastColumn;
    var any = false;
    var touched = false;
    for (final selectable in selectables) {
      final content = selectable.getSelectedContent();
      if (content == null) continue;
      // A piece the selection only touches gives no text, and takes no line
      // break or tab: a cell, or the block before a selection's start. A
      // first drag from the start of a list item's or a quote's paragraph
      // to the margin left of a quote under it leaves an empty selection at
      // the end of the block before them, which put a line break before the
      // copy.
      if (content.plainText.isEmpty) {
        touched = true;
        continue;
      }
      final rect = _onScreen(selectable);
      final column = rect == null ? null : _column(rect);
      // In a copy of more than one line, a table's first cell copied keeps
      // the empty cells before it in its row; a cell with text there was
      // left out, and takes none.
      if (!any &&
          _CopyMarker._marked &&
          column != null &&
          column > 0 &&
          !_textBefore(rect!)) {
        text.write('\t' * column);
      }
      if (any && last != null && rect != null) {
        if (rect.top >= last.bottom - 1) {
          text
            ..write('\n')
            ..write('\t' * (column ?? 0));
        } else if (column != null && lastColumn != null) {
          text.write('\t' * math.max(1, column - lastColumn));
        }
      }
      text.write(content.plainText);
      any = true;
      last = rect ?? last;
      lastColumn = column ?? lastColumn;
    }
    if (any) return SelectedContent(plainText: text.toString());
    // Nothing but touched pieces: an empty copy, as Flutter's own.
    return touched ? const SelectedContent(plainText: '') : null;
  }

  @override
  void didChangeSelectables() {
    super.didChangeSelectables();
    _registerNow();
  }

  /// Whether a cell left of the one at [rect], in its row, holds text.
  bool _textBefore(Rect rect) {
    final column = _column(rect)!;
    for (final other in selectables) {
      final box = _onScreen(other);
      if (box == null || other.contentLength == 0) continue;
      final before = _column(box);
      if (before != null &&
          before < column &&
          box.top < rect.bottom - 1 &&
          rect.top < box.bottom - 1) {
        return true;
      }
    }
    return false;
  }

  /// The table column a cell drawn at [rect] is in: the last whose left
  /// edge is left of its centre, as the columns are as wide as their words
  /// need, not shares of one width (CHAT-59 A).
  int? _column(Rect rect) {
    final columns = _columns();
    final table = _tableIn(_box());
    if (columns == null || table == null || !table.hasSize) return null;
    var column = 0;
    for (var x = 0; x < math.min(columns, table.columns); x++) {
      final cell = table.column(x).firstOrNull;
      if (cell == null || !cell.hasSize) continue;
      if (cell.localToGlobal(Offset.zero).dx <= rect.center.dx) column = x;
    }
    return column;
  }

  /// The table at or under [box].
  static RenderTable? _tableIn(RenderObject? box) {
    if (box == null || box is RenderTable) return box as RenderTable?;
    RenderTable? found;
    box.visitChildren((child) => found ??= _tableIn(child));
    return found;
  }

  static Rect? _onScreen(Selectable selectable) {
    final boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return null;
    return MatrixUtils.transformRect(
      selectable.getTransformTo(null),
      boxes.reduce((a, b) => a.expandToInclude(b)),
    );
  }
}

/// A Markdown heading's [style] at the app's Text size: markdown_widget's
/// sizes (32, 24, 20 and 16 px) at the default Text size, and in that ratio
/// to it at any other, as the theme's own text roles are. A preview or
/// reasoning panel that sets its prose smaller keeps them as large.
TextStyle _headingStyle(BuildContext context, TextStyle style) =>
    style.copyWith(
      fontSize:
          style.fontSize! *
          AppTypography.scaled(context, 1) /
          UiTextSizeNotifier.defaultSize,
    );

/// How many matches of [query] an [AppMarkdown] showing [data] marks, and so
/// how many a search through it counts: each one in text on screen (prose,
/// link text, inline code, a code block's lines), none in what is not shown
/// as text (link addresses, citation numbers, math). The lines a folded code
/// block hides count once together, however many matches they hold. Pass the
/// [collapsibleCodeBlocks], [citationNumbers] and [wordMarkers] of the
/// AppMarkdown that shows [data].
int markdownSearchCount(
  String data,
  String query, {
  bool collapsibleCodeBlocks = false,
  Set<int> citationNumbers = const {},
  bool wordMarkers = false,
}) {
  if (query.isEmpty) return 0;
  return markdownSearchText(
    data,
    collapsibleCodeBlocks: collapsibleCodeBlocks,
    citationNumbers: citationNumbers,
    wordMarkers: wordMarkers,
  ).count(query);
}

/// Query-independent text runs, with folded code kept as one searchable group.
SearchText markdownSearchText(
  String data, {
  bool collapsibleCodeBlocks = false,
  Set<int> citationNumbers = const {},
  bool wordMarkers = false,
}) {
  final document = m.Document(
    extensionSet: m.ExtensionSet.none,
    blockSyntaxes: replyBlockSyntaxes(m.ExtensionSet.gitHubFlavored),
    encodeHtml: false,
    inlineSyntaxes: [
      _LatexSyntax(),
      _CitationSyntax(citationNumbers),
      if (wordMarkers) _WordTapSyntax(),
      ...m.ExtensionSet.gitHubFlavored.inlineSyntaxes,
      UnbrokenRunSyntax(),
    ],
  );
  final runs = <String>[];
  final folded = <String>[];
  var inline = StringBuffer();
  void flush() {
    if (inline.isNotEmpty) runs.add(inline.toString().replaceAll('\u200B', ''));
    inline = StringBuffer();
  }

  void visit(m.Node node) {
    if (node is m.Text) {
      inline.write(node.text);
      return;
    }
    if (node is! m.Element) return;
    switch (node.tag) {
      case _latexTag:
      case _citationTag:
      case 'img':
      case 'input':
      case 'hr':
        flush();
      case _wordTapTag:
      case 'code':
        flush();
        runs.add(node.textContent);
      case 'pre':
        flush();
        final lines = _codeLines(node.textContent);
        final shown = collapsibleCodeBlocks && lines.length > _previewLines
            ? _previewLines
            : lines.length;
        runs.addAll(lines.take(shown));
        if (shown < lines.length) folded.add(lines.skip(shown).join('\n'));
      case 'strong':
      case 'em':
      case 'del':
      case 'a':
        for (final child in node.children ?? const <m.Node>[]) {
          visit(child);
        }
      case 'br':
        flush();
      default:
        flush();
        for (final child in node.children ?? const <m.Node>[]) {
          visit(child);
        }
        flush();
    }
  }

  return replyOrTyped(() {
    for (final node in document.parseLines(
      patchMarkdown(data).split(WidgetVisitor.defaultSplitRegExp),
    )) {
      visit(node);
      flush();
    }
    return SearchText(runs, folded: folded);
  }, () => SearchText([data.replaceAll('\u200B', '')]));
}

/// What [AppMarkdown] draws a document's nodes with.
class _Look {
  _Look({
    required this.dark,
    required this.scheme,
    required this.fontSize,
    required this.accent,
    required this.accentText,
    required this.citations,
    required this.wordTap,
    required this.wordMarkers,
    required this.collapsibleCodeBlocks,
    required this.japaneseDocument,
  }) : drawing = true;

  final bool dark;
  final ColorScheme scheme;
  final double fontSize;
  final Color accent;

  /// The ink of the `[n]` badges and tappable words: the accent fill reads
  /// below 4.5:1 on a badge's tint and on Lookup's dark card (XC-45.1).
  final Color accentText;

  /// Global citation number → source, for the `[n]` badges.
  final Map<int, Citation> citations;

  /// The tappable words' recognizers; null when words aren't tappable.
  final _WordTapFor? wordTap;

  /// Whether `[[word]]` is read as Lookup's marker ([AppMarkdown.wordMarkers]).
  final bool wordMarkers;
  final bool collapsibleCodeBlocks;
  final bool japaneseDocument;

  /// False when counting: math, which holds no matches, is then not parsed.
  final bool drawing;

  /// Fenced code blocks: highlighting uses a COLOR-ONLY theme so keywords
  /// differ only in color — never a bigger/bolder font. The code panel gets
  /// this config too, so it highlights exactly as the block.
  late final PreConfig code = () {
    final style = _codeTextStyle(fontSize);
    final theme = CodeHighlightPalette.theme(dark: dark);
    return PreConfig(
      theme: theme,
      textStyle: style,
      // markdown_widget merges [textStyle] only into tokens the highlighter
      // recognised; identifiers, operators and spaces fell back to the
      // surrounding prose font and size. Giving unmatched tokens the same
      // style keeps every character of a code block in one font and size,
      // so highlighting is by color alone.
      styleNotMatched: style.copyWith(color: theme['root']?.color),
    );
  }();
}

/// The generator drawing the document with its search matches, if any.
MarkdownGenerator _generator(
  _Look look,
  _Matches? matches,
  _WordTapFor linkTap,
  String typed,
) => _ReplyGenerator(
  typed: typed,
  fontSize: look.fontSize,
  matches: matches,
  linesMargin: _linesMargin,
  // GitHub's extensions, as markdownSearchText parses with them.
  extensionSet: m.ExtensionSet.none,
  blockSyntaxList: replyBlockSyntaxes(m.ExtensionSet.gitHubFlavored),
  inlineSyntaxList: [
    _LatexSyntax(),
    _CitationSyntax(look.citations.keys.toSet()),
    if (look.wordMarkers) _WordTapSyntax(),
    ...m.ExtensionSet.gitHubFlavored.inlineSyntaxes,
    UnbrokenRunSyntax(),
  ],
  // Every block's text scaled by the OS text size once (see [_ScaledOnce]).
  richTextBuilder: (span) => _ScaledOnce(span, fontSize: look.fontSize),
  // Shape flag emoji (regional-indicator runs) in the bundled flag font
  // wherever they appear in prose, since a fontFamilyFallback never fires
  // for them (the system font already has letter-shaped RI glyphs); and
  // mark search matches.
  textGenerator: (node, config, visitor) {
    final text = node.textContent;
    final marked = matches != null;
    return marked || _hasRegionalIndicator(text) || _cjkRun.hasMatch(text)
        ? _TextRunNode(
            text,
            marked ? matches : null,
            visitor,
            look.japaneseDocument,
          )
        : null;
  },
  generators: [
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.a.name,
      generator: (e, config, visitor) =>
          _OwnedLinkNode(e.attributes, config.a, linkTap),
    ),
    _latexGenerator(look),
    _citationGenerator(look),
    _wordTapGenerator(look, matches),
    // Code blocks: "bordered light" chrome, folded in chat, with their
    // matches marked (see [_CodeBlockNode]).
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.pre.name,
      generator: (e, config, visitor) =>
          _CodeBlockNode(e, look, matches, visitor),
    ),
    // Inline code: minimal (option E) — no fill, thin border + muted
    // monospace, consistent with the bordered code-block chrome. Rendered
    // as a WidgetSpan chip since CodeConfig only allows a TextStyle.
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.code.name,
      generator: (e, config, visitor) =>
          _InlineCodeNode(e.textContent, look, matches, visitor),
    ),
    // Center every table cell (header cells are centered by default, but
    // body cells are left-aligned unless the source uses `:---:`). This
    // forces centered body + header cells regardless of the markdown.
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.td.name,
      generator: (e, config, visitor) => _CenteredCellNode(),
    ),
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.th.name,
      generator: (e, config, visitor) => _CenteredCellNode(),
    ),
    // Quotes: copied on lines of their own inside a list item.
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.blockquote.name,
      generator: (e, config, visitor) =>
          _QuoteLinesNode(config.blockquote, visitor),
    ),
    // Lists: each item copied on a line of its own (see [_ListLinesNode]).
    for (final tag in [MarkdownTag.ul.name, MarkdownTag.ol.name])
      SpanNodeGeneratorWithTag(
        tag: tag,
        generator: (e, config, visitor) =>
            _ListLinesNode(e.tag, e.attributes, config.li, visitor),
      ),
    // Numbered items: the number a bullet's gap before the text.
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.li.name,
      generator: (e, config, visitor) => _ListItemNode(config, visitor),
    ),
    // Rules: drawn as markdown_widget draws them (see [_RuleNode]).
    SpanNodeGeneratorWithTag(
      tag: MarkdownTag.hr.name,
      generator: (e, config, visitor) => _RuleNode(config.hr),
    ),
  ],
);

/// markdown_widget's generator, except that a reply the markdown package
/// throws on, for any reason, is drawn as [typed]: one paragraph in the
/// reply's prose style, which the reply's selection takes as any other
/// (owner, 2026-11-19, Markdown family A).
class _ReplyGenerator extends MarkdownGenerator {
  _ReplyGenerator({
    required this.typed,
    required this.fontSize,
    required this.matches,
    super.linesMargin,
    super.extensionSet,
    super.blockSyntaxList,
    super.inlineSyntaxList,
    super.richTextBuilder,
    super.textGenerator,
    super.generators,
  });

  final String typed;
  final double fontSize;

  /// The search's matches, marked on [typed] as on a reply's text.
  final _Matches? matches;

  @override
  List<Widget> buildWidgets(
    String data, {
    ValueCallback<List<Toc>>? onTocList,
    MarkdownConfig? config,
  }) => replyOrTyped(
    () => super.buildWidgets(data, onTocList: onTocList, config: config),
    () => [
      Padding(
        padding: linesMargin,
        child: _ScaledOnce(
          TextSpan(
            style: (config ?? MarkdownConfig.defaultConfig).p.textStyle,
            children: _typedSpans(typed.replaceAll('\u200B', '')),
          ),
          fontSize: fontSize,
        ),
      ),
    ],
  );

  /// [text], the search's matches in it marked and numbered from the first,
  /// as markdownSearchText's typed text counts them.
  List<InlineSpan> _typedSpans(String text) {
    final matches = this.matches;
    if (matches == null) return [TextSpan(text: text)];
    return markMatches(
      text,
      matches.pattern,
      first: 0,
      current: matches.current,
      spansOf: (run) => [TextSpan(text: run)],
    );
  }
}

/// A `---` rule: markdown_widget's [HrNode], its [HrConfig] height and colour
/// across the line, as a decoration rather than a coloured box, so a reader
/// of what a reply draws (the share screen's fade, CHAT-35 line 1) sees it as
/// drawn. The same pixels.
class _RuleNode extends SpanNode {
  _RuleNode(this.config);
  final HrConfig config;

  @override
  InlineSpan build() => WidgetSpan(
    child: Container(
      height: config.height,
      decoration: BoxDecoration(color: config.color),
    ),
  );
}

/// Markdown's rich text, drawn at the OS text size once.
///
/// markdown_widget draws a list and each of its items, a heading, a quote, a
/// table and its cells as a [WidgetSpan] holding more rich text, and code
/// blocks, inline code, citations and math are widget spans too. Flutter
/// scales what a widget span holds by the OS text size of the text around it
/// (flutter/flutter#126962), so text in one that applied the OS size again
/// was drawn at its square, and a list item, two spans deep, at its cube.
/// The outermost text of each block applies it, and everything that text
/// holds is laid out unscaled and drawn scaled with it: a list item as large
/// as a paragraph.
///
/// A tooltip is drawn in the overlay, outside the text scaling its widget, so
/// its text is set at the OS size.
///
/// Flutter scales a widget span by the OS factor for the size of the text
/// around it, which is the outer text's own when no span sets one, so the
/// outer text takes the prose [fontSize] rather than the theme's body size:
/// under Android's non-linear scaling a list or quote in the Thinking
/// panel's smaller prose then grows as its paragraphs do (XC-50.10).
class _ScaledOnce extends StatelessWidget {
  const _ScaledOnce(this.span, {required this.fontSize});
  final InlineSpan span;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // Unscaled, or inside a markdown text that scales this one with its span.
    if (scaler == TextScaler.noScaling) {
      return _withLinkFocus(span, Text.rich(span));
    }
    final tooltips = TooltipTheme.of(context);
    final tip = tooltips.textStyle;
    final tipSize = tip?.fontSize;
    return MediaQuery.withNoTextScaling(
      child: TooltipTheme(
        // The app's theme sets the tooltip text, size included.
        data: tipSize == null
            ? tooltips
            : tooltips.copyWith(
                textStyle: tip!.copyWith(fontSize: scaler.scale(tipSize)),
              ),
        child: _withLinkFocus(
          span,
          Text.rich(
            span,
            textScaler: scaler,
            style: TextStyle(fontSize: fontSize),
          ),
        ),
      ),
    );
  }
}

/// A quote as markdown_widget draws it, inside a [_BlockLines], so that a
/// selection copies it on lines of its own inside a list item's text, and
/// each paragraph in it on a line of its own. What it holds is drawn as
/// [_blocks].
///
/// A quote nested in a quote or a list item stops indenting where its text
/// would get less than [_listTextEms] ems beside its bar, as a deep list
/// does ([_QuoteIndent]).
class _QuoteLinesNode extends BlockquoteNode {
  _QuoteLinesNode(super.config, super.visitor);

  @override
  InlineSpan build() {
    final holder = parent;
    // markdown_widget's quote: its margin, its bar and the padding the bar
    // starts.
    final bar = BoxDecoration(
      border: Border(
        left: BorderSide(color: config.sideColor, width: config.sideWith),
      ),
    );
    final padding = config.padding + bar.padding.resolve(TextDirection.ltr);
    return WidgetSpan(
      child: _BlockLines(
        child: Padding(
          padding: config.margin,
          child: _QuoteIndent(
            bar: bar,
            inset: padding.left,
            nested: holder is ListNode || holder is BlockquoteNode,
            itemColumn: holder is _ListItemNode ? holder._column : null,
            fontSize: visitor.config.p.textStyle.fontSize,
            child: Padding(
              padding: padding.copyWith(left: 0),
              child: _blocks(children, visitor),
            ),
          ),
        ),
      ),
    );
  }
}

/// A quote's [bar] and the [inset] its text starts at, laid out as
/// markdown_widget's quote while its text keeps [_listTextEms] ems. A
/// quote [nested] in a quote or a list item stops indenting where its text
/// would keep less: its text starts where the level above's does, as wide,
/// and its bar is drawn in the room left of that text, over the bar of the
/// quote it is in or at the start of the marker column of the item it is
/// in ([itemColumn]). A list in the quote hangs its markers into that room
/// ([_RenderHangingIndent]), so quotes, and lists and quotes nested in
/// turn, draw every level up to the nesting limit; in a 358 px reply they
/// kept their places for 10 levels, then drew a letter a line, and from the
/// 15th level only bars (owner, 2026-11-26, CHAT-51.9 mixed depths A).
class _QuoteIndent extends StatelessWidget {
  const _QuoteIndent({
    required this.bar,
    required this.inset,
    required this.nested,
    required this.itemColumn,
    required this.fontSize,
    required this.child,
  });

  final BoxDecoration bar;
  final double inset;
  final bool nested;

  /// The width of the marker column of the list item the quote is in, if
  /// any.
  final double Function(BuildContext context)? itemColumn;

  /// The reply's text size.
  final double? fontSize;
  final Widget child;

  @override
  Widget build(BuildContext context) => _QuoteIndentLayout(
    bar: bar,
    inset: inset,
    nested: nested,
    itemColumn: itemColumn?.call(context),
    minText:
        _listTextEms *
        (fontSize ??
            DefaultTextStyle.of(context).style.fontSize ??
            kDefaultFontSize),
    textDirection: Directionality.of(context),
    child: child,
  );
}

/// [_QuoteIndent]'s layout.
class _QuoteIndentLayout extends SingleChildRenderObjectWidget {
  const _QuoteIndentLayout({
    required this.bar,
    required this.inset,
    required this.nested,
    required this.itemColumn,
    required this.minText,
    required this.textDirection,
    required super.child,
  });
  final BoxDecoration bar;
  final double inset;
  final bool nested;
  final double? itemColumn;
  final double minText;
  final TextDirection textDirection;

  @override
  _RenderQuoteIndent createRenderObject(BuildContext context) =>
      _RenderQuoteIndent(
        bar,
        inset,
        nested,
        itemColumn,
        minText,
        textDirection,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderQuoteIndent renderObject,
  ) => renderObject
    ..bar = bar
    ..inset = inset
    ..nested = nested
    ..itemColumn = itemColumn
    ..minText = minText
    ..textDirection = textDirection;
}

class _RenderQuoteIndent extends RenderShiftedBox {
  _RenderQuoteIndent(
    this._bar,
    this._inset,
    this._nested,
    this._itemColumn,
    this._minText,
    this._textDirection,
  ) : super(null);

  BoxDecoration _bar;
  set bar(BoxDecoration value) {
    if (value == _bar) return;
    _painter?.dispose();
    _painter = null;
    _bar = value;
    markNeedsPaint();
  }

  double _inset;
  set inset(double value) {
    if (value == _inset) return;
    _inset = value;
    markNeedsLayout();
  }

  bool _nested;
  set nested(bool value) {
    if (value == _nested) return;
    _nested = value;
    markNeedsLayout();
  }

  double? _itemColumn;
  set itemColumn(double? value) {
    if (value == _itemColumn) return;
    _itemColumn = value;
    markNeedsLayout();
  }

  double _minText;
  set minText(double value) {
    if (value == _minText) return;
    _minText = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  BoxPainter? _painter;

  /// Whether the last layout drew the quote's text where the level above's
  /// starts, its bar in the room left of it.
  bool hung = false;

  /// The room left of the quote's text at the last layout, its bar's
  /// left edge to its text's start: the [_inset] where it indents, the room
  /// it hung into where it stopped. A list in it hangs into this room, and
  /// a quote in it hangs its bar over this one's.
  double room = 0;

  /// The room left of the level above's text that the quote would hang its
  /// bar in, where its text would keep less than [_minText]: the marker
  /// column of the item it is in, left to right (right to left, that column
  /// is past the text's other end, and the quote keeps its indent), or the
  /// room of the quote it is in. 0 where it indents.
  double _hangRoom(BoxConstraints constraints) {
    if (!_nested || constraints.maxWidth >= _inset + _minText) return 0;
    final itemColumn = _itemColumn;
    if (itemColumn != null) {
      return _textDirection == TextDirection.ltr ? itemColumn : 0;
    }
    return _nearestAbove<_RenderQuoteIndent>(this)?.room ?? 0;
  }

  /// The child's constraints where its text starts [textStart] in.
  BoxConstraints _inner(BoxConstraints constraints, double textStart) {
    final width = math.max(0.0, constraints.maxWidth - textStart);
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      minHeight: constraints.minHeight,
      maxHeight: constraints.maxHeight,
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _inset + (child?.getMinIntrinsicWidth(height) ?? 0);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _inset + (child?.getMaxIntrinsicWidth(height) ?? 0);

  @override
  double computeMinIntrinsicHeight(double width) =>
      child?.getMinIntrinsicHeight(math.max(0, width - _inset)) ?? 0;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      child?.getMaxIntrinsicHeight(math.max(0, width - _inset)) ?? 0;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final textStart = _hangRoom(constraints) > 0 ? 0.0 : _inset;
    final height =
        child?.getDryLayout(_inner(constraints, textStart)).height ?? 0;
    return constraints.constrain(Size(constraints.maxWidth, height));
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final textStart = _hangRoom(constraints) > 0 ? 0.0 : _inset;
    return child?.getDryBaseline(_inner(constraints, textStart), baseline);
  }

  @override
  void performLayout() {
    final hangRoom = _hangRoom(constraints);
    hung = hangRoom > 0;
    room = hung ? hangRoom : _inset;
    final textStart = hung ? 0.0 : _inset;
    final child = this.child;
    if (child == null) {
      size = constraints.constrain(Size(constraints.maxWidth, 0));
      return;
    }
    child.layout(_inner(constraints, textStart), parentUsesSize: true);
    (child.parentData! as BoxParentData).offset = Offset(textStart, 0);
    size = constraints.constrain(Size(constraints.maxWidth, child.size.height));
  }

  @override
  bool hitTestSelf(Offset position) =>
      _bar.hitTest(size, position, textDirection: _textDirection);

  @override
  void paint(PaintingContext context, Offset offset) {
    // The bar as markdown_widget's box drew it, at the quote's start or
    // where it hangs.
    (_painter ??= _bar.createBoxPainter(markNeedsPaint)).paint(
      context.canvas,
      offset - Offset(hung ? room : 0, 0),
      ImageConfiguration(size: size, textDirection: _textDirection),
    );
    super.paint(context, offset);
  }

  @override
  void detach() {
    _painter?.dispose();
    _painter = null;
    super.detach();
  }
}

/// The nearest render object of type [T] above [node].
T? _nearestAbove<T extends RenderObject>(RenderObject node) {
  for (var above = node.parent; above != null; above = above.parent) {
    if (above is T) return above;
  }
  return null;
}

/// What a quote or, for an [item], a list item holds ([nodes]), drawn as
/// blocks.
///
/// markdown_widget drew them as spans of one text with nothing between
/// them, so a paragraph after another block ran on from it, on its line
/// ("ends here.Its second paragraph."), and was copied so; and a list after
/// a paragraph in a quote was drawn beside it. Here each paragraph or
/// heading after the first block starts a block of its own, a text below
/// the one before it with a top-level paragraph's gap between them (16 px,
/// [_linesMargin]), and is copied on a line of its own (owner, 2026-11-26,
/// C). A list starts a line of its own: in an item after anything, as
/// markdown_widget started it; in a quote after a paragraph, a heading
/// drawn as text or a list, as a quote, code block, table, rule or larger
/// heading takes its whole line (a line break after one moved it 1/8 px).
///
/// A tight list's items hold no paragraphs (the parser unwraps them, as
/// CommonMark has it), so their text is drawn as before, as is a quote or
/// an item that holds one paragraph or heading, alone or with lists,
/// quotes, code or tables under it: one text, pixel for pixel. An item's
/// blocks are under a [_BlockLines] of their own, which copies each on a
/// line of its own; a quote's are under the quote's.
Widget _blocks(
  List<SpanNode> nodes,
  WidgetVisitor visitor, {
  bool item = false,
}) {
  final texts = <List<InlineSpan>>[[]];
  SpanNode? last;
  InlineSpan? lastSpan;
  for (final node in nodes) {
    final text = texts.last;
    if (text.isNotEmpty && (node is ParagraphNode || node is HeadingNode)) {
      texts.add([]);
    } else if (text.isNotEmpty &&
        node is UlOrOLNode &&
        (item || last is UlOrOLNode || lastSpan is! WidgetSpan)) {
      text.add(const TextSpan(text: '\n'));
    }
    texts.last.add(lastSpan = node.build());
    last = node;
  }
  Widget draw(List<InlineSpan> text) => ProxyRichText(
    TextSpan(children: text),
    richTextBuilder: visitor.richTextBuilder,
  );
  if (texts.length == 1) return draw(texts.single);
  final column = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (i, text) in texts.indexed) ...[
        if (i > 0) SizedBox(height: _linesMargin.vertical),
        draw(text),
      ],
    ],
  );
  return item ? _BlockLines(child: column) : column;
}

/// A list as markdown_widget draws it, inside a [_BlockLines], so that a
/// selection copies each item on a line of its own: the list's own text ran
/// them together (CHAT-51 line 2). Each item is copied after its bullet or
/// number, a nested one two spaces in for each level (owner, 2026-11-19,
/// CHAT-51.2 A); a task item's box is not copied.
class _ListLinesNode extends UlOrOLNode {
  _ListLinesNode(super.tag, super.attribute, super.config, super.visitor);

  @override
  InlineSpan build() => WidgetSpan(
    child: _BlockLines(
      // markdown_widget's own list, each item under its copied marker.
      child: Padding(
        padding: EdgeInsets.only(top: parent == null ? 0 : config.marginBottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final item in children)
              _CopyMarker(
                marker: _copyMarker(item),
                child: ProxyRichText(
                  item.build(),
                  richTextBuilder: visitor.richTextBuilder,
                ),
              ),
          ],
        ),
      ),
    ),
  );

  /// What a selection copies before [item]: its indent, and its bullet or
  /// number. The first item of a list that opens an item is drawn on that
  /// item's first line, after its marker, and is copied there with no indent
  /// of its own: "• • text" for `- - text`, which copied "•   • text".
  String _copyMarker(SpanNode item) {
    if (item is! ListNode) return '';
    final indent = _onMarkerLine(item) ? '' : '  ' * item.depth;
    if (item.isCheckbox) return indent;
    return '$indent${item.isOrdered ? '${item.index + 1}.' : '•'} ';
  }

  /// Whether [item] is this list's first and the list opens a list item,
  /// itself or in quotes that open it, so that [item] is drawn on that
  /// item's first line.
  bool _onMarkerLine(SpanNode item) {
    if (children.firstOrNull != item) return false;
    SpanNode block = this;
    var holder = parent;
    while (holder is BlockquoteNode && holder.children.firstOrNull == block) {
      block = holder;
      holder = holder.parent;
    }
    return holder is ListNode && holder.children.firstOrNull == block;
  }
}

/// A list item whose copied text starts with its [marker] when the
/// selection takes it from its start, in a copy of more than one line.
class _CopyMarker extends StatefulWidget {
  const _CopyMarker({required this.marker, required this.child});
  final String marker;
  final Widget child;

  /// Whether the reply's selection is taking a copy of more than one line.
  static bool _marked = false;

  @override
  State<_CopyMarker> createState() => _CopyMarkerState();
}

class _CopyMarkerState extends State<_CopyMarker> {
  late final _delegate = _CopyMarkerDelegate(() => widget.marker);

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionContainer.maybeOf(context) == null
      ? widget.child
      : SelectionContainer(delegate: _delegate, child: widget.child);
}

class _CopyMarkerDelegate extends StaticSelectionContainerDelegate {
  _CopyMarkerDelegate(this._marker);
  final String Function() _marker;

  /// Draws one more frame, in which this takes the item's text. The item
  /// is drawn as a row inside a text of its own, so when it opens with a
  /// block (a list, a quote, a code block) neither text holds anything but
  /// that block: the outer one joins this a frame after the block joined
  /// them, when nothing may ask for another. Until the app drew one for
  /// some other reason, a first drag in such an item selected nothing and
  /// copied nothing, and an item that three lists open was left out of
  /// Select all.
  @override
  void add(Selectable selectable) {
    super.add(selectable);
    _registerNow();
  }

  @override
  void didChangeSelectables() {
    super.didChangeSelectables();
    _registerNow();
  }

  /// The item's text after its marker when the selection takes the item
  /// from its start; a word or a part of it alone, without. An item the
  /// selection only touches gives no text, and no marker: a copy that ends
  /// at the start of an item, as Shift+Down and Shift+Home end one, ended
  /// with the item's bullet alone on its last line.
  @override
  SelectedContent? getSelectedContent() {
    final content = super.getSelectedContent();
    if (content == null || content.plainText.isEmpty || !_CopyMarker._marked) {
      return content;
    }
    final range = getSelection();
    if (range != null && math.min(range.startOffset, range.endOffset) > 0) {
      return content;
    }
    // A block the item opens with starts on the marker's line.
    final lineStart = _BlockLinesDelegate._lineStart;
    final text = lineStart == null
        ? content.plainText
        : content.plainText.replaceFirst(
            RegExp('^(?:${RegExp.escape(lineStart)})+'),
            '',
          );
    return SelectedContent(plainText: '${_marker()}$text');
  }
}

/// The side of markdown_widget's bullet dot, centred in the marker column.
const _bulletSize = 6.0;

/// A list item. In a numbered list its number ends the gap a bullet leaves
/// before its text, in a column as wide as the list's widest number needs,
/// so "10." keeps to one line and every item's text starts in one place;
/// markdown_widget right-aligned the number 1 px from the text, in a column
/// that wrapped a wider one. Bullet and task items are drawn as it draws them.
///
/// An item of a list nested in another item or in a quote stops indenting
/// where its text would get less than [_listTextEms] beside its marker
/// ([_ListIndent]), so no row of a deep list runs past the reply (CHAT-51
/// line 9).
///
/// What the item holds is drawn beside its marker as [_blocks], each
/// paragraph after the first a block of its own.
class _ListItemNode extends ListNode {
  _ListItemNode(super.config, super.visitor);

  /// The width of the column the item's marker is drawn in, set when the
  /// item is built, before what it holds: a quote in it hangs its bar in
  /// this column ([_QuoteIndent]).
  double Function(BuildContext context) _column = (_) => 0;

  @override
  InlineSpan build() {
    final list = parent;
    final Widget marker;
    final double Function(BuildContext context) column;
    if (isOrdered && !isCheckbox && list is UlOrOLNode) {
      final number = _ListNumber(
        label: '${index + 1}.',
        // Built after the whole list, which by then has counted past its
        // last number.
        widest: '${list.start}.',
        style: config.p.textStyle.copyWith(color: parentStyle?.color),
        column: config.li.marginLeft,
      );
      marker = number;
      column = number.widthIn;
    } else {
      // markdown_widget's bullet or task box, in its column.
      final lineHeight =
          (parentStyle?.fontSize ?? config.p.textStyle.fontSize ?? 16.0) *
          (parentStyle?.height ?? config.p.textStyle.height ?? 1.2);
      marker = SizedBox(
        width: config.li.marginLeft,
        child: isCheckbox
            ? ProxyRichText(
                children.removeAt(0).build(),
                richTextBuilder: visitor.richTextBuilder,
              )
            : config.li.marker?.call(isOrdered, depth, index) ??
                  getDefaultMarker(
                    isOrdered,
                    depth,
                    parentStyle?.color,
                    index,
                    lineHeight / 2,
                    config,
                  ),
      );
      column = (_) => config.li.marginLeft;
    }
    _column = column;
    final row = Padding(
      padding: EdgeInsets.only(bottom: config.li.marginBottom),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_opensItem) _OpeningMarker(child: marker) else marker,
          Flexible(child: _blocks(children, visitor, item: true)),
        ],
      ),
    );
    final holder = list?.parent;
    return WidgetSpan(
      child: holder is ListNode || holder is BlockquoteNode
          ? _ListIndent(
              column: column,
              fontSize: config.p.textStyle.fontSize,
              inQuote: holder is BlockquoteNode,
              child: row,
            )
          : row,
    );
  }

  /// Whether this is the first item of a list that opens the item it is
  /// nested in (`- - text`), so that it is drawn on that item's first line,
  /// its marker beside that item's.
  bool get _opensItem {
    final list = parent;
    final item = list?.parent;
    return list is UlOrOLNode &&
        list.children.firstOrNull == this &&
        item is ListNode &&
        item.children.firstOrNull == list;
  }
}

/// The marker of an item that opens the item it is nested in
/// ([_ListItemNode._opensItem]), drawn beside that item's marker. When the
/// item stops indenting ([_RenderHangingIndent.hung]), its marker would be
/// drawn on that one and is not drawn: a line that opens with lists
/// (`- - - text`) shows the markers that have room, then its text; levels
/// past them drew theirs on top of each other (owner, 2026-11-26, CHAT-51.9
/// markers A). It is laid out and copied as before.
class _OpeningMarker extends SingleChildRenderObjectWidget {
  const _OpeningMarker({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOpeningMarker();
}

class _RenderOpeningMarker extends RenderProxyBox {
  /// The layout of the marker's item, which lays out this item's row: its
  /// item is nested in an item, so it has one, the nearest above it.
  /// Painting it paints this, with no layer of its own between.
  _RenderHangingIndent? get _indent {
    var node = parent;
    while (node != null && node is! _RenderHangingIndent) {
      node = node.parent;
    }
    return node as _RenderHangingIndent?;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_indent?.hung ?? false) return;
    super.paint(context, offset);
  }
}

/// How much room, in ems of a reply's text, a nested list item's text keeps
/// beside its marker before the item stops indenting ([_ListIndent]).
const _listTextEms = 6;

/// A list item nested in another item or in a quote, its marker in a
/// [column] at the start of its [child] row: laid out as it is while its
/// text keeps [_listTextEms] ems beside the marker. Narrower, it stops
/// indenting: it is laid out a column wider and drawn a column to the start,
/// so its marker hangs in the column of the item it is nested in, empty
/// beside the lines under that item's first, and its text starts where that
/// item's does, as wide as that item's (CHAT-51 line 9). The levels under it
/// do the same, so a deep list's levels from there on start their text in
/// one place; a numbered list nested 10 deep ran 24 px past a reply at 390
/// px. (The first item of a list that opens its item's first line, `- - -
/// text`, would draw its marker on that item's, and draws none:
/// [_OpeningMarker].)
///
/// An item of a list [inQuote] hangs its marker into the room left of the
/// quote's text, as far as its column or that room ([_RenderQuoteIndent.room]):
/// its bar and padding while the quote indents, so a bullet stays clear of
/// the bar (owner, 2026-11-26, CHAT-51.9 mixed depths A).
class _ListIndent extends StatelessWidget {
  const _ListIndent({
    required this.column,
    required this.fontSize,
    required this.inQuote,
    required this.child,
  });

  /// The marker column's width, as the item draws it.
  final double Function(BuildContext context) column;

  /// The reply's text size.
  final double? fontSize;

  /// Whether the item's list is in a quote rather than a list item.
  final bool inQuote;
  final Widget child;

  @override
  Widget build(BuildContext context) => _HangingIndent(
    column: column(context),
    minText:
        _listTextEms *
        (fontSize ??
            DefaultTextStyle.of(context).style.fontSize ??
            kDefaultFontSize),
    inQuote: inQuote,
    textDirection: Directionality.of(context),
    child: child,
  );
}

/// [_ListIndent]'s layout.
class _HangingIndent extends SingleChildRenderObjectWidget {
  const _HangingIndent({
    required this.column,
    required this.minText,
    required this.inQuote,
    required this.textDirection,
    required super.child,
  });
  final double column;
  final double minText;
  final bool inQuote;
  final TextDirection textDirection;

  @override
  _RenderHangingIndent createRenderObject(BuildContext context) =>
      _RenderHangingIndent(column, minText, inQuote, textDirection);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHangingIndent renderObject,
  ) => renderObject
    ..column = column
    ..minText = minText
    ..inQuote = inQuote
    ..textDirection = textDirection;
}

class _RenderHangingIndent extends RenderShiftedBox {
  _RenderHangingIndent(
    this._column,
    this._minText,
    this._inQuote,
    this._textDirection,
  ) : super(null);

  double _column;
  set column(double value) {
    if (value == _column) return;
    _column = value;
    markNeedsLayout();
  }

  double _minText;
  set minText(double value) {
    if (value == _minText) return;
    _minText = value;
    markNeedsLayout();
  }

  bool _inQuote;
  set inQuote(bool value) {
    if (value == _inQuote) return;
    _inQuote = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  /// Whether the last layout drew the item to the start, as it [_hangs].
  bool hung = false;

  /// How far the item is drawn to the start where it hangs: its column, or
  /// in a quote, as far as the room left of the quote's text. Right to
  /// left, a quote leaves no room past its text's start, as its bar is on
  /// the left.
  double get _shift {
    if (!_inQuote) return _column;
    if (_textDirection != TextDirection.ltr) return 0;
    final room = _nearestAbove<_RenderQuoteIndent>(this)?.room ?? 0;
    return math.min(_column, room);
  }

  /// Whether the item's text would get less than [_minText] beside its
  /// marker, and it has room to hang into.
  bool _hangs(BoxConstraints constraints) =>
      constraints.maxWidth < _column + _minText && _shift > 0;

  /// The child's constraints when it [_hangs]: [_shift] wider.
  BoxConstraints _wider(BoxConstraints constraints) => BoxConstraints(
    minWidth: constraints.minWidth + _shift,
    maxWidth: constraints.maxWidth + _shift,
    minHeight: constraints.minHeight,
    maxHeight: constraints.maxHeight,
  );

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    if (!_hangs(constraints)) return child.getDryLayout(constraints);
    final size = child.getDryLayout(_wider(constraints));
    return constraints.constrain(Size(size.width - _shift, size.height));
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => child?.getDryBaseline(
    _hangs(constraints) ? _wider(constraints) : constraints,
    baseline,
  );

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final hangs = hung = _hangs(constraints);
    final shift = hangs ? _shift : 0.0;
    child.layout(
      hangs ? _wider(constraints) : constraints,
      parentUsesSize: true,
    );
    // Its marker drawn past its start: left to right, the row is drawn
    // [shift] to the left; right to left, the row's marker is already past
    // its text, on the right.
    (child.parentData! as BoxParentData).offset = Offset(
      _textDirection == TextDirection.ltr ? -shift : 0,
      0,
    );
    size = constraints.constrain(
      Size(child.size.width - shift, child.size.height),
    );
  }
}

/// A numbered item's [label], ending a bullet's gap before the item's text:
/// in a [column] as wide as a bullet's, or wider if the list's [widest]
/// number needs it.
class _ListNumber extends StatelessWidget {
  const _ListNumber({
    required this.label,
    required this.widest,
    required this.style,
    required this.column,
  });
  final String label;
  final String widest;
  final TextStyle style;
  final double column;

  /// The number as drawn in [context].
  TextStyle _styleIn(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(this.style);
    if (!MediaQuery.boldTextOf(context)) return style;
    return style.merge(const TextStyle(fontWeight: FontWeight.bold));
  }

  /// The gap the number ends before the item's text: a bullet's.
  double get _gap => (column - _bulletSize) / 2;

  /// The number's column, as wide as it is drawn in [context].
  double widthIn(BuildContext context) {
    final style = _styleIn(context);
    final number = math.max(
      _textWidth(context, widest, style),
      _textWidth(context, label, style),
    );
    return math.max(column, number.ceilToDouble() + _gap);
  }

  @override
  Widget build(BuildContext context) {
    final style = _styleIn(context);
    final gap = _gap;
    return SizedBox(
      width: widthIn(context),
      child: Padding(
        padding: EdgeInsetsDirectional.only(end: gap),
        child: Align(
          alignment: AlignmentDirectional.topEnd,
          // Left out of a selection and its copy, as markdown_widget's own.
          child: SelectionContainer.disabled(child: Text(label, style: style)),
        ),
      ),
    );
  }
}

/// A search's matches in one markdown document, numbered in reading order.
///
/// A node takes its numbers when it is built. markdown_widget builds each
/// node it draws once per pass, in document order, and never builds the
/// nodes it visits without drawing them (the `code` inside a `pre`, the
/// children of a tag it does not know). (Its table cells could build their children twice;
/// [_CenteredCellNode] replaces them and builds them once.)
class _Matches {
  _Matches(String query, {this.current = -1}) : pattern = searchPattern(query);

  final RegExp pattern;

  /// The number of the current match, or -1 when it is not in this document.
  final int current;

  WidgetVisitor? _pass;
  int _next = 0;
  final _runs =
      Map<_TextRunNode, ({String text, int offset, int first})>.identity();

  /// How many matches the last pass numbered.
  int get count => _next;

  /// Numbers the next [n] matches, for a node built in [pass], and returns
  /// the first number. A new pass (the block rebuilt) numbers from 0 again.
  int take(WidgetVisitor pass, int n) {
    if (!identical(pass, _pass)) {
      _pass = pass;
      _next = 0;
      _runs.clear();
    }
    final first = _next;
    _next += n;
    return first;
  }

  /// [text] with its matches numbered and marked, for a node built in
  /// [pass]; [spansOf] draws each run of it.
  List<InlineSpan> mark(
    WidgetVisitor pass,
    String text,
    List<InlineSpan> Function(String run) spansOf, {
    Color? matchForeground,
  }) => markMatches(
    text,
    pattern,
    first: take(pass, pattern.allMatches(text).length),
    current: current,
    spansOf: spansOf,
    matchForeground: matchForeground,
  );

  List<InlineSpan> markProse(
    _TextRunNode node,
    List<InlineSpan> Function(String run) spansOf,
  ) {
    take(node.pass, 0);
    if (!_runs.containsKey(node)) {
      final group = _proseGroup(node);
      final text = group
          .map((part) => part.text.replaceAll('\u200B', ''))
          .join();
      final first = take(node.pass, pattern.allMatches(text).length);
      var offset = 0;
      for (final part in group) {
        _runs[part] = (text: text, offset: offset, first: first);
        offset += part.text.replaceAll('\u200B', '').length;
      }
    }
    final run = _runs[node]!;
    final out = <InlineSpan>[];
    var at = 0;
    var number = run.first;
    final offsets = [
      for (var i = 0; i < node.text.length; i++)
        if (node.text[i] != '\u200B') i,
      node.text.length,
    ];
    for (final match in pattern.allMatches(run.text)) {
      final start =
          offsets[(match.start - run.offset).clamp(0, offsets.length - 1)];
      final end =
          offsets[(match.end - run.offset).clamp(0, offsets.length - 1)];
      if (start < end) {
        if (start > at) out.addAll(spansOf(node.text.substring(at, start)));
        out.add(
          markedMatchSpan(
            current: number == current,
            children: spansOf(node.text.substring(start, end)),
          ),
        );
        at = end;
      }
      number++;
    }
    if (at < node.text.length) out.addAll(spansOf(node.text.substring(at)));
    return out;
  }
}

// Formatting does not break a prose run; code, math and other inline widgets do.
List<_TextRunNode> _proseGroup(_TextRunNode node) {
  SpanNode root = node;
  while (root.parent is StrongNode ||
      root.parent is EmNode ||
      root.parent is DelNode ||
      root.parent is LinkNode) {
    root = root.parent!;
  }
  final parent = root.parent;
  final groups = <List<_TextRunNode>>[[]];
  void collect(SpanNode child) {
    if (child is _TextRunNode) {
      groups.last.add(child);
    } else if (child is StrongNode ||
        child is EmNode ||
        child is DelNode ||
        child is LinkNode) {
      for (final nested in (child as ElementNode).children) {
        collect(nested);
      }
    } else {
      groups.add([]);
    }
  }

  for (final child in parent is ElementNode ? parent.children : [root]) {
    collect(child);
  }
  return groups.firstWhere((group) => group.contains(node));
}

// CJK emphasis preprocessing adds zero-width separators; they are not language
// boundaries. Commas join Japanese names only in a Japanese-language block.
final _cjkRun = RegExp(
  r'[\u200B\u3000\u3005\u3041-\u3096\u30A1-\u30FA\u30FC\u3400-\u4DBF\u4E00-\u9FFF]+',
);
final _japaneseCjkRun = RegExp('${_cjkRun.pattern}(?:[、,]${_cjkRun.pattern})*');
final _quotedPassage = RegExp(
  r'「[^」]*」|『[^』]*』|“[^”]*”|"[^"]*"|\([^)]*\)|（[^）]*）',
);
final _kana = RegExp(r'[\u3041-\u3096\u30A1-\u30FA]');
final _han = RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]');
final _kanaRun = RegExp(r'[\u3041-\u3096\u30A1-\u30FA\u30FC]+');
// Letters Simplified Chinese writes and Japanese does not: Japanese keeps the
// traditional letter or has its own form (这/這, 语/語, 边/辺, 图/図).
final _simplifiedOnly = RegExp(
  '[这们说语时个么吗为东车门问间见长开关头买卖书对发过还进远运边动务电话读认识让谢请记'
  '讲论设计议许试该课调谁词译证评钱银铁错钟饭馆饮红级经结给绍线练组织终纸约页题颜顾预'
  '顺马妈鸟鱼贵费资货质负责现观规视览闻闭转轻较辆输风飞气实爱乐听难欢汉华业产从众历两'
  '义习亲优伤传层应张总战报护无显杂权极样测济满热环种简类统场处备复师带广库归态惯戏图'
  '节农岁丽举丰临亚价侧储兰兴养军决况净凤击创刘则刚别办劳势单卫压厅县变启员响园围圆圣'
  '坏块坚夺奋妇孙宁宾寻导岛币帮录彻忆怀恶惊愿执扩扫扬拥择损换摄晓术杀构枪标树桥检毕汤'
  '沟泽洁浓润涨渐滚灭灵炼烦爷牵犹狮猎畅疗疯盖盘积稳穷竞笔签粮紧纪]',
);
// Headings, list items, table rows and lines that are all emphasis.
final _labelLine = RegExp(
  r'^(?:#|[-*+] |\d+[.)] |.*\|)|^(\*\*|__|\*|_)(?:(?!\1).)+\1[:：]?$',
);
final _sentence = RegExp(r'[^。！？!?；;]+[。！？!?；;]*');
final _sentenceEnd = RegExp(r'[。！？!?；;]');
// A kana-free line ending in a colon introduces what follows as a Chinese
// sentence (以下是常用的日語問候：) only when it has a Chinese marker: a
// Chinese function word, in either script, a Simplified-only letter, a
// Traditional form that modern Japanese writes another way (說, 會 and the
// others below; Japanese 説, 会), or the word 日語, which Japanese writes 日本語
// (REG-237.14). Japanese prose uses none of them but 是, which it writes in a
// few words, so 是 counts only outside 是正, 是非, 是認 and 国是 (REG-237.13).
// Otherwise it is a label (日本語能力試験対策：, 是正勧告対応手順：). Closing
// emphasis and citation badges after the colon don't hide it
// (以下是常用的**日語問候：**, 以下是常用的日語問候：[1] or ：[3, 5]; APP-21.2).
final _colonEnd = RegExp(r'[:：](?:\*\*|__|\*|_|\[\d+(?:,\s*\d+)*\])*$');
final _chineseFunctionWord = RegExp('[是们們这這吗嗎呢吧]');
final _japaneseShiWord = RegExp('是正|是非|是認|国是');
final _traditionalColonMarker = RegExp('[說嗎產眾歷歲擊辦啟幫錄會學對實關來國點體當經與樣應讓聽參]|日語');
final _phraseBreak = RegExp('[、,|]');

// Kana is unique evidence, not a whole-document switch. Require at least 20%
// of CJK letters outside local quotations to be kana.
bool _hasJapaneseStrength(String text) {
  final kana = _kana.allMatches(text).length;
  final han = _han.allMatches(text).length;
  return kana >= 2 && kana * 5 >= kana + han;
}

// A reply with Japanese strength is a Japanese document unless a kana-free
// phrase of five or more Han letters argues against it: clearly Chinese text
// (a Simplified-only letter) wherever it stands, or Han-only prose that makes
// up a fifth of the CJK letters. Prose is a kana-free sentence, or the closing
// phrase of a kana sentence, on a line with kana, sentence punctuation, or a
// closing colon and a Chinese marker; not a table row, heading,
// list item, emphasis-only (**注意点**：), date, title or kanji label line, nor
// a 、-phrase leading into a kana clause. Short kana-free paragraphs inherit.
bool _isJapaneseDocument(String text) {
  final prose = text.replaceAll(_quotedPassage, '');
  if (!_hasJapaneseStrength(prose)) return false;
  final letters =
      _kana.allMatches(prose).length + _han.allMatches(prose).length;
  var hanOnlyProse = 0;
  for (final line in prose.split('\n')) {
    final trimmed = line.trim();
    final label =
        _labelLine.hasMatch(trimmed) ||
        !_kana.hasMatch(trimmed) &&
            !_sentenceEnd.hasMatch(trimmed) &&
            !(_colonEnd.hasMatch(trimmed) &&
                (_chineseFunctionWord.hasMatch(
                      trimmed.replaceAll(_japaneseShiWord, ''),
                    ) ||
                    _simplifiedOnly.hasMatch(trimmed) ||
                    _traditionalColonMarker.hasMatch(trimmed)));
    for (final sentence in _sentence.allMatches(trimmed)) {
      final phrases = sentence[0]!.split(_phraseBreak);
      final kanaSentence = _kana.hasMatch(sentence[0]!);
      final closing = phrases.lastIndexWhere(
        (phrase) => _han.hasMatch(phrase) || _kana.hasMatch(phrase),
      );
      for (var i = 0; i < phrases.length; i++) {
        final han = _han.allMatches(phrases[i]).length;
        if (han < 5 || _kana.hasMatch(phrases[i])) continue;
        if (_simplifiedOnly.hasMatch(phrases[i])) return false;
        if (!label && (!kanaSentence || i == closing)) hanOnlyProse += han;
      }
    }
  }
  return hanOnlyProse * 5 < letters;
}

Iterable<Match> _japaneseRuns(
  String text, {
  bool japaneseDocument = false,
}) sync* {
  final evidence = text.replaceAll(_quotedPassage, '');
  final strong = _hasJapaneseStrength(evidence);
  final inherit = japaneseDocument && !AppTypography.isJapaneseText(text);
  // Mixed blocks retain sentence, quotation and comma boundaries. A genuine
  // Japanese block keeps comma-separated kanji names together across styles.
  final pattern = japaneseDocument && (strong || inherit)
      ? _japaneseCjkRun
      : _cjkRun;
  for (final match in pattern.allMatches(text)) {
    final firstKana = _kana.firstMatch(match[0]!);
    // In a Japanese document, a block with kana also shapes the kanji that no
    // kana touches (「骨折」, 直前：…, 11月7日（土）), except a clearly Chinese
    // gloss, which has a Simplified-only letter.
    if (inherit ||
        (japaneseDocument &&
            (firstKana != null || !_simplifiedOnly.hasMatch(match[0]!))) ||
        (firstKana != null &&
            _han.allMatches(match[0]!.substring(0, firstKana.start)).length <
                4)) {
      yield match;
    } else if (firstKana != null) {
      // A long Han introduction to a Japanese word in mixed prose is not
      // enough evidence to reshape the introduction itself. Keep its glyphs.
      for (final kana in _kanaRun.allMatches(text, match.start)) {
        if (kana.start >= match.end) break;
        yield kana;
      }
    }
  }
}

bool _hasRegionalIndicator(String s) =>
    s.runes.any((r) => r >= 0x1F1E6 && r <= 0x1F1FF);

/// A markdown text node that shapes flag-emoji runs in the bundled flag font
/// and marks the search's [matches], leaving all other text in the inherited
/// style. Mirrors the default [TextNode.build] style merge so inherited
/// markdown styling (size, weight, links) still applies to every segment.
class _TextRunNode extends SpanNode {
  _TextRunNode(this.text, this.matches, this.pass, this.japaneseDocument);
  final String text;
  final _Matches? matches;
  final WidgetVisitor pass;
  final bool japaneseDocument;
  List<Match>? _japanese;
  int _proseOffset = 0;

  List<Match> _prepareJapanese() {
    if (_japanese != null) return _japanese!;
    final group = _proseGroup(this);
    final runs = _japaneseRuns(
      group.map((node) => node.text).join(),
      japaneseDocument: japaneseDocument,
    ).toList();
    var offset = 0;
    for (final node in group) {
      node._japanese = runs;
      node._proseOffset = offset;
      offset += node.text.length;
    }
    return runs;
  }

  @override
  InlineSpan build() {
    final base = (style ?? const TextStyle()).merge(parentStyle);
    final matches = this.matches;
    final runs = _cjkRun.hasMatch(text) ? _prepareJapanese() : const <Match>[];
    var offset = _proseOffset;
    List<InlineSpan> spans(String run) {
      final spans = _proseSpans(run, base, japanese: runs, offset: offset);
      offset += run.length;
      return spans;
    }

    return TextSpan(
      children: matches == null ? spans(text) : matches.markProse(this, spans),
    );
  }
}

List<InlineSpan> _proseSpans(
  String text,
  TextStyle base, {
  Iterable<Match>? japanese,
  int offset = 0,
}) {
  final out = <InlineSpan>[];
  var start = 0;
  for (final match in japanese ?? _japaneseRuns(text)) {
    final from = (match.start - offset).clamp(0, text.length);
    final to = (match.end - offset).clamp(0, text.length);
    if (from >= to) continue;
    if (from > start) {
      out.addAll(buildFlagAwareSpans(text.substring(start, from), base));
    }
    out.add(
      TextSpan(
        text: text.substring(from, to),
        style: AppTypography.japanese(base),
      ),
    );
    start = to;
  }
  if (start < text.length) {
    out.addAll(buildFlagAwareSpans(text.substring(start), base));
  }
  return out;
}

/// The style code is set in beside prose of [fontSize]: the bundled
/// monospace face, a size smaller, with room between lines.
TextStyle _codeTextStyle(double fontSize) => TextStyle(
  fontFamily: _codeFont,
  fontFamilyFallback: _codeFallback,
  fontSize: fontSize - 1,
  height: 1.45,
);

/// The height of one code line in [style]. Every line of a code block, blank
/// ones included, is one paragraph in that style, so one laid-out line gives
/// them all; nominal line heights did not, as each line snaps to whole pixels.
double _codeLineHeight(BuildContext context, TextStyle style) {
  final line = TextPainter(
    text: TextSpan(text: 'M', style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final height = line.height;
  line.dispose();
  return height;
}

/// How wide [text] is drawn in [style] on one line.
double _textWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// [count] rows of [lineHeight] each, of which only those in view of the
/// vertical [scroll] (plus a screenful either side) are built.
///
/// Laid out at its full height inside the scroll, so the scroll's extent and
/// the line numbers beside it stay exact; [topOffset] is how far below the
/// top of the scrolled content this list starts.
class _LazyLines extends StatelessWidget {
  const _LazyLines({
    required this.count,
    required this.lineHeight,
    required this.scroll,
    required this.topOffset,
    required this.line,
  });
  final int count;
  final double lineHeight;
  final ScrollController scroll;
  final double topOffset;
  final Widget Function(int index) line;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scroll,
    builder: (context, _) {
      final position = scroll.hasClients ? scroll.position : null;
      final viewport = position?.hasViewportDimension ?? false
          ? position!.viewportDimension
          : MediaQuery.sizeOf(context).height;
      final top = (position?.hasPixels ?? false) ? position!.pixels : 0.0;
      final first = ((top - topOffset - viewport) / lineHeight).floor();
      final last = ((top - topOffset + 2 * viewport) / lineHeight).ceil();
      final from = first.clamp(0, count);
      final to = last.clamp(from, count);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = from; i < to; i++)
            Positioned(
              top: i * lineHeight,
              left: 0,
              right: 0,
              height: lineHeight,
              child: line(i),
            ),
        ],
      );
    },
  );
}

/// A code block's lines as they are drawn: the code split into lines as
/// markdown_widget splits a block, each kept exactly as written — a leading
/// tab or indent is part of the code, and selecting it in the panel must copy
/// what Copy copies. Only the newline that ends the code is not a line.
List<String> _codeLines(String code) {
  if (code.trim().isEmpty) return const [];
  final lines = code.split(WidgetVisitor.defaultSplitRegExp);
  if (lines.last.isEmpty) lines.removeLast();
  return lines;
}

/// The language a code block's fence names, or '' when it names none.
String _fenceLanguage(m.Element pre) {
  final code = pre.children?.firstOrNull;
  final name = code is m.Element ? code.attributes['class'] : null;
  return name == null ? '' : name.replaceFirst(RegExp(r'^language-'), '');
}

/// [line] of code in [language] highlighted as a code block draws it, with
/// [ranges] of it marked as search matches.
List<InlineSpan> _codeLineSpans(
  PreConfig pre,
  String language,
  String line, [
  List<_MarkRange> ranges = const [],
]) {
  final spans = highLightSpans(
    line,
    // An unnamed block in the config's default language, as markdown_widget
    // highlights one. JSON in JavaScript's grammar: a line is highlighted on
    // its own, and the JSON grammar colours a string or a number only inside
    // an object it sees whole, so it coloured no line at all (owner,
    // 2026-11-20, TOOL-1 B: a call's JSON output coloured).
    language: language.isEmpty
        ? pre.language
        : language == 'objective-c'
        ? 'objectivec'
        : language == 'json'
        ? 'javascript'
        : language,
    theme: pre.theme,
    textStyle: pre.textStyle,
    styleNotMatched: pre.styleNotMatched,
  );
  return ranges.isEmpty ? spans : _markRanges(spans, ranges);
}

/// A search's matches in a code block: those [found] in the lines it shows,
/// numbered on from [first]; [folded], the number of the one match that
/// stands for all those in its folded-away lines, null when they hold none;
/// and the number of the [current] match.
typedef _CodeMarks = ({
  List<_CodeMatch> found,
  int first,
  int? folded,
  int current,
});

/// A fenced or indented code block, drawn by [_CodeBlockChrome].
///
/// Its search matches are numbered when it is built: each one in the lines
/// it shows, as in any text; then, when it is folded and its hidden lines
/// hold any, one more for all of those together, which marks the whole
/// block.
class _CodeBlockNode extends SpanNode {
  _CodeBlockNode(this.element, this.look, this.matches, this.pass);
  final m.Element element;
  final _Look look;
  final _Matches? matches;
  final WidgetVisitor pass;

  @override
  InlineSpan build() {
    final code = element.textContent;
    final lines = _codeLines(code);
    final folded = look.collapsibleCodeBlocks && lines.length > _previewLines;
    final shown = folded ? _previewLines : lines.length;
    final matches = this.matches;
    _CodeMarks? marks;
    if (matches != null) {
      final found = <_CodeMatch>[
        for (var i = 0; i < shown; i++)
          for (final m in matches.pattern.allMatches(lines[i]))
            (line: i, start: m.start, end: m.end),
      ];
      final hidden = lines.skip(shown).any(matches.pattern.hasMatch);
      final first = matches.take(pass, found.length + (hidden ? 1 : 0));
      marks = (
        found: found,
        first: first,
        folded: hidden ? first + found.length : null,
        current: matches.current,
      );
    }
    return WidgetSpan(
      child: _CodeBlockChrome(
        code: code,
        language: _fenceLanguage(element),
        lines: lines,
        folded: folded,
        look: look,
        marks: marks,
      ),
    );
  }
}

/// Bordered code chrome with a language/action header above the highlighted,
/// left-aligned, horizontally scrolling code.
///
/// When [folded] (a chat block longer than [_previewLines]), only those lines
/// show, with "Show all" under them; tapping the block or the label opens the
/// whole code in a panel from the bottom (see [_CodePanel]).
///
/// Under a search, the [marks] in the lines it shows are marked as in any
/// text; a match in its folded-away lines tints the whole block instead, and
/// outlines it while that match is current.
class _CodeBlockChrome extends StatefulWidget {
  const _CodeBlockChrome({
    required this.code,
    required this.language,
    required this.lines,
    required this.folded,
    required this.look,
    required this.marks,
  });
  final String code;
  final String language;

  /// The code's lines as drawn ([_codeLines]).
  final List<String> lines;
  final bool folded;
  final _Look look;
  final _CodeMarks? marks;

  @override
  State<_CodeBlockChrome> createState() => _CodeBlockChromeState();
}

class _CodeBlockChromeState extends State<_CodeBlockChrome> {
  /// The code, as the open panel shows it: the block keeps it current while
  /// the panel is up, so a reply still coming in grows in the panel too.
  ValueNotifier<String>? _panelCode;

  String get code => widget.code;
  String get language => widget.language;
  List<String> get lines => widget.lines;
  bool get folded => widget.folded;
  _Look get look => widget.look;
  _CodeMarks? get marks => widget.marks;

  /// The block's code config: its style and highlighting.
  PreConfig get pre => look.code;

  @override
  void didUpdateWidget(_CodeBlockChrome old) {
    super.didUpdateWidget(old);
    final live = _panelCode;
    if (live == null || old.code == widget.code) return;
    // Handed over after this frame: the panel is another route, and notifying
    // its listener in the middle of this build would mark it dirty too late.
    final code = widget.code;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_panelCode, live)) live.value = code;
    });
  }

  @override
  void dispose() {
    _panelCode = null;
    super.dispose();
  }

  /// The body's top padding plus exactly [_previewLines] lines, so the fold
  /// falls between two lines.
  double _foldHeight(BuildContext context) =>
      _codePadding.top +
      _previewLines * _codeLineHeight(context, pre.textStyle);

  void _openPanel(BuildContext context) {
    // The nearest vertical scrollable is the panel the reply is read in; the
    // sheet opens on that panel's own Navigator, so it is centred over it.
    final panel = Scrollable.maybeOf(
      context,
      axis: Axis.vertical,
    )?.context.findRenderObject();
    final panelWidth = panel is RenderBox && panel.hasSize
        ? panel.size.width
        : MediaQuery.sizeOf(context).width;
    final narrow = MediaQuery.sizeOf(context).width <= kShellCompactBreakpoint;
    final live = _panelCode = ValueNotifier(code);
    showAppPickerSheet<void>(
      context: context,
      width: narrow ? panelWidth : panelWidth * _codePanelWidthFraction,
      topEdge: _topBarBottom(context) + _codePanelGap,
      builder: (_) => ValueListenableBuilder<String>(
        valueListenable: live,
        builder: (_, code, _) => _CodePanel(
          code: code,
          language: language,
          dark: look.dark,
          pre: pre,
        ),
      ),
    ).whenComplete(() {
      if (identical(_panelCode, live)) _panelCode = null;
      live.dispose();
    });
  }

  /// Where the top bar of the screen the block is read on ends, from the top
  /// of the window: the bottom of its last line, status bar included. With
  /// no bar, the bottom of the status bar.
  double _topBarBottom(BuildContext context) =>
      scaffoldTopBarBottom(Scaffold.maybeOf(context), context);

  /// The lines, highlighted, with the matches in them marked.
  Widget _body() {
    final byLine = <int, List<_MarkRange>>{};
    if (marks case final marks?) {
      for (final (i, match) in marks.found.indexed) {
        byLine.putIfAbsent(match.line, () => []).add((
          start: match.start,
          end: match.end,
          current: marks.first + i == marks.current,
        ));
      }
    }
    return Padding(
      padding: _codePadding,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // Its own selection, so the lines copy on lines of their own.
        child: _BlockLines(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, line) in lines.indexed)
                // The code style as the paragraph's own: a blank line has no
                // text of its own to set its height.
                Text.rich(
                  TextSpan(
                    children: _codeLineSpans(
                      pre,
                      language,
                      line,
                      byLine[i] ?? const [],
                    ),
                  ),
                  style: pre.textStyle,
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = look.dark;
    final marks = this.marks;
    final blockMatch = marks?.folded;
    final current = blockMatch != null && blockMatch == marks?.current;
    // A match in the folded-away lines marks the whole block, as one match.
    final surface = blockMatch == null
        ? CodeHighlightPalette.surface(dark: dark)
        : Color.alphaBlend(
            SearchMarks.match,
            CodeHighlightPalette.surface(dark: dark),
          );
    final body = _body();
    final block = Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: CodeHighlightPalette.border(dark: dark)),
      ),
      // Drawn over the block rather than as its border, so becoming current
      // moves none of the code in it.
      foregroundDecoration: current
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: SearchMarks.currentOutline, width: 2),
            )
          : null,
      // Its own selection: the block sits in a line of the reply's text,
      // whose selection would run its lines together.
      child: _BlockLines(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              key: const ValueKey('code-block-header'),
              padding: const EdgeInsets.only(
                left: AppSpacing.md,
                right: AppSpacing.xs,
              ),
              decoration: BoxDecoration(
                color: CodeHighlightPalette.headerSurface(dark: look.dark),
                border: Border(
                  bottom: BorderSide(
                    color: CodeHighlightPalette.border(dark: look.dark),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    // The header's label, not part of the reply: neither
                    // highlighted nor copied by a selection across the block
                    // (owner, 2026-11-18, CHAT-38.4 A).
                    child: SelectionContainer.disabled(
                      child: Text(
                        codeLanguageLabel(language) ??
                            AppLocalizations.of(context).codeBlockTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: CodeHighlightPalette.headerInk(
                                dark: look.dark,
                              ),
                            ),
                      ),
                    ),
                  ),
                  _CodeActions(code: code, language: language),
                ],
              ),
            ),
            if (folded)
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openPanel(context),
                  child: ClipRect(
                    key: const ValueKey('code-block-collapsed-preview'),
                    child: SizedBox(
                      height: _foldHeight(context),
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: body,
                      ),
                    ),
                  ),
                ),
              )
            else
              body,
            if (folded)
              TextButton.icon(
                key: const ValueKey('code-block-show-all'),
                onPressed: () => _openPanel(context),
                icon: const Icon(AppIcons.expandMore),
                label: Text(AppLocalizations.of(context).codeBlockShowAll),
              ),
          ],
        ),
      ),
    );
    return current ? CurrentMatchBox(child: block) : block;
  }
}

/// Copy and Save for a code block, in its header and expanded panel.
class _CodeActions extends StatelessWidget {
  const _CodeActions({required this.code, required this.language});
  final String code;
  final String language;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      CopyButton(text: code),
      // Offered with the save's date and time, as every fixed name is
      // (owner, 2026-11-24, TR-41 line 11 B).
      SaveToFileButton(
        text: code,
        suggestedName: codeFileName(language),
        stamped: true,
      ),
    ],
  );
}

/// One search match in a code block: [start] to [end] within line [line].
typedef _CodeMatch = ({int line, int start, int end});

/// The whole of a code block, in a panel from the bottom: the language as its
/// title; Search, Copy and Save beside it; and the code numbered by line and
/// scrolling both ways in the same chrome as the block, selectable.
///
/// Search marks every match in the code, the current one more strongly, and
/// scrolls the current one into view. Enter and Shift+Enter step through the
/// matches; Escape closes the search, not the panel.
class _CodePanel extends StatefulWidget {
  const _CodePanel({
    required this.code,
    required this.language,
    required this.dark,
    required this.pre,
  });
  final String code;
  final String language;
  final bool dark;

  /// The block's code config, so the panel highlights exactly as the block.
  final PreConfig pre;

  @override
  State<_CodePanel> createState() => _CodePanelState();
}

class _CodePanelState extends State<_CodePanel> {
  /// The code's lines, as the block draws them.
  late List<String> _lines = _codeLines(widget.code);

  /// Each line highlighted as the block highlights it.
  late List<List<InlineSpan>> _highlighted = [
    for (final line in _lines)
      _codeLineSpans(widget.pre, widget.language, line),
  ];

  @override
  void didUpdateWidget(_CodePanel old) {
    super.didUpdateWidget(old);
    if (old.code == widget.code) return;
    // The reply is still coming in: the code grew. Lines already highlighted
    // keep their spans (only the last, still being written, may change), and
    // an open search runs again over the whole code.
    final lines = _codeLines(widget.code);
    final kept = old.language == widget.language ? _lines.length - 1 : 0;
    _highlighted = [
      for (var i = 0; i < lines.length; i++)
        i < kept && i < _highlighted.length && lines[i] == _lines[i]
            ? _highlighted[i]
            : _codeLineSpans(widget.pre, widget.language, lines[i]),
    ];
    _lines = lines;
    if (_query.text.isNotEmpty) _search(_query.text, reveal: false);
  }

  final _query = TextEditingController();
  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  bool _searching = false;
  List<_CodeMatch> _matches = const [];

  /// Indexes into [_matches], by the line they are on.
  Map<int, List<int>> _matchesByLine = const {};
  int _current = 0;

  @override
  void dispose() {
    _query.dispose();
    _vertical.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    if (_searching) {
      _closeSearch();
    } else {
      setState(() => _searching = true);
    }
  }

  void _closeSearch() {
    _query.clear();
    setState(() {
      _searching = false;
      _matches = const [];
      _matchesByLine = const {};
      _current = 0;
    });
  }

  /// Finds every case-insensitive occurrence of [query] and moves to the
  /// first, scrolling to it unless [reveal] is false.
  void _search(String query, {bool reveal = true}) {
    final matches = <_CodeMatch>[];
    final byLine = <int, List<int>>{};
    if (query.isNotEmpty) {
      final pattern = searchPattern(query);
      for (var i = 0; i < _lines.length; i++) {
        for (final m in pattern.allMatches(_lines[i])) {
          byLine.putIfAbsent(i, () => []).add(matches.length);
          matches.add((line: i, start: m.start, end: m.end));
        }
      }
    }
    // Run again because the code grew: the current match stays where it was
    // (earlier lines do not change), rather than jumping back to the first.
    final current = reveal || matches.isEmpty
        ? 0
        : _current.clamp(0, matches.length - 1);
    void apply() {
      _matches = matches;
      _matchesByLine = byLine;
      _current = current;
    }

    // From didUpdateWidget, already inside a build: no setState there.
    if (reveal) {
      setState(apply);
    } else {
      apply();
    }
    if (reveal && matches.isNotEmpty) _reveal(matches.first);
  }

  /// Moves [by] matches on, wrapping round at either end.
  void _step(int by) {
    if (_matches.isEmpty) return;
    setState(() => _current = (_current + by) % _matches.length);
    _reveal(_matches[_current]);
  }

  /// Scrolls [match] into view both ways. Every line is one line of the code
  /// style high, and the code is in one font and size, so where a match sits
  /// is measured rather than looked up in the rendered text.
  void _reveal(_CodeMatch match) {
    // As the line's Text paints it: the code style over the sheet's.
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(widget.pre.textStyle);
    double widthOf(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final lineHeight = _codeLineHeight(context, style);
    _scrollInto(
      _vertical,
      _codePadding.top + match.line * lineHeight,
      lineHeight,
    );
    final line = _lines[match.line];
    _scrollInto(
      _horizontal,
      _codePadding.left + widthOf(line.substring(0, match.start)),
      widthOf(line.substring(match.start, match.end)),
    );
  }

  /// The spans of [line], with its matches marked.
  List<InlineSpan> _lineSpans(int line) {
    final indexes = _matchesByLine[line];
    if (indexes == null) return _highlighted[line];
    return _markRanges(_highlighted[line], [
      for (final i in indexes)
        (
          start: _matches[i].start,
          end: _matches[i].end,
          current: i == _current,
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = widget.pre.textStyle;
    final title = codeLanguageLabel(widget.language) ?? l10n.codeBlockTitle;
    // The header row is top-aligned and centres its own buttons' glyphs on
    // the title (see [AppPickerSheet.headerActionButton]); Search, Copy and
    // Save are chips of their own height, so they are centred on that line.
    final glyphCentre =
        AppPickerSheet.headerButtonTopFor(
          context,
          AppPickerHeader.titleStyleOf(context),
        ) +
        12;
    // The search bar's buttons' targets reach into the gaps around it.
    return ReachScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppPickerHeader(
            title: title,
            actions: [
              Padding(
                padding: EdgeInsets.only(top: glyphCentre),
                child: FractionalTranslation(
                  translation: const Offset(0, -0.5),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MessageActionButton(
                        icon: AppIcons.search,
                        label: l10n.commonSearch,
                        onPressed: _toggleSearch,
                        active: _searching,
                      ),
                      _CodeActions(
                        code: widget.code,
                        language: widget.language,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_searching) _searchBar(l10n),
          Expanded(
            child: Container(
              margin: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: CodeHighlightPalette.surface(dark: widget.dark),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: CodeHighlightPalette.border(dark: widget.dark),
                ),
              ),
              child: SelectionArea(
                contextMenuBuilder: appSelectionContextMenu,
                child: _codeBody(context, style),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The numbered code, scrolling both ways.
  ///
  /// Only the lines in view are built: every code line is one line of the
  /// code style high (lines scroll sideways, never wrap), so the list knows
  /// each row's height without laying the code out, and a block of thousands
  /// of lines opens and searches as fast as a short one.
  ///
  /// The numbers are a column of their own, outside the code's sideways
  /// scroll, so they stay put under a long line, and left out of selection,
  /// so copying selected code copies only the code. Both columns scroll down
  /// together on one controller.
  Widget _codeBody(BuildContext context, TextStyle style) {
    final lineHeight = _codeLineHeight(context, style);
    final numberStyle = style.copyWith(
      color: context.appSecondaryText.withValues(alpha: 0.6),
    );
    final numbers = _textWidth(
      context,
      '${_lines.length}',
      numberStyle,
    ).ceilToDouble();
    final codeWidth = _codeWidth(context, style);
    return LayoutBuilder(
      builder: (context, constraints) {
        // The lines' own width: the widest line, or the room beside the
        // numbers when every line is shorter. The sideways scroll adds the
        // code's left and right padding around it.
        final width = math.max(
          codeWidth,
          constraints.maxWidth -
              numbers -
              _codePadding.left -
              _codePadding.horizontal,
        );
        return Scrollbar(
          controller: _vertical,
          child: CustomScrollView(
            key: const ValueKey('code-panel-code'),
            controller: _vertical,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(
                  top: _codePadding.top,
                  bottom: _codePadding.bottom,
                ),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectionContainer.disabled(
                        child: Padding(
                          padding: EdgeInsets.only(left: _codePadding.left),
                          child: SizedBox(
                            key: const ValueKey('code-panel-line-numbers'),
                            width: numbers,
                            height: _lines.length * lineHeight,
                            child: _LazyLines(
                              count: _lines.length,
                              lineHeight: lineHeight,
                              scroll: _vertical,
                              topOffset: _codePadding.top,
                              line: (i) => Text(
                                '${i + 1}',
                                style: numberStyle,
                                textAlign: TextAlign.end,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          controller: _horizontal,
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.only(
                            left: _codePadding.left,
                            right: _codePadding.right,
                          ),
                          child: SizedBox(
                            width: width,
                            height: _lines.length * lineHeight,
                            child: _LazyLines(
                              count: _lines.length,
                              lineHeight: lineHeight,
                              scroll: _vertical,
                              topOffset: _codePadding.top,
                              // The code style as the paragraph's own, not
                              // under the sheet's text style: a blank line
                              // has no text of its own to set its height.
                              line: (i) => Text.rich(
                                TextSpan(children: _lineSpans(i)),
                                style: style,
                                softWrap: false,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// The widest line's width, so the sideways scroll knows its extent without
  /// building every line. Each line is measured as it is drawn — highlighted,
  /// since a token's style can set it in a wider face than plain text — once
  /// per code and text size.
  double _codeWidth(BuildContext context, TextStyle codeStyle) {
    // Measured in the style the line's Text paints in: the code style merged
    // over the sheet's text style, as Text does (letter spacing and the like
    // come from there and widen a long line).
    final style = DefaultTextStyle.of(context).style.merge(codeStyle);
    final scaler = MediaQuery.textScalerOf(context);
    final key = (_highlighted, style, scaler);
    if (_widthFor case (final k, final w) when k == key) return w;
    final direction = Directionality.of(context);
    var widest = 0.0;
    for (final spans in _highlighted) {
      if (spans.isEmpty) continue;
      final painter = TextPainter(
        text: TextSpan(children: spans, style: style),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    // A match is marked by its background only, never a wider style, so the
    // marked lines are no wider than these.
    final width = widest.ceilToDouble();
    _widthFor = (key, width);
    return width;
  }

  /// The last [_codeWidth], and what it was measured for.
  ((List<List<InlineSpan>>, TextStyle, TextScaler), double)? _widthFor;

  /// The search field, as every picker's search sits under its title.
  Widget _searchBar(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      0,
      AppSpacing.sm,
      AppSpacing.sm,
    ),
    child: FindBar(
      fieldKey: const ValueKey('code-panel-search'),
      controller: _query,
      total: _matches.length,
      current: _current,
      onChanged: _search,
      onStep: _step,
      onClose: _closeSearch,
      // Under the header, whose buttons' 48 px touch row ends 4 px over the
      // bar (its own padding), its buttons' targets reach up those 4 px only,
      // and down into the 8 px over the code.
      reach: const EdgeInsets.fromLTRB(
        double.infinity,
        AppSpacing.xs,
        double.infinity,
        double.infinity,
      ),
    ),
  );
}

/// Scrolls [controller] so the [extent] px from [start] are in view, centring
/// them when they were not; left alone when they already are.
void _scrollInto(ScrollController controller, double start, double extent) {
  if (!controller.hasClients) return;
  final position = controller.position;
  if (start >= position.pixels &&
      start + extent <= position.pixels + position.viewportDimension) {
    return;
  }
  final target = (start + extent / 2 - position.viewportDimension / 2).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  controller.animateTo(
    target,
    duration: const Duration(milliseconds: 150),
    curve: Curves.easeOut,
  );
}

/// A search match within a code line: offsets into its text, and whether it
/// is the current match.
typedef _MarkRange = ({int start, int end, bool current});

/// [spans] flattened, with each of [ranges] (in order and not overlapping)
/// marked as a search match.
List<InlineSpan> _markRanges(List<InlineSpan> spans, List<_MarkRange> ranges) {
  final runs = <(String, TextStyle?)>[];
  void flatten(InlineSpan span, TextStyle? inherited) {
    if (span is! TextSpan) return;
    final style = inherited?.merge(span.style) ?? span.style;
    final text = span.text;
    if (text != null && text.isNotEmpty) runs.add((text, style));
    for (final child in span.children ?? const <InlineSpan>[]) {
      flatten(child, style);
    }
  }

  for (final span in spans) {
    flatten(span, null);
  }
  final out = <InlineSpan>[];
  var offset = 0;
  // The ranges are in order, so one cursor walks them once over all the
  // runs: a long, densely highlighted line with many matches stays linear
  // rather than scanning every match for every run.
  var next = 0;
  for (final (text, style) in runs) {
    final end = offset + text.length;
    var at = offset;
    while (next < ranges.length && ranges[next].end <= at) {
      next++;
    }
    for (var r = next; r < ranges.length; r++) {
      final range = ranges[r];
      if (range.start >= end) break;
      if (range.end <= at) continue;
      final from = range.start < at ? at : range.start;
      final to = range.end > end ? end : range.end;
      if (from > at) {
        out.add(
          TextSpan(
            text: text.substring(at - offset, from - offset),
            style: style,
          ),
        );
      }
      out.add(
        markedMatchSpan(
          current: range.current,
          text: text.substring(from - offset, to - offset),
          style: style,
        ),
      );
      at = to;
    }
    if (at < end) {
      out.add(TextSpan(text: text.substring(at - offset), style: style));
    }
    offset = end;
  }
  return out;
}

/// The languages a code fence may name, by every name fences use for them
/// (lowercase): how the panel titles each, and the extension Save gives it.
/// Plain text has no language name; its panel is titled like an unnamed one.
final Map<String, ({String label, String ext})> _codeLanguages = {
  for (final (label, ext, names) in const [
    ('', 'txt', ['text', 'plain', 'plaintext', 'txt']),
    ('Python', 'py', ['python', 'py', 'python3']),
    ('JavaScript', 'js', ['javascript', 'js', 'node']),
    ('JSX', 'jsx', ['jsx']),
    ('TypeScript', 'ts', ['typescript', 'ts']),
    ('TSX', 'tsx', ['tsx']),
    ('Dart', 'dart', ['dart']),
    ('Java', 'java', ['java']),
    ('Kotlin', 'kt', ['kotlin', 'kt']),
    ('Swift', 'swift', ['swift']),
    ('Objective-C', 'm', ['objective-c', 'objc', 'objectivec']),
    ('C', 'c', ['c']),
    ('C++', 'cpp', ['cpp', 'c++', 'cc', 'cxx']),
    ('C#', 'cs', ['csharp', 'cs', 'c#']),
    ('F#', 'fs', ['fsharp', 'f#']),
    ('Go', 'go', ['go', 'golang']),
    ('Rust', 'rs', ['rust', 'rs']),
    ('Ruby', 'rb', ['ruby', 'rb']),
    ('PHP', 'php', ['php']),
    ('Perl', 'pl', ['perl', 'pl']),
    ('Haskell', 'hs', ['haskell', 'hs']),
    ('OCaml', 'ml', ['ocaml']),
    ('VB.NET', 'vb', ['vb', 'vbnet', 'vb.net']),
    ('MATLAB', 'm', ['matlab']),
    ('Shell', 'sh', ['shell', 'sh', 'console']),
    ('Bash', 'sh', ['bash']),
    ('Zsh', 'sh', ['zsh']),
    ('PowerShell', 'ps1', ['powershell', 'ps1', 'pwsh']),
    ('Batch', 'bat', ['batch', 'bat', 'cmd']),
    ('Markdown', 'md', ['markdown', 'md']),
    ('LaTeX', 'tex', ['latex', 'tex']),
    ('HTML', 'html', ['html']),
    ('XML', 'xml', ['xml']),
    ('CSS', 'css', ['css']),
    ('SCSS', 'scss', ['scss']),
    ('JSON', 'json', ['json']),
    ('YAML', 'yaml', ['yaml', 'yml']),
    ('TOML', 'toml', ['toml']),
    ('INI', 'ini', ['ini']),
    ('CSV', 'csv', ['csv']),
    ('SQL', 'sql', ['sql']),
    ('GraphQL', 'graphql', ['graphql', 'gql']),
    ('Protobuf', 'proto', ['protobuf', 'proto']),
  ])
    for (final name in names) name: (label: label, ext: ext),
};

/// How the code panel titles a block in [language]: `Python`, `JavaScript`,
/// `C++` and so on, or an unlisted language with its first letter capital
/// (`vue` → `Vue`). Null when the fence names no language, or plain text.
String? codeLanguageLabel(String language) {
  final lang = language.trim();
  if (lang.isEmpty) return null;
  final known = _codeLanguages[lang.toLowerCase()];
  if (known != null) return known.label.isEmpty ? null : known.label;
  return lang[0].toUpperCase() + lang.substring(1);
}

/// The file name Save offers for a code block in [language]: `code.py` for
/// Python and so on, `code.txt` when the fence names no language. An
/// unlisted language that is already a plausible extension (`vue`, `ini`) is
/// used as is.
@visibleForTesting
String codeFileName(String language) {
  final lang = language.trim().toLowerCase();
  final ext =
      _codeLanguages[lang]?.ext ??
      (RegExp(r'^[a-z0-9]{1,8}$').hasMatch(lang) ? lang : 'txt');
  return 'code.$ext';
}

/// [code] as a fenced code block in [language] (empty for none), for
/// [AppMarkdown] to draw as a code block: its fence longer than any run of
/// backticks in it, so the code can't close the block.
String markdownCodeFence(String code, String language) {
  final longest = RegExp(
    '`+',
  ).allMatches(code).fold(0, (n, m) => math.max(n, m.end - m.start));
  final fence = '`' * math.max(3, longest + 1);
  return '$fence$language\n$code\n$fence';
}

// --------------------------- Inline code ----------------------------------

/// Inline `code` uses the shared transparent chip palette in app and exports.
class _InlineCodeNode extends SpanNode {
  _InlineCodeNode(this.text, this.look, this.matches, this.pass);
  final String text;
  final _Look look;
  final _Matches? matches;
  final WidgetVisitor pass;

  @override
  InlineSpan build() {
    final fg = CodeHighlightPalette.inlineInk(dark: look.dark);
    final border = CodeHighlightPalette.border(dark: look.dark);
    final matches = this.matches;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      baseline: TextBaseline.alphabetic,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 1),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: CodeHighlightPalette.inlineSurface(dark: look.dark),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: border),
        ),
        child: Text.rich(
          matches == null
              ? TextSpan(text: text)
              : TextSpan(
                  children: matches.mark(
                    pass,
                    text,
                    (run) => [TextSpan(text: run)],
                    // The other matches take the prose ink on their tint;
                    // the current one, like any, the dark text on its solid
                    // fill (owner, 2026-12-01, SEARCH-CURRENT B; this was
                    // the dark theme's case alone, DOC-S03).
                    matchForeground: look.scheme.onSurface,
                  ),
                ),
          style: TextStyle(
            fontFamily: _codeFont,
            fontFamilyFallback: _codeFallback,
            fontSize: look.fontSize - 1.5,
            height: 1.2,
            color: fg,
          ),
        ),
      ),
    );
  }
}

// --------------------------- Table cells ----------------------------------

/// A table cell (`td`/`th`) whose content is always horizontally centered,
/// overriding markdown_widget's default (headers centered, body left-aligned).
class _CenteredCellNode extends ElementNode {
  @override
  InlineSpan build() {
    final span = childrenSpan;
    return WidgetSpan(
      child: Align(
        alignment: Alignment.center,
        child: _withLinkFocus(
          span,
          Text.rich(span, textAlign: TextAlign.center),
        ),
      ),
    );
  }
}

// ------------------------------- LaTeX ------------------------------------

const _latexTag = 'latex';

SpanNodeGeneratorWithTag _latexGenerator(_Look look) =>
    SpanNodeGeneratorWithTag(
      tag: _latexTag,
      generator: (e, config, visitor) => look.drawing
          ? _LatexNode(e.attributes, e.textContent, config, look.scheme)
          // Math holds no search matches, so counting need not parse it.
          : TextNode(),
    );

/// The pattern Chat's Markdown parser finds a formula with.
@visibleForTesting
RegExp get latexSyntaxPattern => _LatexSyntax().pattern;

class _LatexSyntax extends m.InlineSyntax {
  // Block `$$…$$` OR inline `$…$`. The inline branch uses the standard KaTeX
  // auto-render currency heuristic so prose money never becomes math: the
  // opening `$` must not be followed by whitespace or a digit, and the closing
  // `$` must not be preceded by whitespace nor followed by a digit. Without
  // this, a line like "$1.5B … $1.5 billion" matched as one inline-math span
  // and swallowed the surrounding `**bold**` markers, leaking raw `**`.
  // Read-aloud leaves out what this matches (`_formula` in
  // tts_segmenter.dart): change the two together.
  //
  // The inline content, once `(?:\\.|[^\$])*?`, is spelled out a run of
  // backslashes at a time, as `_formula` spells it, and finds the same
  // matches: there a backslash could be taken alone or with the next
  // character, so a run of them could be split in exponentially many ways,
  // all tried before a match failed ("$env:Path" and eight "C:\\Tools\\bin;"
  // took 12 s). A run here is taken whole, with the "$" after it escaped or
  // closing in the order that pattern tried them: after an odd run escaped
  // first, after an even one closing first.
  _LatexSyntax()
    : super(
        r'(\$\$[\s\S]+?\$\$)|(\$(?![\s\d])'
        r'(?:[^\$\\]|(?:\\\\)*\\\$|\\(?:\\\\)*(?=\$)|\\(?:\\\\)*(?![\\$])'
        r'|(?:\\\\)+(?!\\)|\\(?:\\\\)*\\\$)*?'
        r'(?<!\s)\$(?!\d))',
      );

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    final matchValue = match.input.substring(match.start, match.end);
    String content = '';
    var isInline = true;
    const block = r'$$';
    const inline = r'$';
    if (matchValue.startsWith(block) &&
        matchValue.endsWith(block) &&
        matchValue != block) {
      content = matchValue.substring(2, matchValue.length - 2);
      isInline = false;
    } else if (matchValue.startsWith(inline) &&
        matchValue.endsWith(inline) &&
        matchValue != inline) {
      content = matchValue.substring(1, matchValue.length - 1);
    }
    final el = m.Element.text(_latexTag, matchValue)
      ..attributes['content'] = content
      ..attributes['isInline'] = '$isInline';
    parser.addNode(el);
    return true;
  }
}

class _LatexNode extends SpanNode {
  _LatexNode(this.attributes, this.textContent, this.config, this.scheme);
  final Map<String, String> attributes;
  final String textContent;
  final MarkdownConfig config;
  final ColorScheme scheme;

  @override
  InlineSpan build() {
    final content = attributes['content'] ?? '';
    final isInline = attributes['isInline'] == 'true';
    final style = parentStyle ?? config.p.textStyle;
    if (content.isEmpty) return TextSpan(style: style, text: textContent);
    final math = Math.tex(
      content,
      mathStyle: MathStyle.text,
      textStyle: style,
      // A display formula that fails centres its wrapped lines, as its
      // Center does a one-line one (owner, 2026-11-11, XC-49); inline ones
      // stay in the sentence's flow.
      onErrorFallback: (e) => Text(
        textContent,
        style: style.copyWith(color: scheme.error),
        textAlign: isInline ? null : TextAlign.center,
      ),
    );
    // A formula that parsed is drawn partly outside text (see [MathBox]); a
    // failed one is text, its glyphs read as any paragraph's.
    final formula = math.parseError == null ? MathBox(child: math) : math;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: isInline
          ? formula
          : Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 12),
              child: Center(child: formula),
            ),
    );
  }
}

/// A formula, laid out and painted as its [child] is. flutter_math draws a
/// radical, a brace, a fraction's or an array's rule with pictures and
/// painters of its own, outside text, so a reader of what a reply draws (the
/// share screen's fade, CHAT-35 line 1) takes a [RenderMathBox] as drawn to
/// its bottom.
class MathBox extends SingleChildRenderObjectWidget {
  const MathBox({super.key, required Widget super.child});

  @override
  RenderMathBox createRenderObject(BuildContext context) => RenderMathBox();
}

/// [MathBox]'s box: its child's size and pixels.
class RenderMathBox extends RenderProxyBox {}

// ----------------------------- Citations ----------------------------------

const _citationTag = 'citation';

SpanNodeGeneratorWithTag _citationGenerator(_Look look) =>
    SpanNodeGeneratorWithTag(
      tag: _citationTag,
      generator: (e, config, visitor) => _CitationNode(
        e.attributes['numbers'] ?? '',
        look.accent,
        look.accentText,
        look.citations,
        look.fontSize,
      ),
    );

/// The numbers the inside of a citation marker names, in order: "3",
/// "3, 5", and a range "3-5", which names 3, 4 and 5, one badge each, in the
/// reply, its search and the shared page (owner, 2026-11-28, CHAT-57.10 A).
/// A hyphen that doesn't join a range running up ("5-3", "3-") separates
/// numbers, as before. Null when a range names more numbers than [limit]
/// (the sources there are, so one of them has none) or a number can't be
/// read.
List<int>? citationMarkerNumbers(String inside, {required int limit}) {
  final numbers = <int>[];
  final parts = inside
      .replaceAll(RegExp(r'\s*-\s*'), '-')
      .split(RegExp(r'[,\s]+'))
      .where((part) => part.isNotEmpty);
  for (final part in parts) {
    final range = RegExp(r'^(\d+)-(\d+)$').firstMatch(part);
    final from = range == null ? null : int.tryParse(range[1]!);
    final to = range == null ? null : int.tryParse(range[2]!);
    if (from != null && to != null && from <= to) {
      if (to - from >= limit) return null;
      for (var n = from; n <= to; n++) {
        numbers.add(n);
      }
      continue;
    }
    for (final piece in part.split('-')) {
      if (piece.isEmpty) continue;
      final n = int.tryParse(piece);
      if (n == null) return null;
      numbers.add(n);
    }
  }
  return numbers;
}

/// An inline web-search citation marker: `[2]`, `[3, 5]`, `[3-5]`, brackets
/// holding ONLY digits, commas, spaces and hyphens, its inside the first
/// group. It is read wherever it stands, right after a word or number too
/// ("October 2025[4]"), but never as a link's text (`[1](url)`); real
/// bracketed text like `[TODO]` is no marker. The reply, Copy
/// (`chatClipboardText`) and the shared page read markers with it alike
/// (owner, 2026-11-29, CITE-SHARE-SPACE A).
const citationMarkerPattern = r'\[\s*(\d[\d,\s-]*)\](?!\()';

/// The numbers a citation marker whose inside is [inside] draws as badges,
/// one each ([citationMarkerNumbers]), when every one of them has a source
/// in [sources]; null when the marker stays text, as typed: it names a
/// number with no source, or none. The reply badges, Copy leaves out and
/// the shared page links exactly these (owner, 2026-11-28, CHAT-57.10 A;
/// owner, 2026-11-29, CITE-COPY B).
List<int>? citedNumbers(String inside, Set<int> sources) {
  final named = citationMarkerNumbers(inside, limit: sources.length);
  if (named == null || named.isEmpty || !named.every(sources.contains)) {
    return null;
  }
  return named;
}

/// Whether the citation marker [match] ([citationMarkerPattern], its input
/// the text it was found in) is part of a reference-style link, which the
/// reply and the shared page draw as a link, never badges: its numbers are a
/// label [defined] knows ("[1]" beside "[1]: https://…", and that
/// definition's own "[1]", which the reply doesn't show), or a defined
/// label follows it ("[1][notes]", "[1][]"). Copy keeps such a marker as
/// typed, as it keeps an inline link "[1](https://…)".
bool citationMarkerInLink(Match match, bool Function(String label) defined) {
  if (defined(match[1]!.trim())) return true;
  final label = RegExp(
    r'^\[([^\]\n]*)\]',
  ).firstMatch(match.input.substring(match.end));
  if (label == null) return false;
  return defined(
    (label[1]!.isEmpty ? match[1]! : label[1]!)
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ')
        .toLowerCase(),
  );
}

/// The link labels [data]'s reference definitions ("[1]: https://…") give,
/// as the reply reads them ([citationMarkerInLink]); none when the reply is
/// shown as typed.
Set<String> markdownLinkLabels(String data) => replyOrTyped(() {
  final document = m.Document(
    extensionSet: m.ExtensionSet.none,
    blockSyntaxes: replyBlockSyntaxes(m.ExtensionSet.gitHubFlavored),
    encodeHtml: false,
  );
  m.BlockParser(
    patchMarkdown(
      data,
    ).split(WidgetVisitor.defaultSplitRegExp).map(m.Line.new).toList(),
    document,
  ).parseLines();
  return document.linkReferences.keys.toSet();
}, () => const <String>{});

/// Matches inline web-search citations ([citationMarkerPattern]). A marker
/// becomes badges only when every number it names has a source
/// ([citedNumbers]) and it is no reference-style link's part
/// ([citationMarkerInLink]); otherwise it stays text or the link.
class _CitationSyntax extends m.InlineSyntax {
  _CitationSyntax(this.numbers) : super(citationMarkerPattern);

  final Set<int> numbers;

  @override
  bool tryMatch(m.InlineParser parser, [int? startMatchPos]) {
    final match = pattern.matchAsPrefix(
      parser.source,
      startMatchPos ?? parser.pos,
    );
    if (match != null &&
        citationMarkerInLink(
          match,
          parser.document.linkReferences.containsKey,
        )) {
      return false;
    }
    return super.tryMatch(parser, startMatchPos);
  }

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    if (citedNumbers(match[1]!, numbers) == null) {
      parser.addNode(m.Text(match[0]!));
      return true;
    }
    parser.addNode(
      m.Element.text(_citationTag, match[0]!)
        ..attributes['numbers'] = match[1]!.trim(),
    );
    return true;
  }
}

class _CitationNode extends SpanNode {
  _CitationNode(
    this.numbers,
    this.accent,
    this.ink,
    this.citations,
    this.fontSize,
  );
  final String numbers;

  /// The pill's tint.
  final Color accent;

  /// The number's colour on it.
  final Color ink;
  final Map<int, Citation> citations;

  /// The size of the prose this badge sits in, so it scales with it.
  final double fontSize;

  @override
  InlineSpan build() {
    // "3, 5" / "3-5" → one badge for each number named: 3 and 5, or 3, 4
    // and 5.
    final parts =
        citationMarkerNumbers(numbers, limit: citations.length) ?? const [];
    if (parts.isEmpty) return const TextSpan(text: '');
    return TextSpan(
      children: [
        for (final n in parts)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _badge(n.toString()),
          ),
      ],
    );
  }

  Widget _badge(String n) {
    // A known citation number → tappable, opens its source URL; otherwise the
    // badge is inert (the model cited a number with no matching source).
    final cite = citations[int.tryParse(n)];
    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        n,
        textAlign: TextAlign.center,
        style: TextStyle(
          // Follows the text it sits in, like the inline-code and caption
          // sizes above. A literal here left the badge stranded at 11 while
          // the prose around it grew.
          fontSize: fontSize - 3,
          height: 1.1,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
      ),
    );
    final pill = Padding(
      // IntrinsicWidth-free sizing: no `alignment` and mainAxisSize.min so the
      // pill hugs its digit instead of expanding to the full line width.
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      // A source's badge is a keyboard stop, as a link is (XC-70.14 A).
      child: cite == null ? body : _BadgeFocus(url: cite.url, child: body),
    );
    if (cite == null) return pill;
    return Tooltip(
      message: cite.title.isEmpty ? cite.url : cite.title,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          // Opaque so the ENTIRE badge area (including the pill's padding, not
          // just the painted glyph) is tappable.
          behavior: HitTestBehavior.opaque,
          child: Builder(
            builder: (context) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => openMarkdownLink(context, cite.url),
              child: pill,
            ),
          ),
        ),
      ),
    );
  }
}

/// A citation badge as a keyboard stop: Enter or Space opens its source as
/// a tap does, and while the keyboard is used and it has the focus, the
/// links' ring is drawn around it ([_LinkFocus]; XC-70.14 A).
class _BadgeFocus extends StatefulWidget {
  const _BadgeFocus({required this.url, required this.child});
  final String url;
  final Widget child;

  @override
  State<_BadgeFocus> createState() => _BadgeFocusState();
}

class _BadgeFocusState extends State<_BadgeFocus> {
  bool _ringed = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    // The badge's tap is its semantics; the focus is for the keyboard.
    includeFocusSemantics: false,
    mouseCursor: MouseCursor.defer,
    onShowFocusHighlight: (show) => setState(() => _ringed = show),
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) => openMarkdownLink(context, widget.url),
      ),
    },
    child: _RingBox(
      color: _ringed ? Theme.of(context).colorScheme.primary : null,
      child: widget.child,
    ),
  );
}

/// Paints the links' focus ring around its child while [color] is set.
class _RingBox extends SingleChildRenderObjectWidget {
  const _RingBox({required this.color, required super.child});
  final Color? color;

  @override
  _RenderRingBox createRenderObject(BuildContext context) =>
      _RenderRingBox(color);

  @override
  void updateRenderObject(BuildContext context, _RenderRingBox renderObject) =>
      renderObject.color = color;
}

class _RenderRingBox extends RenderProxyBox {
  _RenderRingBox(this._color);

  Color? _color;
  set color(Color? value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_color case final color?) {
      _paintLinkRing(context.canvas, offset & size, color);
    }
  }
}

/// The ring a focused link or badge in a reply draws around [box]:
/// LinkedText's, 2 px in [color], 2 px outside it, with 4 px corners.
void _paintLinkRing(Canvas canvas, Rect box, Color color) => canvas.drawRRect(
  RRect.fromRectAndRadius(box.inflate(2), const Radius.circular(4)),
  Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2,
);

// ------------------------------ Link focus ---------------------------------

/// A Markdown link's text: its spans under one, so the text it sits in can
/// find where the link is drawn and make it a keyboard stop ([_LinkFocus]).
class _LinkSpan extends TextSpan {
  const _LinkSpan({required this.url, super.children});

  /// The link's address.
  final String url;

  @override
  bool operator ==(Object other) =>
      super == other && other is _LinkSpan && other.url == url;

  @override
  int get hashCode => Object.hash(super.hashCode, url);
}

/// A link's place in the text of a paragraph: its characters, as the
/// paragraph lays them out, and its address.
typedef _LinkRange = ({int start, int end, String url});

/// Where each [_LinkSpan] sits in [span]'s text, counted as its paragraph
/// counts it: a widget in the text is one character. Widgets are texts of
/// their own and aren't looked into.
List<_LinkRange> _linkRanges(InlineSpan span) {
  final ranges = <_LinkRange>[];
  var offset = 0;
  void walk(InlineSpan span) {
    if (span is TextSpan) {
      final start = offset;
      offset += span.text?.length ?? 0;
      for (final child in span.children ?? const <InlineSpan>[]) {
        walk(child);
      }
      if (span is _LinkSpan && offset > start) {
        ranges.add((start: start, end: offset, url: span.url));
      }
    } else if (span is PlaceholderSpan) {
      offset += 1;
    }
  }

  walk(span);
  return ranges..sort((a, b) => a.start - b.start);
}

/// [text], which draws [span], with the links in it as keyboard stops.
Widget _withLinkFocus(InlineSpan span, Widget text) {
  final links = _linkRanges(span);
  return links.isEmpty ? text : _LinkFocus(links: links, child: text);
}

/// [child], a text holding [links], with each link a keyboard stop (owner,
/// 2026-11-25, XC-70.14 A): Tab reaches the links in reading order, with
/// the citation badges and the other controls around them; while the
/// keyboard is used, the focused one is ringed line by line as LinkedText
/// rings its phrase; and Enter or Space opens it as a tap does, asking
/// first for an unusual address ([openMarkdownLink]). Each stop is a box
/// over its link's first line that takes no pointer, so a tap or a click
/// still reaches the text, and reads nothing, so a screen reader still
/// reads the link in the text. The text itself is unchanged, so its layout,
/// its selection and its copy are too.
class _LinkFocus extends StatefulWidget {
  const _LinkFocus({required this.links, required this.child});
  final List<_LinkRange> links;
  final Widget child;

  @override
  State<_LinkFocus> createState() => _LinkFocusState();
}

class _LinkFocusState extends State<_LinkFocus> {
  /// One per link; kept as long as this text, so a reply that streams in
  /// keeps the focus on its link.
  final _nodes = <FocusNode>[];

  /// The link whose ring is drawn.
  int? _ringed;

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final links = widget.links;
    while (_nodes.length < links.length) {
      _nodes.add(FocusNode(debugLabel: 'Reply link ${_nodes.length + 1}'));
    }
    return _LinkFocusLayout(
      links: links,
      ringed: _ringed,
      color: Theme.of(context).colorScheme.primary,
      children: [
        widget.child,
        for (final (i, link) in links.indexed)
          FocusableActionDetector(
            focusNode: _nodes[i],
            // The link's span is its semantics node; the focus is for the
            // keyboard.
            includeFocusSemantics: false,
            mouseCursor: MouseCursor.defer,
            onShowFocusHighlight: (show) => setState(() {
              if (show) {
                _ringed = i;
              } else if (_ringed == i) {
                _ringed = null;
              }
            }),
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) => openMarkdownLink(context, link.url),
              ),
            },
            child: const SizedBox.expand(),
          ),
      ],
    );
  }
}

/// Lays its first child, the text, out as it is, and each other child, the
/// stop of the link of that index, over the link's first line.
class _LinkFocusLayout extends MultiChildRenderObjectWidget {
  const _LinkFocusLayout({
    required this.links,
    required this.ringed,
    required this.color,
    required super.children,
  });

  final List<_LinkRange> links;
  final int? ringed;
  final Color color;

  @override
  _RenderLinkFocus createRenderObject(BuildContext context) =>
      _RenderLinkFocus(links: links, ringed: ringed, color: color);

  @override
  void updateRenderObject(BuildContext context, _RenderLinkFocus renderObject) {
    renderObject
      ..links = links
      ..ringed = ringed
      ..color = color;
  }
}

class _LinkFocusParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderLinkFocus extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _LinkFocusParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _LinkFocusParentData> {
  _RenderLinkFocus({
    required this._links,
    required this._ringed,
    required this._color,
  });

  List<_LinkRange> _links;
  set links(List<_LinkRange> value) {
    if (_sameLinks(value, _links)) return;
    _links = value;
    markNeedsLayout();
  }

  static bool _sameLinks(List<_LinkRange> a, List<_LinkRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  int? _ringed;
  set ringed(int? value) {
    if (value == _ringed) return;
    _ringed = value;
    markNeedsPaint();
  }

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  /// Per link, its lines as drawn, in this box's coordinates; set by each
  /// layout.
  List<List<Rect>> _lines = const [];

  RenderBox get _text => firstChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _LinkFocusParentData) {
      child.parentData = _LinkFocusParentData();
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _text.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _text.getMaxIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) =>
      _text.getMinIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _text.getMaxIntrinsicHeight(width);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      _text.getDistanceToActualBaseline(baseline);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _text.getDryLayout(constraints);

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => _text.getDryBaseline(constraints, baseline);

  /// The paragraph [box] draws, found down its line of single children.
  static RenderParagraph? _paragraph(RenderObject box) {
    RenderObject? node = box;
    while (node != null && node is! RenderParagraph) {
      RenderObject? only;
      var count = 0;
      node.visitChildren((child) {
        only ??= child;
        count++;
      });
      node = count == 1 ? only : null;
    }
    return node as RenderParagraph?;
  }

  /// [link]'s boxes in [paragraph], one per line, in this box's coordinates.
  List<Rect> _linesOf(RenderParagraph paragraph, _LinkRange link) {
    final length = paragraph.text
        .toPlainText(includeSemanticsLabels: false)
        .length;
    if (link.end > length) return const [];
    final lines = <Rect>[];
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: link.start, extentOffset: link.end),
    )) {
      final rect = box.toRect();
      if (lines.isNotEmpty &&
          rect.top < lines.last.bottom &&
          lines.last.top < rect.bottom) {
        lines.last = lines.last.expandToInclude(rect);
      } else {
        lines.add(rect);
      }
    }
    final transform = paragraph.getTransformTo(this);
    return [
      for (final line in lines) MatrixUtils.transformRect(transform, line),
    ];
  }

  @override
  void performLayout() {
    final text = _text;
    text.layout(constraints, parentUsesSize: true);
    size = text.size;
    final paragraph = _paragraph(text);
    final lines = <List<Rect>>[];
    var child = childAfter(text);
    for (var i = 0; child != null; i++) {
      final drawn = paragraph != null && i < _links.length
          ? _linesOf(paragraph, _links[i])
          : const <Rect>[];
      lines.add(drawn);
      final first = drawn.isEmpty ? Rect.zero : drawn.first;
      child.layout(BoxConstraints.tight(first.size));
      (child.parentData! as _LinkFocusParentData).offset = first.topLeft;
      child = childAfter(child);
    }
    _lines = lines;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
    final ringed = _ringed;
    if (ringed == null || ringed >= _lines.length) return;
    for (final line in _lines[ringed]) {
      _paintLinkRing(context.canvas, line.shift(offset), _color);
    }
  }

  /// Only the text: a tap or a click on a link reaches its span.
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final text = _text;
    final data = text.parentData! as _LinkFocusParentData;
    return result.addWithPaintOffset(
      offset: data.offset,
      position: position,
      hitTest: (result, transformed) =>
          text.hitTest(result, position: transformed),
    );
  }
}

// ----------------------------- Word Tap ----------------------------------

const _wordTapTag = 'word_tap';

SpanNodeGeneratorWithTag _wordTapGenerator(_Look look, _Matches? matches) =>
    SpanNodeGeneratorWithTag(
      tag: _wordTapTag,
      // Pass the PARAGRAPH style through: the node used to build its own
      // TextStyle with no fontSize, so a tappable word rendered smaller than
      // the prose around it.
      generator: (e, config, visitor) => _WordTapNode(
        e.attributes['word'] ?? '',
        look.wordTap,
        config.p.textStyle,
        look.accentText,
        matches,
        visitor,
      ),
    );

class _WordTapSyntax extends m.InlineSyntax {
  _WordTapSyntax() : super(r'\[\[([^\]]+)\]\]');

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    parser.addNode(
      m.Element.text(_wordTapTag, match[1]!)..attributes['word'] = match[1]!,
    );
    return true;
  }
}

/// The recognizer for a tappable word, owned by its [_WordTaps].
typedef _WordTapFor = TapGestureRecognizer Function(String word);

/// Owns the recognizers of an [AppMarkdown]'s tappable words, one per word,
/// kept across rebuilds and disposed with it. A TextSpan leaves disposing its
/// recognizer to its owner, so making them while building left a new set
/// behind on every rebuild of a streamed explanation.
class _WordTaps extends StatefulWidget {
  const _WordTaps({required this.onWordTap, required this.builder});

  final ValueChanged<String>? onWordTap;
  final Widget Function(
    BuildContext context,
    _WordTapFor? wordTap,
    _WordTapFor linkTap,
    FocusNode selectionFocus,
  )
  builder;

  @override
  State<_WordTaps> createState() => _WordTapsState();
}

class _WordTapsState extends State<_WordTaps> {
  final _byWord = <String, TapGestureRecognizer>{};
  final _byLink = <String, TapGestureRecognizer>{};

  /// The reply's selection's own focus, which Tab skips (XC-70.14 A).
  final _selectionFocus = FocusNode(
    debugLabel: 'AppMarkdown selection',
    skipTraversal: true,
  );

  TapGestureRecognizer _linkFor(String url) => _byLink.putIfAbsent(
    url,
    () => TapGestureRecognizer()..onTap = () => openMarkdownLink(context, url),
  );

  TapGestureRecognizer _recognizerFor(String word) => _byWord.putIfAbsent(
    word,
    () => TapGestureRecognizer()..onTap = () => widget.onWordTap?.call(word),
  );

  @override
  void dispose() {
    for (final recognizer in _byWord.values) {
      recognizer.dispose();
    }
    for (final recognizer in _byLink.values) {
      recognizer.dispose();
    }
    _selectionFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    widget.onWordTap == null ? null : _recognizerFor,
    _linkFor,
    _selectionFocus,
  );
}

/// The package's link styling and trailing-space workaround, with recognizers
/// owned by the document rather than allocated during each span build.
///
/// The package ends every link with a space, so a tap past the end of a line
/// that ends in the link opens nothing. It drew a gap, and a selection
/// copied it, before whatever follows the link ("see the EU page .",
/// 另见欧盟页面 。), so the space now comes only where nothing follows the
/// link on its line: at the end of its paragraph, heading, list item or
/// cell, or before a line break (owner, 2026-11-24, XC-69 line 1 A).
/// Followed by a character, the line goes on past the link at least to that
/// character, which a word can't leave behind on a line of its own (a full
/// stop, a comma, a closing bracket) or which begins with a space.
class _OwnedLinkNode extends LinkNode {
  _OwnedLinkNode(super.attributes, super.linkConfig, this.tapFor);
  final _WordTapFor tapFor;

  @override
  InlineSpan build() {
    final tap = tapFor(attributes['href'] ?? '');
    InlineSpan link(InlineSpan span) {
      if (span is TextSpan) {
        return TextSpan(
          text: span.text,
          children: span.children?.map(link).toList(),
          style: span.style,
          recognizer: tap,
          onEnter: span.onEnter,
          onExit: span.onExit,
          semanticsLabel: span.semanticsLabel,
          locale: span.locale,
          spellOut: span.spellOut,
        );
      }
      if (span is WidgetSpan) {
        return WidgetSpan(
          // The link's own keyboard stop opens it ([_LinkFocus]).
          child: InkWell(
            onTap: tap.onTap,
            canRequestFocus: false,
            child: span.child,
          ),
          alignment: span.alignment,
          baseline: span.baseline,
          style: span.style,
        );
      }
      return span;
    }

    return TextSpan(
      children: [
        _LinkSpan(
          url: attributes['href'] ?? '',
          children: [for (final child in children) link(child.build())],
        ),
        if (children.isNotEmpty && !_followedOnItsLine)
          const TextSpan(text: ' '),
      ],
    );
  }

  /// Whether the link's line goes on after it: the first thing drawn after
  /// it, up through the bold, italic or struck-through text around it but
  /// not past its paragraph (or heading, list item, cell), is not a line
  /// break.
  bool get _followedOnItsLine {
    SpanNode node = this;
    while (true) {
      final parent = node.parent;
      if (parent is! ElementNode) return false;
      final siblings = parent.children;
      for (final next in siblings.skip(siblings.indexOf(node) + 1)) {
        final first = _firstDrawn(next);
        if (first != null) return !first.startsWith('\n');
      }
      if (parent is! StrongNode && parent is! EmNode && parent is! DelNode) {
        return false;
      }
      node = parent;
    }
  }

  /// The text [node] draws first, a line break as `\n` and anything else
  /// drawn (code, a formula, a picture) as U+FFFC; null when it draws
  /// nothing.
  static String? _firstDrawn(SpanNode node) => switch (node) {
    BrNode() => '\n',
    TextNode(:final text) ||
    _TextRunNode(:final text) => text.isEmpty ? null : text,
    _WordTapNode(:final word) => word.isEmpty ? null : word,
    ElementNode(:final children) =>
      children.map(_firstDrawn).nonNulls.firstOrNull,
    _ => '\uFFFC',
  };
}

class _WordTapNode extends SpanNode {
  _WordTapNode(
    this.word,
    this.wordTap,
    this.baseStyle,
    this.ink,
    this.matches,
    this.pass,
  );
  final String word;
  final _WordTapFor? wordTap;

  /// The surrounding paragraph's style, so the word matches the prose size.
  final TextStyle baseStyle;
  final Color ink;
  final _Matches? matches;
  final WidgetVisitor pass;

  @override
  InlineSpan build() {
    if (word.isEmpty) return const TextSpan(text: '');
    // No handler → plain text, so a stray marker never renders as a dead link.
    // A TextSpan (not a WidgetSpan) keeps the word inline with the sentence
    // and inheriting its metrics, rather than becoming an oddly-sized box.
    final tap = wordTap?.call(word);
    final style = tap == null
        ? baseStyle
        : baseStyle.copyWith(color: ink, fontWeight: FontWeight.w600);
    TextSpan run(String text) =>
        TextSpan(text: text, style: style, recognizer: tap);
    final matches = this.matches;
    if (matches == null) return run(word);
    return TextSpan(children: matches.mark(pass, word, (text) => [run(text)]));
  }
}

/// Draws one more frame once a container nested in a reply's selection has
/// taken its pieces. It joins the container above it as soon as it has
/// content, but that container takes it only at the end of a frame, and none
/// may follow: a long-press before the next one picked a word from another
/// block (a table cell's gave "." from the paragraph before it). A list
/// item's container also draws one once it is given its text
/// ([_CopyMarkerDelegate.add]).
void _registerNow() => SchedulerBinding.instance.ensureVisualUpdate();
