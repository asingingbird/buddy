import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/notification_service.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/min_row_height.dart';
import 'network_settings_screen.dart';

/// Settings hub — a menu of sub-panels. Each row opens a dedicated screen.
/// Reachable from the bottom nav destination; Providers is one entry among
/// per-tool settings (Chat, Draw) and About.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text(l10n.settingsTitle)),
      body: Builder(
        builder: (context) {
          // Keep the scroll viewport under the system strip (CHAT-37.1 A),
          // while rows retain their own 16 px inset inside either side bar.
          // The first row 16 px under the top bar (the layer rule,
          // DESIGN.md §4).
          final padding = MediaQuery.paddingOf(context);
          return MediaQuery.removePadding(
            context: context,
            removeLeft: true,
            removeRight: true,
            child: ListView(
              padding: padding.copyWith(top: padding.top + AppSpacing.md),
              children: [
                _SettingsTile(
                  icon: AppIcons.settingsGeneral,
                  title: l10n.generalTitle,
                  subtitle: l10n.settingsGeneralSubtitle,
                  route: '/settings/general',
                ),
                // Second, under General, so the count the Settings tab's dot leads
                // to is on screen on every phone (owner, 2026-11-15, REG-263.21 B).
                // While notices are saved, their count before the chevron, in
                // accent text; gone once the list is empty. A notice whose Undo
                // window is open is out of the list, so it isn't counted (owner,
                // 2026-11-14, SET-37).
                Consumer(
                  builder: (context, ref, _) {
                    final saved = ref.watch(
                      notificationServiceProvider.select(
                        (notices) => notices.length,
                      ),
                    );
                    return _SettingsTile(
                      icon: AppIcons.settingsNotifications,
                      title: l10n.settingsNotifications,
                      subtitle: l10n.settingsNotificationsSubtitle,
                      route: '/settings/notifications',
                      count: saved == 0
                          ? null
                          : l10n.settingsNotificationsCount(saved),
                    );
                  },
                ),
                _SettingsTile(
                  icon: AppIcons.settingsProviders,
                  title: l10n.settingsProviders,
                  subtitle: l10n.settingsProvidersSubtitle,
                  route: '/settings/providers',
                ),
                _SettingsTile(
                  icon: AppIcons.settingsVoice,
                  title: l10n.settingsVoice,
                  subtitle: l10n.settingsVoiceSubtitle,
                  route: '/settings/voice',
                ),
                // What agents are made of, together, in this order, above Web
                // search (owner, 2026-11-14).
                _SettingsTile(
                  icon: AppIcons.settingsAgents,
                  title: l10n.agentsTitle,
                  subtitle: l10n.agentsSubtitle,
                  route: '/settings/agents',
                ),
                _SettingsTile(
                  icon: AppIcons.skill,
                  title: l10n.agentsTabSkills,
                  subtitle: l10n.skillsSubtitle,
                  route: '/settings/skills',
                ),
                _SettingsTile(
                  icon: AppIcons.mcpServers,
                  title: l10n.mcpSettingsTitle,
                  subtitle: l10n.mcpSettingsSubtitle,
                  route: '/settings/mcp',
                ),
                _SettingsTile(
                  icon: AppIcons.webSearch,
                  title: l10n.settingsWebSearch,
                  subtitle: l10n.settingsWebSearchSubtitle,
                  route: '/settings/search',
                ),
                // How Buddy connects, after the online services it reaches
                // (owner, 2026-11-26, proxy).
                _SettingsTile(
                  icon: AppIcons.settingsNetwork,
                  title: l10n.settingsNetwork,
                  subtitle: l10n.settingsNetworkSubtitle,
                  route: NetworkSettingsScreen.route,
                ),
                _SettingsTile(
                  icon: AppIcons.navTools,
                  title: l10n.settingsNavBar,
                  subtitle: l10n.settingsNavBarSubtitle,
                  route: '/settings/navigation',
                ),
                _SettingsTile(
                  icon: AppIcons.settingsBackup,
                  title: l10n.settingsBackup,
                  subtitle: l10n.settingsBackupSubtitle,
                  route: '/settings/backup',
                ),
                // No Help & user guide row here: it is About's, under Help,
                // and a second one on this list was a duplicate (owner,
                // 2026-11-30).
                _SettingsTile(
                  icon: AppIcons.settingsAbout,
                  title: l10n.settingsAbout,
                  subtitle: l10n.settingsAboutSubtitle,
                  route: '/settings/about',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.route,
    this.count,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String route;

  /// A count shown before the chevron, as Notifications' saved notices.
  final String? count;

  @override
  Widget build(BuildContext context) {
    const chevron = Icon(AppIcons.chevron);
    // A row whose grey line wraps keeps the 72 px of the others, its text
    // centred (owner, 2026-11-27, SET-51.17 A; XC-61.4 A), and its
    // highlight fills the row, so the first row's stands 16 px under the
    // top bar (the layer rule, DESIGN.md §4).
    return FilledMinRow(
      onTap: () => context.push(route),
      tile: ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: switch (count) {
          final count? => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                count,
                style: Theme.of(
                  context,
                ).textTheme.labelLarge?.copyWith(color: context.appAccentText),
              ),
              const SizedBox(width: AppSpacing.xs),
              chevron,
            ],
          ),
          null => chevron,
        },
      ),
    );
  }
}
