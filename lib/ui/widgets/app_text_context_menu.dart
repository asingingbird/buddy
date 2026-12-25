import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'picture_paste.dart';

/// The right-click menu of every selectable text and text field (R9, owner,
/// 2026-11-15): pass it as `contextMenuBuilder` to every [SelectableText]
/// and text field (and [appSelectionContextMenu] to every [SelectionArea]).
///
/// On Linux and Windows Flutter's desktop menu paints its items' hover and
/// press highlight as full-width square bands; here they are the controls'
/// 10 px rounded rect, packed as the ⋮ menus' items are: 40 px tall, 4 px
/// from the panel's edges and 4 px apart (owner, 2026-11-16, REG-267 line 3,
/// REG-267.3 C), and the labels are the app's body text in its ink (the
/// app's font, as everywhere else) where Flutter's draw in an unnamed font.
/// The panel is Flutter's, in the menus' colour (in dark the raised grey the
/// other menus use; owner, 2026-11-16, XC-58 line 2, XC-58.2 A). macOS
/// keeps its own menu, whose highlight is already rounded and inset, and
/// phones keep the platform menu (the same choice a [TextField] makes by
/// default: the system menu where the field supports it).
///
/// [buttonItems] replaces the field's own items where Flutter draws the menu
/// (a field that pastes its own way); the platform menu keeps its own.
///
/// On a computer, a text field that takes pictures offers Paste for a
/// clipboard holding a picture and no text, which pastes the picture as
/// Ctrl+V does there (owner, 2026-11-23; [picturePasteMenu]); every other
/// field's menu is unchanged.
Widget appTextContextMenu(
  BuildContext context,
  EditableTextState state, {
  List<ContextMenuButtonItem>? buttonItems,
}) =>
    picturePasteMenu(
      state,
      buttonItems ?? state.contextMenuButtonItems,
      (context, items) => _textMenu(context, state, items),
    ) ??
    _textMenu(context, state, buttonItems);

Widget _textMenu(
  BuildContext context,
  EditableTextState state,
  List<ContextMenuButtonItem>? buttonItems,
) {
  if (_roundsDesktopMenu(context)) {
    return _RoundedDesktopTextMenu(
      anchor: state.contextMenuAnchors.primaryAnchor,
      items: buttonItems ?? state.contextMenuButtonItems,
    );
  }
  if (SystemContextMenu.isSupportedByField(state)) {
    return SystemContextMenu.editableText(editableTextState: state);
  }
  if (buttonItems != null) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: buttonItems,
    );
  }
  return AdaptiveTextSelectionToolbar.editableText(editableTextState: state);
}

/// [appTextContextMenu] for a [SelectionArea]: the same rounded desktop menu;
/// elsewhere the area's default.
Widget appSelectionContextMenu(
  BuildContext context,
  SelectableRegionState state,
) {
  if (_roundsDesktopMenu(context)) {
    return _RoundedDesktopTextMenu(
      anchor: state.contextMenuAnchors.primaryAnchor,
      items: state.contextMenuButtonItems,
    );
  }
  return AdaptiveTextSelectionToolbar.selectableRegion(
    selectableRegionState: state,
  );
}

/// Where Flutter's [AdaptiveTextSelectionToolbar] would draw the Material
/// desktop menu (it decides by the theme's platform, as here).
bool _roundsDesktopMenu(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.linux || TargetPlatform.windows => true,
      TargetPlatform.android ||
      TargetPlatform.fuchsia ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS => false,
    };

/// Flutter's [DesktopTextSelectionToolbar] with its
/// [DesktopTextSelectionToolbarButton]s rounded and inset; the label sits
/// where Flutter's does (4 px inset + 16 px = its 20 px padding).
class _RoundedDesktopTextMenu extends StatelessWidget {
  const _RoundedDesktopTextMenu({required this.anchor, required this.items});

  final Offset anchor;
  final List<ContextMenuButtonItem> items;

  @override
  Widget build(BuildContext context) {
    // Nothing to offer (an empty field, nothing to paste): no empty panel,
    // as Flutter's own menu draws none; its toolbar takes no empty list.
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final ink = context.appInk;
    // The toolbar's panel is a Card in the theme's cardColor (black in dark,
    // on the black page); the menus' panel colour instead.
    return Theme(
      data: theme.copyWith(
        cardColor:
            theme.menuTheme.style?.backgroundColor?.resolve(const {}) ??
            theme.cardColor,
      ),
      child: DesktopTextSelectionToolbar(
        anchor: anchor,
        children: [
          for (final (i, item) in items.indexed)
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.xs,
                i == 0 ? AppSpacing.xs : AppSpacing.xs / 2,
                AppSpacing.xs,
                i == items.length - 1 ? AppSpacing.xs : AppSpacing.xs / 2,
              ),
              child: SizedBox(
                width: double.infinity,
                child: TextButton(
                  style: TextButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    enabledMouseCursor: SystemMouseCursors.basic,
                    disabledMouseCursor: SystemMouseCursors.basic,
                    foregroundColor: ink,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                    minimumSize: const Size(kMinInteractiveDimension, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 3),
                  ),
                  onPressed: item.onPressed,
                  child: Text(
                    AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: ink),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
