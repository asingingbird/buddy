import 'package:flutter/widgets.dart';

/// A page's own Back, for the walks that go back through pages as Back
/// would, each page asking its own question first: Test this agent's
/// (owner, 2026-11-18, REG-270 A), from the agent and skill editors to the
/// router page under them, and the notification centre's link to a tool's
/// place (owner, 2026-11-30, REG-320 A), through every page above the shell.
/// The agent and skill editors, Network, an MCP server's setup and Back up &
/// restore's Back up and Restore pages register theirs.
abstract final class EditorBack {
  static final _backs = <State, Future<bool> Function()>{};

  /// While [editor] is open, its Back is [back]: it closes the page, asking
  /// first when it has unsaved changes or running work, and ends true once
  /// it closed the page itself, false when the page stayed or something else
  /// took it away meanwhile.
  static void add(State editor, Future<bool> Function() back) =>
      _backs[editor] = back;

  static void remove(State editor) => _backs.remove(editor);

  /// Goes back through [navigator]'s pages above the router page they were
  /// opened over (or its first route), each as Back would once it shows
  /// again: true when they all closed, false when one stayed (its question
  /// dismissed, or its save refused), which is then the page shown, or was
  /// taken away by another navigation.
  static Future<bool> toRouterPage(NavigatorState navigator) async {
    while (true) {
      // The page shows again in the next frame, after what closed over it
      // has been read back there (an editor's Keep or Reload).
      await WidgetsBinding.instance.endOfFrame;
      if (!navigator.mounted) return false;
      final route = _top(navigator);
      if (route == null || route.settings is Page || route.isFirst) {
        return true;
      }
      if (!await _back(navigator, route)) return false;
    }
  }

  /// Goes back through every page of [navigator] above its first route (the
  /// shell, under Settings' pages), the top one first, each as Back would:
  /// an edited agent or skill asks "Save changes?", Network and an MCP
  /// server's setup ask before their changes go, a running backup or restore
  /// asks "Cancel this operation?" and, cancelled, closes once it has
  /// stopped, and a finished restore's Done page stays. True when they all
  /// closed, false when one stayed, which is then the page shown, or the
  /// navigator went (owner, 2026-11-30, REG-320 A).
  static Future<bool> toFirstRoute(NavigatorState navigator) async {
    while (true) {
      if (!navigator.mounted) return false;
      final route = _top(navigator);
      if (route == null || route.isFirst) return true;
      if (!await _back(navigator, route)) return false;
      // The page under it shows again in the next frame, and asks there
      // what it asks as it shows again (an editor's Keep or Reload).
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  /// The route [navigator] shows on top, closing ones left out.
  static Route<Object?>? _top(NavigatorState navigator) {
    Route<Object?>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }

  /// Back on [route], [navigator]'s top: false when the page stayed.
  static Future<bool> _back(
    NavigatorState navigator,
    Route<Object?> route,
  ) async {
    if (route is! PageRoute) {
      // A question the page under it asks as it shows again (Keep or
      // Reload): its answer comes first.
      await route.popped;
      return true;
    }
    final back = _backOf(route);
    if (back != null) return back();
    // Back first closes what the page holds open over itself (a dropdown's
    // entry), and the page is Back's again after it.
    final within =
        route.willHandlePopInternally &&
        route.popDisposition == RoutePopDisposition.pop;
    await navigator.maybePop();
    return within || !route.isActive;
  }

  static Future<bool> Function()? _backOf(Route<Object?> route) {
    for (final MapEntry(key: editor, value: back) in _backs.entries) {
      if (editor.mounted && ModalRoute.of(editor.context) == route) {
        return back;
      }
    }
    return null;
  }
}
