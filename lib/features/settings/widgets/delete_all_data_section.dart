import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/app_exit_guard.dart';
import '../../../app/app_restart_scope.dart';
import '../../../core/activity_registry.dart';
import '../../../core/log.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/notification/notification_service.dart';
import '../../../services/settings/data_wipe.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/min_row_height.dart';
import 'settings_section.dart';

/// The About screen's "Delete all data" card.
///
/// Erases everything Buddy stores on this device and restarts the app as if
/// freshly installed. Because it cannot be undone, the user must type the
/// confirmation word before the button is enabled.
class DeleteAllDataSection extends ConsumerStatefulWidget {
  const DeleteAllDataSection({super.key});

  @override
  ConsumerState<DeleteAllDataSection> createState() =>
      _DeleteAllDataSectionState();
}

class _DeleteAllDataSectionState extends ConsumerState<DeleteAllDataSection> {
  bool _deleting = false;

  Future<void> _delete(AppLocalizations l10n) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const _ConfirmDeleteDialog(),
    );
    if (confirmed != true || !mounted) return;
    final restart = AppRestartScope.capture(context);
    setState(() => _deleting = true);
    final operation = _WipeOperation();
    // Block navigation and new work until the retiring scope is replaced.
    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: 32,
                child: CircularProgressIndicator(
                  semanticsLabel: l10n.aboutDeletingAllData,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(l10n.aboutDeletingAllData, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
    unawaited(navigator.push(progress));
    late int failures;
    try {
      failures = await ref.read(dataWipeProvider).run();
    } catch (_) {
      operation.release();
      rethrow;
    } finally {
      // Remove this exact route even when the work fails or the navigator is
      // retained across the following scope restart.
      if (progress.isActive) navigator.removeRoute(progress);
    }
    // Restart belongs to the wipe, not to the page that launched it.
    final message = failures == 0
        ? l10n.aboutDeleteAllDone
        : l10n.aboutDeleteAllPartial(failures);
    restart(
      afterRestart: (context) {
        final notices = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(notificationServiceProvider.notifier);
        if (failures == 0) {
          AppLog.log('data', message);
          notices.flash(message);
        } else {
          AppLog.error('data', message);
          notices.push(
            message,
            summary: l10n.aboutDeleteAllPartialShort(failures),
            level: NotificationLevel.error,
          );
        }
        return true;
      },
    );
    // The retiring scope is replaced in the next frame. Released after it,
    // so incoming opens and toast actions resume only in the fresh app.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => operation.release())
      ..scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionLabel(label: l10n.aboutDeleteAllSection),
        const SizedBox(height: AppSpacing.sm),
        SettingsCard(
          // 72 px or more, its highlight filling it (owner, 2026-11-27,
          // SET-51.17 A).
          child: FilledMinRow(
            onTap: _deleting ? null : () => _delete(l10n),
            tile: ListTile(
              leading: Icon(AppIcons.delete, color: cs.error),
              title: Text(
                l10n.aboutDeleteAll,
                style: TextStyle(color: cs.error),
              ),
              subtitle: Text(l10n.aboutDeleteAllDesc),
              trailing: _deleting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// Delete all data as a registered, non-cancellable data operation: quit is
/// refused, incoming importers wait and toast actions are held back.
///
/// Owned by the wipe, not by the card that started it: About's lazily built
/// list can dispose the card mid-wipe (an OS text-size change moves it out of
/// the list's cache area), and the wipe and its restart go on regardless.
class _WipeOperation {
  _WipeOperation() {
    AppExitGuard.handlers.add(_refuseExit);
    AppExitGuard.blockingDataOperation.value = true;
  }

  final _activity = ActivityRegistry.instance.begin(Activity.erase);
  bool _registered = true;

  bool _refuseExit() => false;

  void release() {
    if (!_registered) return;
    _registered = false;
    AppExitGuard.handlers.remove(_refuseExit);
    AppExitGuard.blockingDataOperation.value = false;
    _activity.release();
  }
}

class _ConfirmDeleteDialog extends StatefulWidget {
  const _ConfirmDeleteDialog();

  @override
  State<_ConfirmDeleteDialog> createState() => _ConfirmDeleteDialogState();
}

class _ConfirmDeleteDialogState extends State<_ConfirmDeleteDialog> {
  /// How long the keyboard inset must hold still before the field is shown:
  /// the keyboard rises after the autofocused field has focus, and the dialog
  /// then animates its own keyboard padding, so revealing the field at once
  /// would measure the dialog before it has shrunk.
  static const _settle = Duration(milliseconds: 150);

  final _ctrl = TextEditingController();
  final _field = GlobalKey();
  Timer? _reveal;
  double? _inset;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset == _inset) return;
    _inset = inset;
    _reveal?.cancel();
    if (inset == 0) return;
    _reveal = Timer(_settle, () {
      final field = _field.currentContext;
      if (field == null) return;
      Scrollable.ensureVisible(
        field,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  @override
  void dispose() {
    _reveal?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final word = l10n.aboutDeleteAllConfirmWord;
    // Scrollable: on a small phone with the keyboard up the warning, field and
    // buttons don't fit; the warning scrolls away while the field stays shown.
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.aboutDeleteAllConfirmTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.aboutDeleteAllConfirmBody),
          const SizedBox(height: AppSpacing.md),
          Text(l10n.aboutDeleteAllConfirmType(word)),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: _field,
            controller: _ctrl,
            autofocus: true,
            autocorrect: false,
            decoration: InputDecoration(hintText: word),
            onChanged: (_) => setState(() {}),
            contextMenuBuilder: appTextContextMenu,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
          ),
          onPressed: _ctrl.text.trim() == word
              ? () => Navigator.pop(context, true)
              : null,
          child: Text(l10n.aboutDeleteAllConfirmAction),
        ),
      ],
    );
  }
}
