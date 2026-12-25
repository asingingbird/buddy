import 'package:material_ui/material_ui.dart';

/// A scrolling page of a few children laid out in full, so its scrollbar's
/// length is exact and the thumb moves evenly from top to bottom.
///
/// For a form or a page of sections, not a long list: a `ListView` lays out
/// only the children near the view and guesses the length of the rest from
/// their average height. One tall child among short ones, a long skill's
/// instructions, made that guess several times too long while the tall child
/// was in view, and the thumb jumped near the end when the short children
/// after it came into view and the guess collapsed (owner, 2026-11-21).
/// Children fill the width, as a list's do.
class ScrollColumn extends StatelessWidget {
  const ScrollColumn({
    super.key,
    this.padding,
    this.controller,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.manual,
    required this.children,
  });

  final EdgeInsetsGeometry? padding;
  final ScrollController? controller;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: padding,
    controller: controller,
    keyboardDismissBehavior: keyboardDismissBehavior,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    ),
  );
}
