import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'reaching_target.dart';
import 'search_box.dart';

/// Backgrounds that mark search matches: every match, and the current one.
abstract final class SearchMarks {
  /// Every match but the current one: a light tint of the app's orange,
  /// its text in its own ink.
  static final Color match = AppColors.systemOrange.withValues(alpha: 0.25);

  /// The current match: the app's orange at full strength, the one solid,
  /// saturated patch among the tinted matches, 1.7:1 from their fill in the
  /// light theme and 6.7:1 in the dark (owner, 2026-12-01, SEARCH-CURRENT B;
  /// it was the same orange at 60%, 1.3:1 and 2.6:1).
  static const Color current = AppColors.systemOrange;

  /// The ink of all the text in the current match, in both themes and
  /// whatever its own colour (a link, a word, inline code, a line of code):
  /// the dark text, 8.2:1 on [current], where the dark theme's light text
  /// would read 2.1:1.
  static final Color currentInk = AppColors.ink(Brightness.light);

  /// The outline of the current match when it is a whole block (a code block
  /// whose match is folded away). A block is tinted only lightly, as filling
  /// it with [current] would drown the colors of the code in it.
  static Color get currentOutline => AppColors.systemOrange;
}

/// Every case-insensitive occurrence of [query], as a pattern.
RegExp searchPattern(String query) =>
    RegExp(RegExp.escape(query), caseSensitive: false);

/// How many times [query] occurs in [text] shown as it is, not as markdown:
/// what a search through it counts, and what [searchMarkedSpan] marks.
int plainSearchCount(String text, String query) =>
    query.isEmpty ? 0 : searchPattern(query).allMatches(text).length;

class SearchText {
  const SearchText(this.runs, {this.folded = const []});
  final List<String> runs;
  final List<String> folded;

  int count(String query) {
    if (query.isEmpty) return 0;
    final pattern = searchPattern(query);
    return runs.fold(
          0,
          (count, run) => count + pattern.allMatches(run).length,
        ) +
        folded.where(pattern.hasMatch).length;
  }
}

/// Keeps only the latest content for each message, independent of the query.
class SearchTextCache {
  final _entries = <String, ({String source, SearchText text})>{};

  SearchText text(String id, String source, SearchText Function(String) parse) {
    final entry = _entries[id];
    if (entry != null && entry.source == source) return entry.text;
    final text = parse(source);
    _entries[id] = (source: source, text: text);
    return text;
  }

  void retain(Iterable<String> ids) {
    final keep = ids.toSet();
    _entries.removeWhere((id, _) => !keep.contains(id));
  }
}

/// [text] as spans with its matches of [pattern] marked, numbered on from
/// [first] in reading order; the one numbered [current] is marked as the
/// current match. [spansOf] draws each run of the text, matched or not.
/// An optional [matchForeground] overrides the inherited ink of the other
/// matches on their tint; [spansOf] should leave the matched children's
/// colour unset to inherit it. The current match is always in
/// [SearchMarks.currentInk] ([markedMatchSpan]).
List<InlineSpan> markMatches(
  String text,
  RegExp pattern, {
  required int first,
  required int current,
  required List<InlineSpan> Function(String run) spansOf,
  Color? matchForeground,
}) {
  final out = <InlineSpan>[];
  var number = first;
  var at = 0;
  for (final m in pattern.allMatches(text)) {
    if (m.start > at) out.addAll(spansOf(text.substring(at, m.start)));
    final isCurrent = number++ == current;
    out.add(
      markedMatchSpan(
        current: isCurrent,
        children: spansOf(text.substring(m.start, m.end)),
        style: matchForeground == null
            ? null
            : TextStyle(color: matchForeground),
      ),
    );
    at = m.end;
  }
  if (at < text.length) out.addAll(spansOf(text.substring(at)));
  return out;
}

/// One match, in [style] on its [SearchMarks] background. The current match
/// is a [CurrentMatchSpan], so its list can find it and bring it into view,
/// and all its text, in [style] or [children] whatever their own colour, is
/// drawn in [SearchMarks.currentInk] on the solid [SearchMarks.current].
TextSpan markedMatchSpan({
  required bool current,
  String? text,
  List<InlineSpan>? children,
  TextStyle? style,
  GestureRecognizer? recognizer,
  MouseCursor? mouseCursor,
}) {
  if (!current) {
    return TextSpan(
      text: text,
      children: children,
      style: (style ?? const TextStyle()).copyWith(
        backgroundColor: SearchMarks.match,
      ),
      recognizer: recognizer,
      mouseCursor: mouseCursor,
    );
  }
  return CurrentMatchSpan(
    text: text,
    children: children?.map(_inCurrentInk).toList(),
    style: _currentInkStyle(
      style ?? const TextStyle(),
    ).copyWith(backgroundColor: SearchMarks.current),
    recognizer: recognizer,
    mouseCursor: mouseCursor,
  );
}

/// [style] with its text, and any line it draws through or under it (a
/// link's), in [SearchMarks.currentInk].
TextStyle _currentInkStyle(TextStyle style) => style.copyWith(
  color: SearchMarks.currentInk,
  decorationColor: SearchMarks.currentInk,
);

/// [span], a run inside the current match, with every colour of its own
/// (a link's blue, a word's accent, prose's light ink in the dark theme) in
/// [SearchMarks.currentInk]; a run with no style inherits it from the
/// match, and a widget in the text is kept as it is. The runs are those a
/// host's spansOf draws, plain [TextSpan]s.
InlineSpan _inCurrentInk(InlineSpan span) {
  if (span is! TextSpan) return span;
  final style = span.style;
  return TextSpan(
    text: span.text,
    children: span.children?.map(_inCurrentInk).toList(),
    style: style == null ? null : _currentInkStyle(style),
    recognizer: span.recognizer,
    mouseCursor: span.mouseCursor,
    onEnter: span.onEnter,
    onExit: span.onExit,
    semanticsLabel: span.semanticsLabel,
    semanticsIdentifier: span.semanticsIdentifier,
    locale: span.locale,
    spellOut: span.spellOut,
  );
}

/// The span of the current search match (see [markedMatchSpan]), found
/// after layout by [revealCurrentMatch].
class CurrentMatchSpan extends TextSpan {
  const CurrentMatchSpan({
    super.text,
    super.children,
    super.style,
    super.recognizer,
    super.mouseCursor,
  });
}

/// Tags [child] as the current search match when the match is a box rather
/// than a run of text (a code block whose match is folded away), so
/// [revealCurrentMatch] can find it.
class CurrentMatchBox extends StatelessWidget {
  const CurrentMatchBox({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MetaData(metaData: const _CurrentMatchTag(), child: child);
}

class _CurrentMatchTag {
  const _CurrentMatchTag();
}

/// Scrolls the current search match laid out under [root] into view, with
/// [margin] of room around it, through every scrollable it sits in (a code
/// line's own sideways scroll as well as the list). False when it is not
/// laid out under [root], as when its row has not been built.
bool revealCurrentMatch(
  RenderObject root, {
  required EdgeInsets margin,
  Duration duration = Duration.zero,
  Curve curve = Curves.ease,
}) {
  RenderObject? target;
  Rect? rect;
  void visit(RenderObject object) {
    if (target != null) return;
    // A row kept alive outside the list's reach keeps a stale layout that is
    // nowhere on screen.
    final data = object.parentData;
    if (data is SliverMultiBoxAdaptorParentData && data.keptAlive) return;
    if (object is RenderBox && !object.hasSize) return;
    if (object is RenderMetaData && object.metaData is _CurrentMatchTag) {
      target = object;
      rect = Offset.zero & object.size;
      return;
    }
    final boxes = switch (object) {
      RenderParagraph(:final text) => switch (_currentMatchRange(text)) {
        final range? => object.getBoxesForSelection(range),
        null => null,
      },
      RenderEditable(:final text?) => switch (_currentMatchRange(text)) {
        final range? => object.getBoxesForSelection(range),
        null => null,
      },
      _ => null,
    };
    if (boxes != null && boxes.isNotEmpty) {
      target = object;
      rect = boxes
          .map((box) => box.toRect())
          .reduce((a, b) => a.expandToInclude(b));
      return;
    }
    object.visitChildren(visit);
  }

  visit(root);
  final found = target;
  if (found == null) return false;
  found.showOnScreen(
    rect: margin.inflateRect(rect!),
    duration: duration,
    curve: curve,
  );
  return true;
}

/// Where the [CurrentMatchSpan] under [root] sits in its text, or null when
/// it is not there.
TextSelection? _currentMatchRange(InlineSpan root) {
  var offset = 0;
  TextSelection? found;
  bool walk(InlineSpan span) {
    // LinkNode copies TextSpans but preserves their highlight style.
    if (span is CurrentMatchSpan ||
        (span is TextSpan &&
            span.style?.backgroundColor == SearchMarks.current)) {
      final length = span.toPlainText(includeSemanticsLabels: false).length;
      found = TextSelection(baseOffset: offset, extentOffset: offset + length);
      return false;
    }
    if (span is TextSpan) {
      offset += span.text?.length ?? 0;
      for (final child in span.children ?? const <InlineSpan>[]) {
        if (!walk(child)) return false;
      }
    } else if (span is PlaceholderSpan) {
      offset += 1;
    }
    return true;
  }

  walk(root);
  return found;
}

/// A find-in-text bar: the search field with the match count in it, and
/// steps to the previous and next match beside it. Enter and Shift+Enter step
/// too; Escape closes the search. A screen reader hears the count with the
/// field ("2 of 5"), as its label, which every platform's reader gets (a
/// hint is dropped on the desktop), and each step says where it moved to
/// (XC-45 line 29: the steps were silent, the count a stop of its own after
/// the page; REG-247 line 28).
///
/// Shared by the code panel and conversation search, so finding text looks
/// and works the same wherever it is offered.
///
/// The bar is the search box's height, 36 px at the default text size
/// (owner, 2026-12-01, BD-SEARCH-HEIGHT C), so it stands by the box's
/// outline under what is above it (the layer rule, DESIGN.md §4): its steps
/// (and Close) are drawn as the theme's 32 px icon buttons in 48 px wide
/// slots, their 48 px targets reaching past the bar into the gaps above and
/// below it ([ReachingTarget]; the page round the bar is its [ReachScope]),
/// up to [reach].
class FindBar extends StatefulWidget {
  const FindBar({
    super.key,
    required this.controller,
    required this.total,
    required this.current,
    required this.onChanged,
    required this.onStep,
    required this.onClose,
    this.fieldKey,
    this.showClose = false,
    this.reach,
  });

  final TextEditingController controller;

  /// How many matches there are, and which of them (from 0) is current.
  final int total;
  final int current;

  final ValueChanged<String> onChanged;

  /// Called with 1 to move to the next match, -1 for the previous one.
  final ValueChanged<int> onStep;

  final VoidCallback onClose;
  final Key? fieldKey;

  /// A Close button after the step buttons, for a screen that shows no
  /// other way to close the search (its toolbar folded away).
  final bool showClose;

  /// How far past the bar the buttons' targets may reach on each side: the
  /// gap the bar's page leaves clear of other targets (under a header whose
  /// targets reach below it, less than its 8 px). Null: as far as 48 px.
  final EdgeInsets? reach;

  @override
  State<FindBar> createState() => _FindBarState();
}

class _FindBarState extends State<FindBar> {
  /// What the bar's live region says, set after each step where the
  /// platform discourages announcements (Android), else null.
  String? _said;

  /// Steps by [by] and, once the bar shows where that went, says so: as an
  /// announcement where the platform supports one, else by the live region,
  /// whose label is cleared for a frame first so that every step, even to
  /// the same "1 of 1", is a new change for TalkBack (XC-50 line 20: Android
  /// deprecates announcements).
  void _step(int by) {
    widget.onStep(by);
    if (_said != null) setState(() => _said = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.total == 0) return;
      final said = AppLocalizations.of(
        context,
      ).searchMatchPosition(widget.current + 1, widget.total);
      if (MediaQuery.supportsAnnounceOf(context)) {
        SemanticsService.sendAnnouncement(
          View.of(context),
          said,
          Directionality.of(context),
        );
      } else {
        setState(() => _said = said);
      }
    });
  }

  /// A step (or Close) as the theme draws an icon button, its 32 px
  /// highlight centred in a 48 px wide slot the box's height, its 48 px
  /// target reaching past the bar into the gaps above and below, up to
  /// [FindBar.reach]. [partOfField]: a tap leaves the focus where it was.
  Widget _button(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    bool partOfField = true,
  }) {
    Widget button = IconButton(
      tooltip: tooltip,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
    );
    if (partOfField) button = TextFieldTapRegion(child: button);
    return ReachingTarget(
      maxReach: widget.reach,
      child: SizedBox(
        width: kMinInteractiveDimension,
        height: SearchBox.heightOf(context),
        child: Center(child: button),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final total = widget.total;
    final current = widget.current;
    final searching = widget.controller.text.isNotEmpty;
    final count = !searching
        ? null
        : total == 0
        ? l10n.searchNoMatches
        : '${current + 1}/$total';
    final spokenCount = !searching
        ? null
        : total == 0
        ? l10n.searchNoMatches
        : l10n.searchMatchPosition(current + 1, total);
    final canStep = total > 0;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, shift: true): () =>
            _step(-1),
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
      },
      // The live region: the bar's own node, never a stop, its label only
      // the step just made (as Flutter's date picker announces a month).
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        liveRegion: _said != null,
        accessibilityFocusBlockType: _said != null
            ? AccessibilityFocusBlockType.blockNode
            : null,
        label: _said,
        child: Row(
          children: [
            Expanded(
              // The count is read with the field, not as a stop of its own.
              child: Semantics(
                container: true,
                label: spokenCount,
                // The app's search box, hinted "Search" (owner, 2026-12-01),
                // which fits one line; a longer hint would wrap between
                // words onto a second, the field growing with it, and once
                // typing starts the field is one line again (owner,
                // 2026-11-30, XC-73.1 A, by XC-50.14's rule).
                child: LayoutBuilder(
                  builder: (context, constraints) => SearchBox(
                    fieldKey: widget.fieldKey,
                    controller: widget.controller,
                    autofocus: true,
                    onChanged: widget.onChanged,
                    onSubmitted: (_) => _step(1),
                    // Keeps focus after Enter, so Enter steps on and on.
                    onEditingComplete: () {},
                    textInputAction: TextInputAction.search,
                    suffix: count == null
                        ? null
                        : ExcludeSemantics(
                            child: Text(
                              total == 0
                                  ? _noMatchesShown(
                                      context,
                                      count,
                                      widget.controller.text,
                                      constraints.maxWidth,
                                    )
                                  : count,
                            ),
                          ),
                  ),
                ),
              ),
            ),
            // Part of the field for a tap: stepping leaves the focus, and the
            // keyboard, with the search field or the message box that had
            // them, rather than the app's tap-outside rule closing it (AGT-31
            // line 13).
            _button(
              context,
              tooltip: l10n.searchPreviousMatch,
              icon: AppIcons.expandLess,
              onPressed: canStep ? () => _step(-1) : null,
            ),
            _button(
              context,
              tooltip: l10n.searchNextMatch,
              icon: AppIcons.expandMore,
              onPressed: canStep ? () => _step(1) : null,
            ),
            if (widget.showClose)
              _button(
                context,
                tooltip: l10n.actionClose,
                icon: AppIcons.close,
                onPressed: widget.onClose,
                partOfField: false,
              ),
          ],
        ),
      ),
    );
  }
}

/// What a field [fieldWidth] wide shows for no matches: [words] ("No
/// matches") while they and the [typed] text both fit the text's room, else
/// 0/0, the shape the count has while stepping ("1/11"), so the typed text
/// is never pushed out of view; a screen reader still hears the words
/// (owner, 2026-11-11, XC-50.2; 2026-11-12, REG-249.9, recommended option).
/// At the default text a short query keeps the words on every phone, a long
/// one on a 320 px phone gets 0/0, and a small phone at OS text ×2 0/0.
String _noMatchesShown(
  BuildContext context,
  String words,
  String typed,
  double fieldWidth,
) {
  final style = Theme.of(context).textTheme.bodyLarge;
  final direction = Directionality.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  double width(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final w = painter.width;
    painter.dispose();
    return w;
  }

  return width(typed) + width(words) <= fieldWidth - _fieldTextInset
      ? words
      : '0/0';
}

/// What the search field keeps around its text and count, measured: the
/// text starts 52 px in (the 48 px search icon and a 4 px gap), the count
/// ends 12 px before the field's end (the search box's 8 px and Material
/// 3's 4 px gap), and the text keeps 3 px after itself for the caret (its
/// 2 px width and Flutter's 1 px gap) before it scrolls. None of these grow
/// with the text size.
const _fieldTextInset = 52.0 + 12 + 3;

/// The text a search is looking for, so the text under it can mark every
/// case-insensitive occurrence. The matches under one scope (one row of a
/// list) are numbered from 0 in reading order; the [current] one is marked
/// in [SearchMarks.current], the rest in [SearchMarks.match].
///
/// An empty [query] marks nothing. Keeping the scope in the tree while there
/// is nothing to find, rather than adding and removing it, keeps the subtree
/// (and the state of the items in it) in place as a search opens and closes.
class SearchHighlight extends InheritedWidget {
  const SearchHighlight({
    super.key,
    required this.query,
    this.current = -1,
    required super.child,
  });

  /// Text under it is not searched: neither counted nor marked. For what a
  /// row shows beside the text its search counts (a reply's reasoning).
  const SearchHighlight.none({super.key, required super.child})
    : query = '',
      current = -1;

  final String query;

  /// The number of the current match among those under this scope, or -1
  /// when the current match is elsewhere.
  final int current;

  /// The search over [context], or null when there is nothing to mark.
  static SearchHighlight? maybeOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SearchHighlight>();
    return scope == null || scope.query.isEmpty ? null : scope;
  }

  RegExp get pattern => searchPattern(query);

  @override
  bool updateShouldNotify(SearchHighlight oldWidget) =>
      oldWidget.query != query || oldWidget.current != current;
}

/// [text] as a span with the matches of the search over [context] marked,
/// for plain (non-markdown) text such as a prompt: the matches
/// [plainSearchCount] counts. Style it through the widget that shows it.
TextSpan searchMarkedSpan(BuildContext context, String text) {
  final search = SearchHighlight.maybeOf(context);
  if (search == null) return TextSpan(text: text);
  return TextSpan(
    children: markMatches(
      text,
      search.pattern,
      first: 0,
      current: search.current,
      spansOf: (run) => [TextSpan(text: run)],
    ),
  );
}
