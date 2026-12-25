import 'package:flutter/widgets.dart';

/// How far above the window's bottom system bar an input method's window
/// must reach to count as an on-screen keyboard.
///
/// With a hardware keyboard an IME may keep a bar of its own: Gboard keeps
/// its 48 dp navigation strip (⌄ and the keyboard switch), 24 dp above
/// gesture navigation and none above three-button navigation (buddy_e3,
/// Android 15, 2026-11-11), and a candidate row would add about 48 dp more.
/// The smallest on-screen keyboard measured, Gboard on a 568×320 phone on its
/// side, reaches 210 dp.
const double onScreenKeyboardMinHeight = 96;

/// Whether an on-screen keyboard is up over this view: its inset reaches more
/// than [onScreenKeyboardMinHeight] above the bottom system bar. A hardware
/// keyboard's IME bar doesn't count, so what folds for the on-screen keyboard
/// (the Workshop's and Chat's header rows) stays (AGT-30).
///
/// Read from the view, since the shell takes the inset out of the
/// [MediaQuery] of the pages above its bar; the [MediaQuery] read keeps a
/// pushed page rebuilding as the inset changes.
bool onScreenKeyboardUp(BuildContext context) {
  MediaQuery.viewInsetsOf(context);
  final view = View.of(context);
  final above =
      (view.viewInsets.bottom - view.viewPadding.bottom) /
      view.devicePixelRatio;
  return above > onScreenKeyboardMinHeight;
}
