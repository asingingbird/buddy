import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'app_text_context_menu.dart';

/// A reusable text area used across tools.
///
/// - Always selectable + copyable.
/// - Optionally editable (pass a [controller]); when not editable it renders
///   read-only, per-line selectable text so a partial selection highlights only
///   the actual text (not the full width).
/// - Uses a comfortable line height so the selection highlight has vertical
///   breathing room and doesn't crowd the lines above/below.
///
/// Styled as a filled/bordered rounded box for a consistent look everywhere.
class AppTextArea extends StatelessWidget {
  /// Editable variant: provide a [controller].
  const AppTextArea.editable({
    super.key,
    required TextEditingController this.controller,
    this.hintText,
    this.focusNode,
    this.minLines = 5,
    this.maxLines = 12,
    this.fontSize,
    this.onChanged,
    this.autofocus = false,
  }) : text = null,
       readOnlyScrollable = false,
       scrollController = null;

  /// Read-only variant: provide [text]. Renders per-line selectable text.
  const AppTextArea.readOnly(
    String this.text, {
    super.key,
    this.fontSize,
    this.readOnlyScrollable = true,
    this.scrollController,
    this.minLines = 0,
    this.maxLines = 0,
  }) : controller = null,
       hintText = null,
       focusNode = null,
       onChanged = null,
       autofocus = false;

  final TextEditingController? controller;
  final String? text;
  final String? hintText;
  final FocusNode? focusNode;
  final int minLines;
  final int maxLines;
  final double? fontSize;
  final ValueChanged<String>? onChanged;
  final bool autofocus;

  /// Read-only only: wrap the content in its own scroll view.
  final bool readOnlyScrollable;

  /// Read-only only: optional controller for the internal scroll view.
  final ScrollController? scrollController;

  /// Comfortable line height so a selection highlight is tall enough and leaves
  /// vertical spacing between lines.
  static const double _lineHeight = 1.5;

  /// The height of a read-only area with room for [lines] lines of [fontSize]
  /// text at [context]'s text scale, its padding and border included.
  static double readOnlyHeight(
    BuildContext context, {
    required int lines,
    required double fontSize,
  }) =>
      lines * MediaQuery.textScalerOf(context).scale(fontSize) * _lineHeight +
      2 * (AppSpacing.md + _borderWidth);

  /// The read-only area's outline.
  static const double _borderWidth = 1;

  bool get _editable => controller != null;

  @override
  Widget build(BuildContext context) {
    // Resolve a concrete font size so the strut can force a uniform line box
    // (a null fontSize makes forceStrutHeight fall back to per-glyph height).
    final effectiveFontSize =
        fontSize ?? DefaultTextStyle.of(context).style.fontSize ?? 14.0;
    // Text style: no `height` here — the strut owns the line height so that
    // forceStrutHeight yields a uniform line box even on mixed CJK/Latin lines
    // (a height on both the style and strut lets tall CJK glyphs win).
    final style = TextStyle(fontSize: effectiveFontSize);
    // Uniform line box so the selection highlight is the SAME height on every
    // line, regardless of which glyphs (tall/short) it contains.
    final strut = StrutStyle(
      fontSize: effectiveFontSize,
      height: _lineHeight,
      forceStrutHeight: true,
    );
    // A lighter, softer selection highlight than the theme default.
    final selectionColor = context.appAccent.withValues(alpha: 0.22);
    // Keep line height uniform even when a line mixes CJK (taller metrics) and
    // Latin glyphs.
    const heightBehavior = TextHeightBehavior(
      applyHeightToFirstAscent: false,
      applyHeightToLastDescent: false,
    );

    if (_editable) {
      return DefaultSelectionStyle(
        selectionColor: selectionColor,
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          autofocus: autofocus,
          minLines: minLines,
          maxLines: maxLines,
          onChanged: onChanged,
          keyboardType: TextInputType.multiline,
          style: style,
          strutStyle: strut,
          decoration: InputDecoration(
            hintText: hintText,
            alignLabelWithHint: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm + 4,
            ),
          ),
          contextMenuBuilder: appTextContextMenu,
        ),
      );
    }

    // Read-only: per-line selection so only the selected text is highlighted
    // (not the full panel width), inside a bordered box. A forced strut +
    // textHeightBehavior keeps every line the SAME height even when a line
    // mixes CJK (taller metrics) and Latin glyphs.
    final lines = (text ?? '').split('\n');
    final content = SelectionArea(
      contextMenuBuilder: appSelectionContextMenu,
      // Copied with a line break between the lines it spans: Flutter joins
      // the selected Text widgets with nothing between them (review
      // 2026-11-23: "end of one start of two").
      child: _CopiedAsLines(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final line in lines)
              // Row(min) makes the selectable region exactly the text width, so
              // dragging past the last character does NOT highlight the empty
              // remainder of the line to the panel's full width.
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      line.isEmpty ? ' ' : line,
                      style: style,
                      strutStyle: strut,
                      textHeightBehavior: heightBehavior,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );

    return DefaultSelectionStyle(
      selectionColor: selectionColor,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: context.appHairline, width: _borderWidth),
        ),
        child: readOnlyScrollable
            ? SingleChildScrollView(
                controller: scrollController,
                child: content,
              )
            : content,
      ),
    );
  }
}

/// Copies its selected lines with a line break between them; a blank line's
/// placeholder space copies as nothing.
class _CopiedAsLines extends StatefulWidget {
  const _CopiedAsLines({required this.child});

  final Widget child;

  @override
  State<_CopiedAsLines> createState() => _CopiedAsLinesState();
}

class _CopiedAsLinesState extends State<_CopiedAsLines> {
  final _delegate = _LinesDelegate();

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionContainer(delegate: _delegate, child: widget.child);
}

class _LinesDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final pieces = <String>[
      for (final selectable in selectables)
        if (selectable.getSelectedContent() case final content?)
          content.plainText == ' ' ? '' : content.plainText,
    ];
    return pieces.isEmpty
        ? null
        : SelectedContent(plainText: pieces.join('\n'));
  }
}
