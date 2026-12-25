import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'search_box.dart';
import 'top_bar.dart';

/// The search above a saved-content list: Translate, OCR, Scribe, Saved
/// words and the Chat, Draw, Call and Workshop History drawers.
///
/// The app's one [SearchBox]: 48 px tall at the default text size, as every
/// search box (owner, 2026-12-01; it was 36, XC-40); larger text grows it,
/// with a little padding above and below the line, rather than cutting the
/// line off (owner, 2026-11-08, XC-40).
class HistorySearchField extends StatelessWidget {
  const HistorySearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.autofocus = false,
    this.onClose,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  /// Whether it takes the focus as it shows: opened by a [HistorySearchToggle].
  final bool autofocus;

  /// What Escape does in the field: for one opened by a
  /// [HistorySearchToggle], closing it as Search again does, as Escape
  /// closes Chat's and Draw's (XC-71 line 4). Null: Escape is left to what
  /// is around the field.
  final VoidCallback? onClose;

  /// The field's height at the default text size: [SearchBox.height].
  static const minHeight = SearchBox.height;

  /// The height of a list from which a Search opened above it stays there
  /// while its items scroll; on a shorter list (a phone on its side) Search
  /// scrolls with them (the layer rule, DESIGN.md §4: the OCR tool,
  /// Translate and Scribe; TR-27.4).
  static const pinnedMinHeight = 360.0;

  /// The field's height in [context]: [SearchBox.heightOf].
  static double heightOf(BuildContext context) => SearchBox.heightOf(context);

  @override
  Widget build(BuildContext context) {
    final field = SearchBox(
      controller: controller,
      autofocus: autofocus,
      onChanged: onChanged,
    );
    final close = onClose;
    if (close == null) return field;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: field,
    );
  }
}

/// The top bar's Search of a saved-content list (Translate, Scribe), as Chat
/// and Draw have it (owner, 2026-11-22): it shows and hides the list's
/// [HistorySearchField]; accent while that is open, dimmed while there is
/// nothing to search.
class HistorySearchToggle extends StatelessWidget {
  const HistorySearchToggle({
    super.key,
    required this.open,
    required this.enabled,
    required this.onPressed,
  });

  final bool open;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Color? color;
    if (open) {
      color = context.appAccent;
    } else if (!enabled) {
      color = Theme.of(
        context,
      ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
    } else {
      color = null;
    }
    // One node: the button's own carries the name, as Chat's Search.
    return MergeSemantics(
      child: Semantics(
        toggled: open,
        child: TopBarIconButton(
          tooltip: AppLocalizations.of(context).commonSearch,
          icon: Icon(AppIcons.search, color: color),
          onPressed: onPressed,
        ),
      ),
    );
  }
}
