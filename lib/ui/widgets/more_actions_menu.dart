import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';
import '../tokens.dart';
import 'menu_back_entry.dart';
import 'menu_keyboard_focus.dart';

/// One item of a [MoreActionsMenu]: its words, the icon drawn before them,
/// and whether it deletes.
@immutable
class MoreAction {
  const MoreAction({
    required this.label,
    this.icon,
    this.destructive = false,
    required this.onSelected,
  });

  final String label;

  /// Drawn before [label], 20 px in the secondary text's tone (owner,
  /// 2026-11-19, MENU-2 A).
  final IconData? icon;

  /// A delete: its icon and words in `colorScheme.error`, so it reads as the
  /// risky one (owner, 2026-11-19, MENU-2 A's note).
  final bool destructive;

  final VoidCallback onSelected;
}

/// A row's ⋮ button and its menu, in the Language list's look (Settings →
/// General → Language, `MenuPickerField`; owner, 2026-11-19, MENU-2 A): the
/// theme's 10 px panel with 4 px inside it and the list's lift (menuTheme),
/// each item a 10 px rounded highlight (menuButtonTheme) as tall as the
/// list's rows, its words the list's regular 14 px in the app's ink. Back
/// closes the open menu first, as it closes the app's other menus
/// (`MenuBackEntry`); a tap outside only closes it, as the popup it replaces
/// did. The keyboard goes in and out of it as on that popup
/// ([MenuKeyboardFocus]).
class MoreActionsMenu extends StatefulWidget {
  const MoreActionsMenu({
    super.key,
    required this.tooltip,
    required this.actions,
  });

  /// Names what the actions act on (XC-50.13).
  final String tooltip;
  final List<MoreAction> actions;

  @override
  State<MoreActionsMenu> createState() => _MoreActionsMenuState();
}

class _MoreActionsMenuState extends State<MoreActionsMenu> {
  final _menu = MenuController();
  final _menuBack = MenuBackEntry();
  final _keys = MenuKeyboardFocus('MoreActionsMenu');

  /// An item is as tall as a dropdown's row (`MenuPickerField`, e.g.
  /// Settings → General → Language): 10 px above and below its label, and
  /// 2 px between rows (owner, 2026-11-15, R4); its words are that list's
  /// regular 14 px in the app's ink, after a 20 px icon in the secondary
  /// tone, both red for a delete (owner, 2026-11-19, MENU-2 A).
  static ButtonStyle _itemStyle(BuildContext context, MoreAction action) {
    final theme = Theme.of(context);
    final red = theme.colorScheme.error;
    return MenuItemButton.styleFrom(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md - 4,
        vertical: 10,
      ),
      minimumSize: const Size(64, 0),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w400,
      ),
      foregroundColor: action.destructive ? red : context.appInk,
      iconColor: action.destructive ? red : context.appSecondaryText,
      iconSize: 20,
    );
  }

  @override
  void dispose() {
    // A menu closed by its disposal reports no close.
    _menuBack.closed();
    _keys.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    // A MenuAnchor lines its menu's start up with its button's start, which
    // at a row's end put the menu past it, over a drawer's edge. Laid out in
    // the other direction it lines the ends up instead, so the menu opens
    // under the ⋮, inside the row; the button and the items keep the app's
    // direction.
    return Directionality(
      textDirection: direction == TextDirection.ltr
          ? TextDirection.rtl
          : TextDirection.ltr,
      child: MenuAnchor(
        controller: _menu,
        childFocusNode: _keys.trigger,
        consumeOutsideTap: true,
        onOpen: () {
          _menuBack.opened(context, _menu.close);
          _keys.opened();
        },
        onClose: () {
          _menuBack.closed();
          _keys.closed();
        },
        menuChildren: _keys.scope([
          for (final a in widget.actions)
            Directionality(
              textDirection: direction,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: MenuItemButton(
                  style: _itemStyle(context, a),
                  leadingIcon: a.icon == null ? null : Icon(a.icon),
                  onPressed: a.onSelected,
                  child: Text(a.label),
                ),
              ),
            ),
        ]),
        // The theme's icon button: a 32 px highlight, as Delete's beside it
        // on an agent row; the 48 px target stays (owner, 2026-11-11,
        // AGT-38.13).
        builder: (context, controller, _) => Directionality(
          textDirection: direction,
          child: _keys.listen(
            button: IconButton(
              focusNode: _keys.trigger,
              // Read as open or closed, as the popup's button was.
              icon: Semantics(
                expanded: controller.isOpen,
                child: Icon(switch (defaultTargetPlatform) {
                  TargetPlatform.iOS ||
                  TargetPlatform.macOS => AppIcons.moreActionsApple,
                  _ => AppIcons.moreActions,
                }),
              ),
              tooltip: widget.tooltip,
              onPressed: () {
                _keys.pressed();
                controller.isOpen ? controller.close() : controller.open();
              },
            ),
          ),
        ),
      ),
    );
  }
}
