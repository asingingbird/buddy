import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/agents/agents_screen.dart';
import '../features/agents/skills_screen.dart';
import '../features/agents/workshop/workshop_tab.dart';
import '../features/call/call_screen.dart';
import '../features/chat/chat_screen.dart';
import '../features/convert/convert_screen.dart';
import '../features/dictionary/dictionary_screen.dart';
import '../features/draw/draw_screen.dart';
import '../features/ocr/ocr_screen.dart';
import '../features/providers/providers_screen.dart';
import '../features/scribe/scribe_screen.dart';
import '../features/settings/about_settings_screen.dart';
import '../features/settings/backup/backup_export_screen.dart';
import '../features/settings/backup/backup_restore_screen.dart';
import '../features/settings/backup_settings_screen.dart';
import '../features/settings/general_settings_screen.dart';
import '../features/settings/mcp/mcp_server_detail_screen.dart';
import '../features/settings/mcp/mcp_server_setup_screen.dart';
import '../features/settings/mcp/mcp_servers_screen.dart';
import '../features/settings/mcp/mcp_widgets.dart' show mcpCustomServerId;
import '../features/settings/navigation_settings_screen.dart';
import '../features/settings/network_settings_screen.dart';
import '../features/settings/notifications_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/voice_settings_screen.dart';
import '../features/settings/web_search_settings_screen.dart';
import '../features/tools/tools_hub_screen.dart';
import '../features/translate/translate_screen.dart';
import '../features/weather/weather_screen.dart';
import 'nav_registry.dart';
import 'shell.dart';

/// Builds the branch widget for a registry destination id. Kept as a switch
/// (not a per-destination builder field) so the registry stays a pure data
/// description with no widget imports.
Widget _branchScreen(String id, GoRouterState state) {
  switch (id) {
    case 'chat':
      return const ChatScreen();
    case 'draw':
      return const DrawScreen();
    case 'call':
      return CallScreen(
        language: state.uri.queryParameters['lang'],
        // A notice's "Options → Models" (CALL-51).
        openOptions: state.uri.queryParameters['options'] == 'models',
      );
    case 'translate':
      return const TranslateScreen();
    case 'ocr':
      return const OcrScreen();
    case 'weather':
      return const WeatherScreen();
    case 'summarize':
      return const ScribeScreen();
    case 'dictionary':
      return const DictionaryScreen();
    case 'convert':
      return const ConvertScreen();
    case 'tools':
      return const ToolsHubScreen();
    case 'settings':
      return const SettingsScreen();
    case 'workshop':
      return const WorkshopTabScreen();
    default:
      return const ChatScreen();
  }
}

// Explicit Material pages opt into the theme's Cupertino/predictive Back
// transitions; go_router's default builder pages can be transitionless.
// Settings sub-pages and the tools pushed over the Tools hub share it, so
// every return slides the same way on phones; desktop stays transitionless.
Page<void> _pushedPage(
  BuildContext context,
  GoRouterState state,
  Widget child,
) {
  final platform = Theme.of(context).platform;
  if (platform == TargetPlatform.iOS || platform == TargetPlatform.android) {
    return MaterialPage<void>(key: state.pageKey, child: child);
  }
  return NoTransitionPage<void>(key: state.pageKey, child: child);
}

/// The shell's own page, the root navigator's first route.
///
/// go_router wraps every branch navigator in a `PopScope` that refuses to pop
/// while that branch holds a sub-route, and that scope registers on THIS
/// route. A hidden branch keeps its last navigator widget, so a tool page left
/// open under Tools (`/tools/<id>`) blocked Back on every tab: at the Chat root
/// Back did nothing and the engine was told the app handles it. [AppShell]'s
/// own `PopScope` already registers the visible branch's Back ownership, and
/// this first route never pops, so the branch wrappers are left out.
class _ShellPage extends MaterialPage<void> {
  const _ShellPage({
    super.key,
    super.name,
    super.arguments,
    super.restorationId,
    required super.child,
  });

  @override
  Route<void> createRoute(BuildContext context) => _ShellPageRoute(page: this);
}

class _ShellPageRoute extends PageRoute<void>
    with MaterialRouteTransitionMixin<void> {
  _ShellPageRoute({required MaterialPage<void> page}) : super(settings: page);

  MaterialPage<void> get _page => settings as MaterialPage<void>;

  @override
  Widget buildContent(BuildContext context) => _page.child;

  @override
  bool get maintainState => _page.maintainState;

  @override
  bool get fullscreenDialog => _page.fullscreenDialog;

  @override
  String get debugLabel => '${super.debugLabel}(${_page.name})';

  @override
  void registerPopEntry(PopEntry<Object?> popEntry) {
    // Anything inside a branch navigator registers with that branch's own
    // route, so an entry below a branch container here is go_router's wrapper.
    if (popEntry is State &&
        (popEntry as State).context
                .findAncestorWidgetOfExactType<BranchNavigationReporter>() !=
            null) {
      return;
    }
    super.registerPopEntry(popEntry);
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    // Chat is pinned + always present, so a cold start always lands on a live,
    // guaranteed branch (Oracle failure-mode #4). Never the platform's route:
    // Buddy takes no deep links, and on Android any app can set one with the
    // `route` launch extra (Call, which would start listening).
    initialLocation: '/',
    overridePlatformDefaultLocation: true,
    // An unroutable location must never become a dead error screen. iOS hands
    // "Open in Buddy" file URLs to the engine as deep links, so a path like
    // "…/backup.bbk" arrived here as a navigation target; redirecting to chat
    // keeps the app usable while the file is imported over its MethodChannel.
    onException: (context, state, router) => router.go('/'),
    routes: [
      // One branch per registry destination, in the STABLE registry order —
      // so branch index == navIndexOf(id) for every destination. Every tool
      // therefore always has a live branch (state preserved + deep links work),
      // independent of whether it's currently visible in the nav bar.
      StatefulShellRoute(
        pageBuilder: (context, state, navigationShell) => _ShellPage(
          key: state.pageKey,
          name: state.name ?? state.path,
          arguments: <String, String>{
            ...state.pathParameters,
            ...state.uri.queryParameters,
          },
          restorationId: state.pageKey.value,
          child: AppShell(navigationShell: navigationShell),
        ),
        navigatorContainerBuilder: (context, shell, children) =>
            ShellBranchStack(shell: shell, children: children),
        branches: [
          for (final dest in navRegistry)
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: dest.route,
                  // A tab's root page is transitionless, as go_router built
                  // it while it saw no MaterialApp of its own (material_ui)
                  // above it; given one, it would build a Material page,
                  // which plays the outgoing half of a pushed page's
                  // transition and joins predictive Back.
                  pageBuilder: (context, state) => NoTransitionPage<void>(
                    key: state.pageKey,
                    child: ShellBranchBackScope(
                      id: dest.id,
                      child: _branchScreen(dest.id, state),
                    ),
                  ),
                  // A tool not on the bar opens from the hub as a page pushed
                  // in the Tools branch (`/tools/<id>`), with the bar still
                  // shown; Back, its arrow and the edge swipe pop it.
                  routes: [
                    if (dest.id == 'tools')
                      for (final tool in navRegistry)
                        if (isHubTool(tool.id))
                          GoRoute(
                            path: tool.id,
                            pageBuilder: (context, state) => _pushedPage(
                              context,
                              state,
                              // Its own overlay, as a tab's page has
                              // (CHAT-37.1 A).
                              ShellPageOverlay(
                                child: _branchScreen(tool.id, state),
                              ),
                            ),
                          ),
                  ],
                ),
              ],
            ),
        ],
      ),
      // Settings sub-panels push over the shell (full screen with a back button).
      GoRoute(
        path: '/settings/general',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const GeneralSettingsScreen()),
      ),
      GoRoute(
        path: '/settings/navigation',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const NavigationSettingsScreen()),
      ),
      GoRoute(
        path: AgentsScreen.route,
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const AgentsScreen()),
      ),
      GoRoute(
        path: SkillsScreen.route,
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const SkillsScreen()),
      ),
      GoRoute(
        path: '/settings/voice',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const VoiceSettingsScreen()),
      ),
      GoRoute(
        path: '/settings/providers',
        pageBuilder: (context, state) => _pushedPage(
          context,
          state,
          ProvidersScreen(initialSection: state.uri.queryParameters['section']),
        ),
      ),
      GoRoute(
        path: '/settings/search',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const WebSearchSettingsScreen()),
      ),
      GoRoute(
        path: NetworkSettingsScreen.route,
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const NetworkSettingsScreen()),
      ),
      // Settings › MCP servers: the list, Add (a custom server's setup: the
      // built-in servers are always listed, never added; owner,
      // 2026-11-21), one server's setup, and one server's page.
      GoRoute(
        path: McpServersScreen.route,
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const McpServersScreen()),
      ),
      GoRoute(
        path: '${McpServersScreen.route}/add',
        pageBuilder: (context, state) => _pushedPage(
          context,
          state,
          const McpServerSetupScreen(entryId: mcpCustomServerId),
        ),
      ),
      GoRoute(
        path: '${McpServersScreen.route}/add/:entry',
        pageBuilder: (context, state) => _pushedPage(
          context,
          state,
          McpServerSetupScreen(
            entryId: state.pathParameters['entry']!,
            prefill: switch (state.extra) {
              final McpServerPrefill p => p,
              _ => null,
            },
          ),
        ),
      ),
      GoRoute(
        path: '${McpServersScreen.route}/server/:id',
        pageBuilder: (context, state) => _pushedPage(
          context,
          state,
          McpServerDetailScreen(serverId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: '/settings/backup',
        pageBuilder: (context, state) => _pushedPage(
          context,
          state,
          BackupSettingsScreen(
            incomingFilePath: state.extra is String
                ? state.extra! as String
                : null,
          ),
        ),
        routes: [
          GoRoute(
            path: 'export',
            pageBuilder: (context, state) =>
                _pushedPage(context, state, const BackupExportScreen()),
          ),
          GoRoute(
            path: 'restore',
            // Only Back up & restore opens it, with the file it read. Without
            // one there is nothing to restore, so it goes back there.
            redirect: (context, state) =>
                state.extra is BackupRestoreFile ? null : '/settings/backup',
            pageBuilder: (context, state) {
              final file = state.extra! as BackupRestoreFile;
              return _pushedPage(
                context,
                state,
                BackupRestoreScreen(
                  filePath: file.path,
                  incoming: file.incoming,
                ),
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: '/settings/notifications',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const NotificationsScreen()),
      ),
      GoRoute(
        path: '/settings/about',
        pageBuilder: (context, state) =>
            _pushedPage(context, state, const AboutSettingsScreen()),
      ),
    ],
  );
  // Each provider scope (the launch, a restart after Restore or Delete all
  // data) builds its own router; the old one goes with its scope.
  ref.onDispose(router.dispose);
  return router;
});
