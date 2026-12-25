import 'package:flutter/widgets.dart';

/// Disposes [controllers] once [child] has left the tree.
///
/// A dialog built by a function creates its text controllers before
/// `showDialog` and reads them after it returns, so the function can't dispose
/// them itself: the closing animation still draws the fields. Wrapping the
/// dialog in this hands them to the dialog route, which unmounts it after that
/// animation (SET-35 line 3; SET-42 line 13).
class OwnedControllers extends StatefulWidget {
  const OwnedControllers({
    super.key,
    required this.controllers,
    required this.child,
  });

  final List<ChangeNotifier> controllers;
  final Widget child;

  @override
  State<OwnedControllers> createState() => _OwnedControllersState();
}

class _OwnedControllersState extends State<OwnedControllers> {
  @override
  void dispose() {
    for (final controller in widget.controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
