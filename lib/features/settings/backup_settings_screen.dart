import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/activity_registry.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/config/backup_container.dart';
import '../../services/incoming/incoming_file_service.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/top_bar.dart';
import 'backup/backup_export_screen.dart';
import 'backup/backup_file_picker.dart';
import 'backup/backup_flow.dart';
import 'backup/backup_restore_screen.dart';
import 'backup/widgets/backup_layout.dart';
import 'widgets/settings_section.dart';

const backupTypeGroup = XTypeGroup(
  extensions: [BackupContainer.fileExtension],
  uniformTypeIdentifiers: ['public.data'],
  mimeTypes: ['application/octet-stream'],
);

/// The device-local receipt deliberately contains no path or credentials.
const lastBackupKey = 'backup.lastSuccess';

class BackupSettingsScreen extends ConsumerStatefulWidget {
  const BackupSettingsScreen({super.key, this.incomingFilePath});
  final String? incomingFilePath;

  @override
  ConsumerState<BackupSettingsScreen> createState() =>
      _BackupSettingsScreenState();
}

class _BackupSettingsScreenState extends ConsumerState<BackupSettingsScreen> {
  Map<String, dynamic>? _last;

  /// Choose backup file… is waiting for the picked file: on Android, for
  /// Buddy's own copy of it, which may take minutes for a large or cloud
  /// file. The Restore card says so and both actions wait (REG-239).
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _loadLast();
    final path = widget.incomingFilePath;
    if (path != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _restore(path, incoming: true);
      });
    }
  }

  Future<void> _loadLast() async {
    final raw = await ref.read(settingsRepoProvider).getString(lastBackupKey);
    if (!mounted) return;
    try {
      setState(
        () => _last = raw == null
            ? null
            : (jsonDecode(raw) as Map).cast<String, dynamic>(),
      );
    } on FormatException {
      setState(() => _last = null);
    }
  }

  Future<void> _backUp() async {
    if (GoRouter.maybeOf(context) case final router?) {
      await router.push('/settings/backup/export');
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const BackupExportScreen()),
      );
    }
    if (mounted) await _loadLast();
  }

  Future<void> _restore(String path, {bool incoming = false}) async {
    if (GoRouter.maybeOf(context) case final router?) {
      await router.push(
        '/settings/backup/restore',
        extra: BackupRestoreFile(path, incoming: incoming),
      );
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              BackupRestoreScreen(filePath: path, incoming: incoming),
        ),
      );
    }
  }

  Future<void> _choose() async {
    if (_picking) return;
    setState(() => _picking = true);
    final l10n = AppLocalizations.of(context);
    final PickedBackup? picked;
    try {
      picked = await pickBackupFile(
        l10n,
        settings: ref.read(settingsRepoProvider),
      );
    } on PlatformException catch (error, stack) {
      if (mounted) {
        Report.errorFrom(
          ref,
          'backup',
          l10n.backupImportFailed,
          error: error,
          stack: stack,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (picked == null) return;
    // A copy that lands after the hub was left or covered (an opened backup's
    // Restore page pushed meanwhile) is dropped, not opened over that page.
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) {
      if (picked.copy) unawaited(deleteIncomingCopy(picked.path));
      return;
    }
    await _restore(picked.path, incoming: picked.copy);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ActivityRegistry.instance,
    builder: (context, _) => _buildHub(context),
  );

  Widget _buildHub(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final last = _last;
    final lastLabel = last?['at'] is int && last?['bytes'] is int
        ? l10n.backupLast(
            backupDate(
              context,
              DateTime.fromMillisecondsSinceEpoch(last!['at'] as int),
            ),
            backupSize(last['bytes'] as int),
          )
        : l10n.backupNoLast;
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.backupSettingsTitle),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-46), and
      // its end 16 px above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final theme = Theme.of(context);
            final buttonStyle = theme.textTheme.labelLarge;
            final metadataStyle = theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            );
            // Both start only when nothing else is running; one line says what is.
            final busy = backupBusyMessage(
              l10n,
              ActivityRegistry.instance.blockingBackup,
            );
            double labelWidth(String text) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: buttonStyle),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              final width = painter.width;
              painter.dispose();
              return width;
            }

            final firstWidth = labelWidth(l10n.backupBackUpOpen);
            final secondWidth = labelWidth(l10n.backupChooseFile);
            final actionWidth =
                (firstWidth > secondWidth ? firstWidth : secondWidth) +
                AppSpacing.lg * 2;
            final narrow =
                constraints.maxWidth < 420 ||
                actionWidth >
                    (constraints.maxWidth -
                            AppSpacing.lg * 2 -
                            AppSpacing.md * 2) /
                        2;
            final padding = withSystemBarBelow(
              context,
              const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
            );
            final actionPadding = const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.sm + AppSpacing.actionGap,
            );
            Widget card({
              required IconData icon,
              required String title,
              required String description,
              required Widget metadata,
              required Widget action,
            }) => SettingsCard(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        BackupIconBadge(
                          icon: icon,
                          small: true,
                          neutral: icon == AppIcons.backupFolder,
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title, style: theme.textTheme.titleSmall),
                              const SizedBox(height: AppSpacing.xs),
                              Text(
                                description,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                      child: Divider(height: 1),
                    ),
                    if (narrow)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          metadata,
                          const SizedBox(height: AppSpacing.md),
                          action,
                        ],
                      )
                    else
                      Row(
                        children: [
                          Expanded(child: metadata),
                          const SizedBox(width: AppSpacing.md),
                          SizedBox(width: actionWidth, child: action),
                        ],
                      ),
                  ],
                ),
              ),
            );
            return ListView(
              padding: padding,
              children: [
                if (busy != null) ...[
                  BackupNotice(text: busy, warning: false),
                  const SizedBox(height: AppSpacing.md),
                ],
                card(
                  icon: AppIcons.backupArchive,
                  title: l10n.backupBackUp,
                  description: l10n.backupHubDescription,
                  metadata: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (last != null) ...[
                        FirstLineIcon(
                          AppIcons.statusCheck,
                          style: metadataStyle,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                      ],
                      Expanded(child: Text(lastLabel, style: metadataStyle)),
                    ],
                  ),
                  action: FilledButton(
                    style: FilledButton.styleFrom(
                      textStyle: buttonStyle,
                      padding: actionPadding,
                    ),
                    onPressed: busy == null && !_picking ? _backUp : null,
                    child: Text(l10n.backupBackUpOpen),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                card(
                  icon: AppIcons.backupFolder,
                  title: l10n.backupRestoreSection,
                  description: l10n.backupRestoreDesc,
                  metadata: _picking
                      ? BackupBusyLine(text: l10n.backupOpeningFile)
                      : Text(
                          l10n.backupRestoreFormatHint,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                  action: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      textStyle: buttonStyle,
                      padding: actionPadding,
                    ),
                    onPressed: busy == null && !_picking ? _choose : null,
                    // Centred lines once it wraps (owner, 2026-11-11,
                    // XC-47).
                    child: Text(
                      l10n.backupChooseFile,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
