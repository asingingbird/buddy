import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The keyboard path through a `MenuAnchor` opened from a button, as on the
/// Material popup the app's menus replaced (ChkUi70, owner 2026-11-15):
/// Enter or Space on the button opens the menu with focus on its first
/// control, ↓ and ↑ (and Tab) move within it, and Esc, or a control that
/// closes it, gives focus back to the button. A tap or click opens it with
/// no control focused, so no focus mark shows; so does an open of the
/// owner's own (a menu reopened after a sheet raised from it). A menu a
/// mouse click opened still has the keyboard, as the popup had: Esc closes
/// it, ↓ or Tab goes to its first control and ↑ to its last, and on
/// closing, focus goes back to where it was before the open, not to the
/// button (REG-267 line 4). A touch open, or the owner's, leaves focus where
/// it was (a text field keeps it, and a phone's keyboard stays up).
///
/// Wiring:
/// - give the button [trigger] as its `focusNode`, and the anchor the same
///   node as its `childFocusNode`;
/// - wrap the button in [listen], and call [pressed] from its press before
///   the menu opens;
/// - give the anchor `menuChildren: keys.scope([...])`, which puts them in
///   a `FocusScope` on [content];
/// - call [opened] from the anchor's `onOpen` and [closed] from its
///   `onClose`, and [dispose] from the owner's.
class MenuKeyboardFocus {
  MenuKeyboardFocus(String name)
    : trigger = FocusNode(debugLabel: '$name button'),
      content = FocusScopeNode(debugLabel: '$name menu') {
    content
      ..onKeyEvent = _key
      ..addListener(_contentFocusChanged);
  }

  final FocusNode trigger;
  final FocusScopeNode content;

  /// A pointer is on the button: its press is a tap or a click.
  bool _pointer = false;

  /// That pointer is a mouse's.
  bool _mouse = false;

  /// The button was pressed from the keyboard; the next open takes focus in.
  bool _keyboardOpen = false;

  /// The button was clicked with a mouse; the next open takes the keys.
  bool _mouseOpen = false;

  /// The open menu was opened from the keyboard.
  bool _openedByKeyboard = false;

  /// The open menu was opened by a mouse click.
  bool _openedByMouse = false;

  /// Focus was in the menu since it opened.
  bool _focusedInside = false;

  void _contentFocusChanged() {
    if (content.hasFocus) _focusedInside = true;
  }

  /// The menu's keys, taken by [content] whether a control in it or the
  /// menu itself has the focus: ↓ and ↑ go to the next and previous control
  /// in reading order, as Tab and Shift+Tab do, and Esc closes the menu.
  /// Invoked where the focus is, as a `Shortcuts` above it would.
  static const _keys = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
    SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
    SingleActivator(LogicalKeyboardKey.tab): NextFocusIntent(),
    SingleActivator(LogicalKeyboardKey.tab, shift: true): PreviousFocusIntent(),
    SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
  };

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return KeyEventResult.ignored;
    for (final MapEntry(key: activator, value: intent) in _keys.entries) {
      if (!activator.accepts(event, HardwareKeyboard.instance)) continue;
      final action = Actions.maybeFind<Intent>(context, intent: intent);
      if (action == null) return KeyEventResult.ignored;
      final (enabled, result) = Actions.of(
        context,
      ).invokeActionIfEnabled(action, intent, context);
      return enabled
          ? action.toKeyEventResult(intent, result)
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _pointerDone(PointerEvent _) =>
      // The tap has been handled by now: it pressed the button in the same
      // event, before this runs.
      scheduleMicrotask(() => _pointer = false);

  /// [button], with its pointer presses told apart from the keyboard's.
  Widget listen({required Widget button}) => Listener(
    onPointerDown: (event) {
      _pointer = true;
      _mouse = event.kind == PointerDeviceKind.mouse;
    },
    onPointerUp: _pointerDone,
    onPointerCancel: _pointerDone,
    child: button,
  );

  /// The button was pressed; call before it opens the menu.
  void pressed() {
    _keyboardOpen = !_pointer;
    _mouseOpen = _pointer && _mouse;
  }

  /// The menu's [children] in one `FocusScope` on [content], laid out as the
  /// menu lays out its children. ↓ and ↑ go to the next and previous
  /// control in reading order, as Tab and Shift+Tab do, so they step through
  /// a panel of rows (a row with a button at its end among them) rather than
  /// to whichever control is nearest on screen; a control that takes the
  /// arrows itself (a slider) still does.
  ///
  /// A menu opened by a mouse click hangs off the button's scope for focus,
  /// not off the button's place: focus in it is then not focus in what
  /// holds the button (a row, which would draw its focus mark for it).
  List<Widget> scope(List<Widget> children) => [
    Builder(
      builder: (_) => FocusScope(
        node: content,
        parentNode: _openedByMouse ? trigger.enclosingScope : null,
        child: children.length == 1
            ? children.single
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
      ),
    ),
  ];

  /// The menu opened: a keyboard open focuses its first control once built.
  /// Any other open (a tap, a click, a reopen of the owner's) leaves focus
  /// where it was: the anchor focuses the button on every open, which drew
  /// its focus mark, and its row's, after a click (ChkUi70 recheck). After a
  /// mouse click the menu itself then takes the focus, no control in it, so
  /// it has Esc and the arrows with no focus mark drawn; left on the page
  /// they went to the page behind the menu (REG-267 line 4).
  void opened() {
    final keyboard = _keyboardOpen;
    final mouse = _mouseOpen;
    _keyboardOpen = false;
    _mouseOpen = false;
    _openedByKeyboard = keyboard;
    _openedByMouse = mouse;
    _focusedInside = false;
    if (!keyboard) {
      // The anchor's request for the button is still pending, so this is
      // the focus from before the open.
      final before = FocusManager.instance.primaryFocus;
      if (before == trigger) return;
      // Takes the button out of its scope's history too, so the scope
      // doesn't hand focus straight back to it.
      trigger.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
      if (before != null &&
          before is! FocusScopeNode &&
          before.context != null) {
        before.requestFocus();
      }
      if (!mouse) return;
      // Once the menu is built; a control the mouse is on by then keeps it.
      // On closing, the focus goes back through its scope's history to
      // where it was.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (content.context != null && !content.hasFocus) {
          content.requestFocus();
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = content.context;
      if (context == null) return;
      final policy =
          FocusTraversalGroup.maybeOf(context) ?? ReadingOrderTraversalPolicy();
      policy.findFirstFocus(content)?.requestFocus();
    });
  }

  /// The menu closed: in a menu opened from the keyboard, focus that was in
  /// it goes back to the button. A pointer-opened menu, which focus enters
  /// under the mouse, gives the button nothing.
  void closed() {
    _keyboardOpen = false;
    _mouseOpen = false;
    if (_openedByKeyboard && _focusedInside && trigger.context != null) {
      trigger.requestFocus();
    }
    _openedByKeyboard = false;
    _focusedInside = false;
  }

  void dispose() {
    content.removeListener(_contentFocusChanged);
    trigger.dispose();
    content.dispose();
  }
}
