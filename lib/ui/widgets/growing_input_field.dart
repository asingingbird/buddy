import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'app_text_context_menu.dart';
import 'send_key_handler.dart';
import 'whole_words_text.dart';

/// A consistent, auto-growing text input shared across tools (Chat, Draw, …).
///
/// Starts at a single line and grows with the text up to [maxLines] (default 4);
/// beyond that it scrolls internally instead of growing further. Styled as a
/// filled, rounded field so every tool's composer looks the same.
class GrowingInputField extends StatelessWidget {
  const GrowingInputField({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText,
    this.enabled = true,
    this.maxLines = 4,
    this.onSubmitted,
    this.autofocus = false,
    this.flat = false,
    this.fontSize,
    this.scrollController,
    this.oneLineHint = false,
    this.maintainHintHeight = true,
  });

  final TextEditingController controller;

  /// Optional explicit focus node. Passing one lets the owner release focus
  /// deterministically (e.g. before opening a Drawer, so the keyboard doesn't
  /// pop back when the drawer closes and Flutter tries to restore focus).
  final FocusNode? focusNode;
  final String? hintText;
  final bool enabled;

  /// Max lines the field grows to before it starts scrolling internally.
  final int maxLines;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  /// When true, the field is transparent with no fill/border/padding — used
  /// inside a container that already provides the surface (e.g. the capsule
  /// [ComposerShell]), so we don't nest a filled field inside a filled shell.
  final bool flat;

  /// Optional explicit input text size (px). When null, uses the theme default.
  final double? fontSize;

  /// Drives the field's INTERNAL scroll once the text exceeds [maxLines]. Voice
  /// dictation uses it to keep the CARET visible as words stream in, because a
  /// TextField does not reveal the caret on programmatic (controller) writes the
  /// way it does for typing.
  final ScrollController? scrollController;

  /// Keeps the hint to one line, ended with an ellipsis, so it doesn't hold
  /// the field taller than a line: the last stage of a screen's keyboard
  /// fold ([KeyboardFold.foldsFootGap]).
  final bool oneLineHint;

  /// Whether the field stays as tall as its hint once text is typed. Draw's
  /// prompt drops to the typed text's height, so one typed line sits on its
  /// buttons' line even where the hint takes two (REG-247.5).
  final bool maintainHintHeight;

  @override
  Widget build(BuildContext context) {
    final hintText = this.hintText;
    Widget field({bool enterSends = false}) => TextField(
      controller: controller,
      scrollController: scrollController,
      focusNode: focusNode,
      enabled: enabled,
      autofocus: autofocus,
      minLines: 1,
      maxLines: maxLines,
      style: fontSize == null ? null : TextStyle(fontSize: fontSize),
      textInputAction: mobileSendKey && enterSends
          ? TextInputAction.send
          : TextInputAction.newline,
      onSubmitted: mobileSendKey && enterSends
          ? (text) {
              if (!controller.value.composing.isValid ||
                  controller.value.composing.isCollapsed) {
                onSubmitted?.call(text);
              }
            }
          : null,
      keyboardType: TextInputType.multiline,
      decoration: InputDecoration(
        // Breaks only between words, a word wider than the field drawn
        // smaller (XC-45.12, DESIGN.md §7), in the style the field gives a
        // hint text.
        hint: hintText == null
            ? null
            : WholeWordsText(
                hintText,
                style: _hintStyle(Theme.of(context)),
                maxLines: oneLineHint ? 1 : null,
                overflow: oneLineHint ? TextOverflow.ellipsis : null,
              ),
        filled: !flat,
        maintainHintSize: maintainHintHeight,
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          borderSide: BorderSide.none,
        ),
        // Flat mode: no internal padding (the shell handles spacing); the
        // isCollapsed keeps the field's intrinsic height tight so it centers
        // cleanly against the action buttons.
        isCollapsed: flat,
        contentPadding: flat
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
      ),
      contextMenuBuilder: appTextContextMenu,
    );
    return SendKeyHandler(
      controller: controller,
      onSend: onSubmitted == null ? null : () => onSubmitted!(controller.text),
      fieldBuilder: (enterSends) => field(enterSends: enterSends),
    );
  }

  /// The style an [InputDecorator] gives an [InputDecoration.hintText]
  /// (Material 3): the field's text style in the theme's hint colour, its
  /// disabled one when the field is.
  TextStyle _hintStyle(ThemeData theme) {
    final colors = theme.colorScheme;
    return theme.textTheme.bodyLarge!
        .merge(fontSize == null ? null : TextStyle(fontSize: fontSize))
        .merge(
          TextStyle(
            color: enabled
                ? colors.onSurfaceVariant
                : colors.onSurface.withValues(alpha: 0.38),
          ),
        )
        .merge(
          WidgetStateProperty.resolveAs(theme.inputDecorationTheme.hintStyle, {
            if (!enabled) WidgetState.disabled,
          }),
        );
  }
}
