import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/config/backup_v3_types.dart';
import '../../../ui/tokens.dart';
import 'backup_flow.dart';

class BackupProgressView extends StatelessWidget {
  const BackupProgressView({
    super.key,
    required this.progress,
    this.contentBytes,
  });
  final BackupProgress progress;
  final int? contentBytes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final p = progress;
    final exporting = p.phase == BackupPhase.exporting;
    final status = switch (p.phase) {
      BackupPhase.preparing => l10n.backupPreparing,
      BackupPhase.checking => l10n.backupChecking,
      BackupPhase.saving => l10n.backupSaving,
      BackupPhase.finishing => l10n.backupFinishing,
      BackupPhase.exporting || BackupPhase.restoring => switch (p.kind) {
        BackupKind.settings || null =>
          exporting
              ? l10n.backupExportingSettings
              : l10n.backupRestoringSettings,
        BackupKind.providers =>
          p.includesKeys
              ? (exporting
                    ? l10n.backupExportingKeys
                    : l10n.backupRestoringKeys)
              : (exporting
                    ? l10n.backupExportingModels
                    : l10n.backupRestoringModels),
        BackupKind.chat =>
          exporting
              ? l10n.backupExportingChat(p.current, p.total)
              : l10n.backupRestoringChat(p.current, p.total),
        BackupKind.drawing =>
          exporting
              ? l10n.backupExportingDraw(p.current, p.total)
              : l10n.backupRestoringDraw(p.current, p.total),
        BackupKind.call =>
          exporting
              ? l10n.backupExportingCall(p.current, p.total)
              : l10n.backupRestoringCall(p.current, p.total),
      },
    };
    // Preparation repeats snapshot/verification/compression work. Never present
    // those internal work units as the user's backup size or invent a ratio.
    final showsContentBytes =
        contentBytes != null &&
        p.totalBytes == contentBytes &&
        (p.phase == BackupPhase.exporting ||
            p.phase == BackupPhase.checking ||
            p.phase == BackupPhase.restoring);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          status,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: AppSpacing.lg),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: p.fraction,
            minHeight: AppSpacing.sm,
            semanticsLabel: status,
            semanticsValue: '${(p.fraction * 100).round()}%',
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: showsContentBytes
                  ? Text(
                      l10n.backupBytesProgress(
                        backupSize(p.completedBytes),
                        backupSize(contentBytes!),
                      ),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(width: AppSpacing.md),
            Text(
              '${(p.fraction * 100).round()}%',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
