import 'package:flutter/widgets.dart';

import '../l10n/app_localizations.dart';
import '../ui/app_icons.dart';

/// One navigable destination in the app shell.
///
/// This is a PURE DESCRIPTION (id, route, label, icons, flags) — it does not
/// know its branch index. The [navRegistry] list order IS the stable branch
/// order used by the router; the visible set + order shown in the nav bar is a
/// separate, user-configurable presentation concern (see nav_config_provider).
@immutable
class NavDestination {
  const NavDestination({
    required this.id,
    required this.route,
    required this.label,
    required this.icon,
    required this.activeIcon,
    this.pinned = false,
    this.removable = true,
  });

  /// Stable identifier persisted in the user's nav config. NEVER rename.
  final String id;

  /// The go_router path for this destination's branch (e.g. '/', '/weather').
  final String route;

  final String label;
  final IconData icon;
  final IconData activeIcon;

  /// Pinned destinations cannot be removed AND are always shown (chat, settings).
  /// The reconcile step enforces this.
  final bool pinned;

  /// Whether the user may hide this destination from the bar. Pinned ⇒ not
  /// removable, but a destination can be non-removable without being pinned.
  final bool removable;
}

/// THE single source of truth for every destination, in a STABLE order.
///
/// Router branch indices are derived from THIS list (index = position here), so
/// every destination always has a live [StatefulShellBranch] — which is what
/// preserves per-branch state and keeps deep links working even when a
/// destination is hidden from the bar (Oracle-reviewed).
///
/// APPENDING a new tool: add it at the END (new ids default to hidden on
/// reconcile, so existing users' curated bars are never reshuffled). Removing a
/// tool: the reconcile step drops unknown persisted ids gracefully.
const List<NavDestination> navRegistry = [
  NavDestination(
    id: 'chat',
    route: '/',
    label: 'Chat',
    icon: AppIcons.navChat,
    activeIcon: AppIcons.navChatSelected,
    pinned: true,
    removable: false,
  ),
  NavDestination(
    id: 'draw',
    route: '/draw',
    label: 'Draw',
    icon: AppIcons.navDraw,
    activeIcon: AppIcons.navDrawSelected,
  ),
  // Call is offered on every platform; speech readiness is checked on use.
  NavDestination(
    id: 'call',
    route: '/call',
    label: 'Call',
    icon: AppIcons.navCall,
    activeIcon: AppIcons.navCallSelected,
  ),
  NavDestination(
    id: 'translate',
    route: '/translate',
    label: 'Translate',
    icon: AppIcons.navTranslate,
    activeIcon: AppIcons.navTranslateSelected,
  ),
  NavDestination(
    id: 'ocr',
    route: '/ocr',
    label: 'OCR',
    icon: AppIcons.navOcr,
    activeIcon: AppIcons.navOcrSelected,
  ),
  NavDestination(
    id: 'weather',
    route: '/weather',
    label: 'Weather',
    icon: AppIcons.navWeather,
    activeIcon: AppIcons.navWeatherSelected,
  ),
  NavDestination(
    id: 'summarize',
    route: '/summarize',
    label: 'Scribe',
    icon: AppIcons.navSummarize,
    activeIcon: AppIcons.navSummarizeSelected,
  ),
  NavDestination(
    id: 'dictionary',
    route: '/dictionary',
    label: 'Lookup',
    icon: AppIcons.navDictionary,
    activeIcon: AppIcons.navDictionarySelected,
  ),
  NavDestination(
    id: 'convert',
    route: '/convert',
    label: 'Convert',
    icon: AppIcons.navConvert,
    activeIcon: AppIcons.navConvertSelected,
  ),
  // The Tools hub is a real branch (Oracle #3). A tool that is not on the bar
  // opens from it as a page pushed in this branch ([hubToolLocation]), like a
  // Settings sub-page; a tool on the bar switches to its own tab. Non-removable
  // so there's always a way to reach hidden tools; not pinned to the bar (the
  // shell surfaces it as the overflow entry).
  NavDestination(
    id: 'tools',
    route: '/tools',
    label: 'Tools',
    icon: AppIcons.navTools,
    activeIcon: AppIcons.navToolsSelected,
    removable: false,
  ),
  NavDestination(
    id: 'settings',
    route: '/settings',
    label: 'Settings',
    icon: AppIcons.navSettings,
    activeIcon: AppIcons.navSettingsSelected,
    pinned: true,
    removable: false,
  ),
  // Appended (owner, 2026-11-14): the Workshop, where the built-in helper
  // builds and edits agents, as a tool of its own. It starts hidden, under
  // Tools, on new installs and saved bars alike (the reconcile rule above);
  // the user adds it in Settings › Navigation bar.
  NavDestination(
    id: 'workshop',
    route: '/workshop',
    label: 'Workshop',
    icon: AppIcons.workshop,
    activeIcon: AppIcons.workshopSelected,
  ),
];

/// Stable branch index for [id] (its position in [navRegistry]), or -1.
int navIndexOf(String id) {
  for (var i = 0; i < navRegistry.length; i++) {
    if (navRegistry[i].id == id) return i;
  }
  return -1;
}

/// The destination for [id], or null if unknown (e.g. a stale persisted id).
NavDestination? navDestinationOf(String id) {
  final i = navIndexOf(id);
  return i < 0 ? null : navRegistry[i];
}

/// The id backing branch [index] (reverse of [navIndexOf]).
String? navIdOfIndex(int index) =>
    (index >= 0 && index < navRegistry.length) ? navRegistry[index].id : null;

/// The tools the hub lists: every destination but the hub and Settings.
bool isHubTool(String id) =>
    id != 'tools' && id != 'settings' && navIndexOf(id) >= 0;

const _hubToolPrefix = '/tools/';

/// Location of [id]'s page pushed over the Tools hub (a sub-route of `/tools`).
String hubToolLocation(String id) => '$_hubToolPrefix$id';

/// The hub tool whose pushed page [location] is, or null.
String? hubToolIdOf(String location) {
  if (!location.startsWith(_hubToolPrefix)) return null;
  final id = location.substring(_hubToolPrefix.length);
  return isHubTool(id) ? id : null;
}

/// The LOCALIZED label for a destination.
///
/// [NavDestination.label] stays English in the const registry because the
/// registry is compile-time data and its `id` is what gets persisted (see
/// `nav.bar.config`). Translating the stored ids would corrupt a user's saved
/// bar, so only the rendered label is localized — resolved here by id, with the
/// registry's English as the fallback for any id added without a translation.
String navLabelOf(AppLocalizations l10n, NavDestination d) => switch (d.id) {
  'chat' => l10n.navChat,
  'draw' => l10n.navDraw,
  'call' => l10n.navCall,
  'translate' => l10n.navTranslate,
  'ocr' => l10n.navOcr,
  'weather' => l10n.navWeather,
  'summarize' => l10n.navScribe,
  'dictionary' => l10n.navLookup,
  'convert' => l10n.navConvert,
  'tools' => l10n.navTools,
  'settings' => l10n.navSettings,
  'workshop' => l10n.navWorkshop,
  _ => d.label,
};
