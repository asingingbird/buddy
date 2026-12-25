import 'package:material_ui/material_ui.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../services/config/config_service.dart';
import '../../../../ui/app_icons.dart';
import '../../../../ui/tokens.dart';
import '../../../../ui/widgets/first_line_icon.dart';
import '../../widgets/settings_section.dart';

/// The address review's card: its heading and what approving does. With a
/// proxy row among [changes] they name the proxy too; without one they keep
/// the owner's words (REG-263.12 A; owner, 2026-11-27, DATA-62.11 A).
class DestinationReviewHeading extends StatelessWidget {
  const DestinationReviewHeading({super.key, required this.changes});

  final List<BackupDestinationChange> changes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final proxy = changes.any((c) => c.kind == 'proxy');
    return SettingsCard(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The icon stays on the heading's first line when it wraps, as
            // the page's notices' icons do (DATA-46.4).
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FirstLineIcon(
                  AppIcons.statusWarning,
                  style: theme.textTheme.titleSmall,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    proxy
                        ? l10n.backupNeedsOkTitleProxy
                        : l10n.backupNeedsOkTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              proxy
                  ? l10n.backupDestinationHintProxy
                  : l10n.backupDestinationHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DestinationConsentTile extends StatelessWidget {
  const DestinationConsentTile({
    super.key,
    required this.change,
    required this.approved,
    required this.onChanged,
  });
  final BackupDestinationChange change;
  final bool approved;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isNew = change.oldUrl == null;
    // The proxy (Settings › Network) carries every connection: named for
    // that, its "off" said in words (owner, 2026-11-26, proxy backups B).
    final proxy = change.kind == 'proxy';
    final turnsOff = proxy && change.newUrl.isEmpty;
    Widget address(String label, String value, {bool incoming = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                value,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: incoming
                      ? context.appInk
                      : theme.colorScheme.onSurfaceVariant,
                  fontWeight: incoming ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        );
    return CheckboxListTile(
      controlAffinity: ListTileControlAffinity.leading,
      value: approved,
      onChanged: (value) => onChanged(value == true),
      title: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            proxy ? l10n.backupDestinationProxyName : change.name,
            style: theme.textTheme.titleSmall,
          ),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: context.appSurfaceSecondary,
              borderRadius: BorderRadius.circular(AppRadius.xs),
            ),
            child: Text(
              turnsOff
                  ? l10n.backupDestinationProxyOffBadge
                  : proxy && isNew
                  ? l10n.backupDestinationProxyOnBadge
                  : !isNew
                  ? l10n.backupDestinationChangedBadge
                  : change.kind == 'mcp'
                  ? l10n.mcpBackupNewServer
                  : l10n.backupDestinationNewProvider,
              style: theme.textTheme.labelSmall,
            ),
          ),
        ],
      ),
      subtitle: Container(
        margin: const EdgeInsets.only(top: AppSpacing.sm),
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: context.appSurfaceSecondary,
          borderRadius: BorderRadius.circular(AppRadius.xs),
          border: Border.all(color: context.appHairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isNew)
              address(l10n.backupDestinationCurrentLabel, change.oldUrl!),
            address(
              isNew
                  // 代理地址 in Chinese, not the providers' 接口地址 (owner,
                  // 2026-11-27, DATA-62.11 A).
                  ? proxy
                        ? l10n.backupDestinationProxyAddressLabel
                        : l10n.backupDestinationAddressLabel
                  : l10n.backupDestinationBackupLabel,
              turnsOff ? l10n.backupDestinationProxyOff : change.newUrl,
              incoming: true,
            ),
            if (proxy && change.oldOverride != change.newOverride)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  l10n.backupDestinationProxyBypass(
                    change.oldOverride ?? l10n.backupDestinationProxyBypassNone,
                    change.newOverride ?? l10n.backupDestinationProxyBypassNone,
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (proxy && !turnsOff) ...[
              const Divider(height: AppSpacing.md),
              Text(
                l10n.backupDestinationProxyNote,
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (change.kind == 'search') ...[
              const Divider(height: AppSpacing.md),
              Text(
                l10n.backupDestinationOverride(
                  change.oldOverride ?? l10n.backupDestinationDefault,
                  change.newOverride ?? l10n.backupDestinationDefault,
                  change.oldOverrideEnabled
                      ? l10n.backupDestinationOn
                      : l10n.backupDestinationOff,
                  change.newOverrideEnabled
                      ? l10n.backupDestinationOn
                      : l10n.backupDestinationOff,
                ),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
