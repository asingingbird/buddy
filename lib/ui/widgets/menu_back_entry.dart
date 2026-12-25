import 'package:flutter/widgets.dart';

/// Back closes an open menu before anything else (CHK-13 step 2), as it
/// closes a drawer: while the menu is open it holds a local history entry on
/// its page's route, which the system Back removes first. A `MenuAnchor`
/// adds no route of its own, so without one Back went past an open dropdown:
/// Buddy left from Chat's tab, and Draw's tab went to Chat (APP-19 line 6).
///
/// Call [opened] from the menu's `onOpen`, and [closed] from its `onClose`
/// and from the owner's `dispose` (a menu closed by its disposal reports no
/// close).
class MenuBackEntry {
  LocalHistoryEntry? _entry;

  /// The menu at [context] opened; Back calls [close].
  void opened(BuildContext context, VoidCallback close) {
    if (_entry != null) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      onRemove: () {
        // Back took the entry: close the menu. A close of the menu's own
        // has let go of it already.
        if (!identical(_entry, entry)) return;
        _entry = null;
        close();
      },
      // As a drawer's: no back arrow appears on the page's bar meanwhile.
      impliesAppBarDismissal: false,
    );
    _entry = entry;
    route.addLocalHistoryEntry(entry);
  }

  /// The menu closed: Back goes on as before.
  void closed() {
    final entry = _entry;
    _entry = null;
    entry?.remove();
  }
}
