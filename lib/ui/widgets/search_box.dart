import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_text_context_menu.dart';

/// The one search box every screen and sheet has for finding something:
/// Lookup's word field, Weather's city field, the list searches
/// (`HistorySearchField`: Translate, OCR, Scribe, Saved words and the
/// History drawers), the Agents, Skills and MCP servers search rows, the
/// pickers and the chat's Skills and MCP tools sheets, Browse models and
/// Browse voices, Backup's history picker and the find bar (`FindBar`)
/// (owner, 2026-12-01: "I noticed the search box in different tools have
/// different height, we should fix that").
///
/// [height] tall at the default text size, 36 px (owner, 2026-12-01,
/// BD-SEARCH-HEIGHT C: "36 px for every box"); larger text grows it,
/// keeping [linePadding] above and below the line (XC-40's rule), and a hint
/// that wraps between words onto a second line grows it while it shows
/// (XC-50.14, XC-73.1). The theme's outline, no fill, a [iconSize] magnifier
/// in a 48 px slot and the content text size, so every box looks alike. Its
/// hint is "Search" (owner, 2026-12-01: "in the search boxes, maybe we
/// should all use the same text "search""), except where a box is asked for
/// something else by name: Lookup's word and Weather's city. A box's own
/// buttons (Lookup's Look up and Weather's Get weather beside it, the find
/// bar's steps; their clear × and Browse's Show all in it) are drawn at its
/// height or less,
/// their 48 px targets reaching past it into the gaps around it
/// (`ReachingTarget`), so the box stands by its outline (DESIGN.md §4).
class SearchBox extends StatelessWidget {
  const SearchBox({
    super.key,
    this.fieldKey,
    this.controller,
    this.focusNode,
    this.hintText,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
    this.textInputAction,
    this.suffixIcon,
    this.suffix,
    this.compact = false,
  });

  /// The text field's own key.
  final Key? fieldKey;
  final TextEditingController? controller;
  final FocusNode? focusNode;

  /// The hint, "Search" when null: only a box that asks for something by
  /// name (Lookup's word, Weather's city) has its own.
  final String? hintText;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onEditingComplete;
  final TextInputAction? textInputAction;

  /// A button inside the box's end (a clear ×, Show all), with its own
  /// padding.
  final Widget? suffixIcon;

  /// A line after the typed text (the find bar's count).
  final Widget? suffix;

  /// Its hint on one line: a picker sheet folded by an on-screen keyboard on
  /// a phone on its side, so the little height the keyboard leaves goes to
  /// what it finds (XC-41 line 21). The box is [height] there too, as every
  /// box (it was 40 px there while the others were 48).
  final bool compact;

  /// The box's height at the default text size: the list searches' 36 px
  /// (XC-40), now every box's (owner, 2026-12-01, BD-SEARCH-HEIGHT C).
  static const double height = 36;

  /// The room kept above and below the line once larger text makes the line
  /// taller than [height] leaves.
  static const double linePadding = AppSpacing.xs;

  /// The magnifier's size: Lookup's and Weather's (TOOLS-39.1).
  static const double iconSize = 20;

  /// The typed text's and the hint's style: the content size.
  static TextStyle? textStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyLarge;

  /// The box's height in [context] with its text on one line: [height], or
  /// its line with [linePadding] above and below where the text is larger
  /// (the line drawn as the field draws it, at its forced strut). For a page
  /// that sizes what is under the box before laying it out (Saved words'
  /// card view, TOOLS-38.15), and a row that draws its buttons at the box's
  /// height (the find bar's steps).
  static double heightOf(BuildContext context) {
    final style = textStyle(context)!;
    final painter = TextPainter(
      text: TextSpan(text: '', style: style),
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final line = painter.preferredLineHeight;
    painter.dispose();
    return max(height, line + 2 * linePadding);
  }

  @override
  Widget build(BuildContext context) {
    final style = textStyle(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: height),
      child: TextField(
        key: fieldKey,
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        textAlignVertical: TextAlignVertical.center,
        style: style,
        textInputAction: textInputAction,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        onEditingComplete: onEditingComplete,
        decoration: InputDecoration(
          hintText: hintText ?? AppLocalizations.of(context).commonSearch,
          hintStyle: style?.copyWith(color: context.appSecondaryText),
          // Between words onto a second line where one can't hold it, the
          // box growing with it; once typing starts it is one line again
          // (XC-50.14, XC-73.1).
          hintMaxLines: compact ? 1 : 2,
          maintainHintSize: false,
          prefixIcon: Icon(
            AppIcons.search,
            size: iconSize,
            color: context.appSecondaryText,
          ),
          // The icon's slot keeps its 48 px width, as tall as the box.
          prefixIconConstraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: height,
          ),
          suffixIcon: suffixIcon,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
          suffix: suffix,
          isCollapsed: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: linePadding,
          ),
        ),
        contextMenuBuilder: appTextContextMenu,
      ),
    );
  }
}
