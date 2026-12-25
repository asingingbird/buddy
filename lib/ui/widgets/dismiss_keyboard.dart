import 'package:material_ui/material_ui.dart';

/// Wraps [child] so that a tap on any empty area dismisses the soft keyboard.
///
/// Flutter's `TextField` does not release focus when the user taps outside it,
/// so on mobile the keyboard stays up with no obvious way to close it. Wrapping
/// a screen body in this widget unfocuses the primary focus (hiding the
/// keyboard) on a tap that isn't consumed by an interactive descendant.
///
/// [HitTestBehavior.translucent] lets the gesture see taps in empty space while
/// still allowing buttons, links, selectable text, and scroll views underneath
/// to handle their own taps normally.
class DismissKeyboard extends StatelessWidget {
  const DismissKeyboard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      behavior: HitTestBehavior.translucent,
      child: child,
    );
  }
}
