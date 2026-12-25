import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_text_context_menu.dart' show appTextContextMenu;

/// The paste of a one-line text field whose text is saved as one line: each
/// pasted line break (`\r\n`, `\r` or `\n`) becomes a space, where Flutter's
/// one-line field drops a line feed and joins the words around it, and keeps
/// a carriage return it doesn't show (a multi-line copy on Windows). Ctrl+V /
/// Cmd+V and the text menu Flutter draws (a computer's, Android's) both
/// paste so (owner, 2026-11-16, AGT-44.2: a skill's Description; 2026-11-28,
/// AGT-57.2 A: an agent's Name and Description and a skill's Name).
///
/// Put it around the field, and give the field's [appTextContextMenu]
/// [OneLinePaste.menuItems] as its `buttonItems`.
///
/// The iOS system menu keeps the system's own Paste, which iOS never asks
/// about, where a Paste of the app's own reads the clipboard and can bring
/// iOS's question whether Buddy may paste from another app (owner,
/// 2026-11-29, IOS-ALLOW-PASTE B). It inserts the text natively, as a
/// keyboard's clipboard suggestion does, and such text reaches the field
/// already without its line breaks: Flutter's one-line field drops them
/// before any formatter of the app's sees the text ("First lineSecond
/// line", device check 799). An iPad's hardware Cmd+V still pastes here:
/// Flutter takes that key in Dart in every field, its own paste reading
/// the clipboard as this one does.
class OneLinePaste extends StatefulWidget {
  const OneLinePaste({super.key, required this.child});

  final Widget child;

  /// The items of [state]'s right-click and selection menu, its Paste
  /// pasting as Ctrl+V does here.
  static List<ContextMenuButtonItem> menuItems(EditableTextState state) => [
    for (final item in state.contextMenuButtonItems)
      item.type == ContextMenuButtonType.paste
          ? item.copyWith(
              onPressed: () =>
                  _pasteOneLine(state, SelectionChangedCause.toolbar),
            )
          : item,
  ];

  @override
  State<OneLinePaste> createState() => _OneLinePasteState();
}

class _OneLinePasteState extends State<OneLinePaste> {
  final _paste = _OneLinePasteAction();

  @override
  Widget build(BuildContext context) =>
      Actions(actions: {PasteTextIntent: _paste}, child: widget.child);
}

/// Ctrl+V / Cmd+V in the field: [_pasteOneLine] for the focused field.
class _OneLinePasteAction extends Action<PasteTextIntent> {
  @override
  Object? invoke(PasteTextIntent intent) {
    final state = primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (state == null) return callingAction?.invoke(intent);
    return _pasteOneLine(state, intent.cause);
  }
}

/// Pastes the clipboard's text into [state]'s field with each line break
/// (`\r\n`, `\r` or `\n`) a space, through the field's formatters (its
/// length limit), as Flutter's own paste pastes the text as it is.
Future<void> _pasteOneLine(
  EditableTextState state,
  SelectionChangedCause cause,
) async {
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  if (text == null || !state.mounted) return;
  final value = state.textEditingValue;
  final selection = value.selection;
  if (!selection.isValid) return;
  // As Flutter's paste: the caret ends after the pasted text.
  final collapsed = value.copyWith(
    selection: TextSelection.collapsed(
      offset: math.max(selection.baseOffset, selection.extentOffset),
    ),
  );
  state.userUpdateTextEditingValue(
    collapsed.replaced(selection, text.replaceAll(RegExp(r'\r\n?|\n'), ' ')),
    cause,
  );
  if (cause == SelectionChangedCause.toolbar) state.hideToolbar();
}
