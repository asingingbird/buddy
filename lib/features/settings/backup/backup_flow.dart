import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../app/app_exit_guard.dart';
import '../../../app/minimum_size_gate.dart';
import '../../../core/activity_registry.dart';
import '../../../core/byte_size.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/config/backup_v3_types.dart';
import '../../../ui/activity_names.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/page_end_padding.dart';
import '../../../ui/reveal_in_file_manager.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/top_bar.dart';
import '../../agents/editor_back.dart';
import '../widgets/settings_section.dart';
import 'backup_progress.dart';
import 'widgets/backup_layout.dart';

/// A backup's size: KB, MB and GB as everywhere in Buddy, still counted in
/// 1024s, one decimal (owner, 2026-11-25, XC-70.7 A; it wrote KiB, MiB and
/// GiB, in Chinese too).
String backupSize(int bytes) =>
    formatByteSize(bytes, style: ByteSizeStyle.backup);

String backupDate(BuildContext context, DateTime date) {
  final local = date.toLocal();
  final material = MaterialLocalizations.of(context);
  return '${material.formatMediumDate(local)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';
}

/// Back up and Restore start only while no work that writes backed-up data is
/// registered ([ActivityRegistry.blockingBackup]); null when none is.
String? backupBusyMessage(AppLocalizations l10n, List<Activity> running) {
  if (running.isEmpty) return null;
  return l10n.backupBusy(activityNames(l10n, running));
}

/// Every flow owns its scrolling; actions remain reachable above the keyboard.
class BackupFlowScaffold extends StatelessWidget {
  const BackupFlowScaffold({
    super.key,
    required this.title,
    required this.child,
    this.bottom,
    this.notice,
    this.running = false,
    this.starting = false,
    this.canLeave = true,
    this.onCancel,
  });
  final String title;
  final Widget child;
  final Widget? bottom;

  /// Why [bottom]'s action is unavailable while other work runs (the busy
  /// line), highlighted at the top of the scrolling page so it never grows
  /// the bar (owner, 2026-11-08, REG-229; owner's note, REG-209).
  final String? notice;
  final bool running;

  /// Started but not yet [running], for example while the save dialog is
  /// open. Guards quit like [running]; the page itself still behaves as idle.
  final bool starting;
  final bool canLeave;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => _BackupExitGuard(
    running: running || starting,
    working: running,
    canLeave: canLeave,
    onCancel: onCancel,
    child: PopScope(
      canPop: !running && canLeave,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && running && await confirmBackupCancel(context)) {
          onCancel?.call();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          centerTitle: true,
          automaticallyImplyLeading: canLeave,
          // The same back button while running, in the same place and each
          // platform's shape; only its tap asks first (DATA-46.1).
          leading: running
              ? TopBarBackButton(
                  onPressed: () async {
                    if (await confirmBackupCancel(context)) onCancel?.call();
                  },
                )
              : canLeave
              ? const TopBarBackButton()
              : null,
          leadingWidth: topBarLeadingWidth(1),
          title: Text(title),
        ),
        // Clear of a side system bar or cutout, as the top bar and the
        // bottom bar (XC-46), and its end 16 px above the navigation bar
        // where no bottom bar takes it (DATA-48): the inset as the body
        // gets it, without the bar's share.
        body: SafeArea(
          top: false,
          bottom: false,
          child: Builder(
            builder: (body) => ListView(
              padding: withSystemBarBelow(
                body,
                const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md,
                ),
              ),
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (notice != null) ...[
                      BackupNotice(text: notice!),
                      const SizedBox(height: AppSpacing.md),
                    ],
                    child,
                    if (bottom != null &&
                        MediaQuery.viewInsetsOf(context).bottom > 0) ...[
                      const SizedBox(height: AppSpacing.lg),
                      bottom!,
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        bottomNavigationBar:
            bottom == null || MediaQuery.viewInsetsOf(context).bottom > 0
            ? null
            : Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: SafeArea(
                  top: false,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: context.appCanvas,
                      border: Border(
                        top: BorderSide(color: context.appHairline),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                        vertical: AppSpacing.md,
                      ),
                      child: bottom,
                    ),
                  ),
                ),
              ),
      ),
    ),
  );
}

class _BackupExitGuard extends StatefulWidget {
  const _BackupExitGuard({
    required this.running,
    required this.working,
    required this.canLeave,
    required this.onCancel,
    required this.child,
  });
  final bool running;

  /// [BackupFlowScaffold.running]: Back asks before it cancels it.
  final bool working;
  final bool canLeave;
  final VoidCallback? onCancel;
  final Widget child;

  @override
  State<_BackupExitGuard> createState() => _BackupExitGuardState();
}

class _BackupExitGuardState extends State<_BackupExitGuard> {
  bool _confirming = false;
  Completer<void>? _idle;

  /// Where the open question was asked. Over the "Make the window larger"
  /// view, it goes with the view, unanswered, when the window grows back
  /// (MINSIZE-1 A); the next quit request then asks again.
  BuildContext? _askedIn;

  @override
  void initState() {
    super.initState();
    AppExitGuard.handlers.add(_request);
    // The notification centre's link to Call goes back through this page
    // as Back does (REG-320 A).
    EditorBack.add(this, _back);
  }

  /// Back: a running backup or restore asks "Cancel this operation?" and,
  /// cancelled, closes the page once it has stopped; a finished restore's
  /// Done page stays, as Back leaves it. True once the page closed itself.
  Future<bool> _back() async {
    final route = ModalRoute.of(context);
    if (widget.working) {
      if (!await confirmBackupCancel(context) || !mounted) return false;
      if (widget.running) {
        final idle = _idle ??= Completer<void>();
        widget.onCancel?.call();
        // The flow clears running only after service staging/file cleanup.
        await idle.future;
      }
    }
    if (!mounted || !widget.canLeave || route?.isActive == false) {
      return false;
    }
    Navigator.of(context).pop();
    return true;
  }

  bool _request() {
    if (!widget.running) return true;
    if (_confirming && !(_askedIn?.mounted ?? true)) _confirming = false;
    if (!_confirming) {
      _confirming = true;
      unawaited(_confirm());
    }
    return false;
  }

  Future<void> _confirm() async {
    // Over the view while it covers Buddy, where Buddy's own pages can't be
    // seen (MINSIZE-1 A).
    final askIn = MinimumSizeGate.coveredPromptContext() ?? context;
    _askedIn = askIn;
    try {
      if (!await confirmBackupCancel(askIn, quitting: true) || !mounted) {
        return;
      }
      if (widget.running) {
        final idle = _idle ??= Completer<void>();
        widget.onCancel?.call();
        // The flow clears running only after service staging/file cleanup.
        await idle.future;
      }
      // This was the quit question: other work still running isn't asked
      // about again, it stops with the app.
      if (mounted) await AppExitGuard.exitConfirmed();
    } finally {
      _confirming = false;
    }
  }

  @override
  void didUpdateWidget(covariant _BackupExitGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.running) {
      _idle?.complete();
      _idle = null;
    }
  }

  @override
  void dispose() {
    EditorBack.remove(this);
    AppExitGuard.handlers.remove(_request);
    _idle?.complete();
    _idle = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Asks whether to cancel the running backup or restore. [quitting]: a quit
/// asked it, so it is a quit question (see [showQuitQuestion]).
Future<bool> confirmBackupCancel(
  BuildContext context, {
  bool quitting = false,
}) async {
  final l10n = AppLocalizations.of(context);
  Widget question(BuildContext context) => AlertDialog(
    title: Text(l10n.backupCancelWork),
    content: Text(l10n.backupCancelWorkBody),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(l10n.backupKeepGoing),
      ),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: () => Navigator.pop(context, true),
        child: Text(l10n.backupImportCancel),
      ),
    ],
  );
  final answer = quitting
      ? await showQuitQuestion(context, question)
      : await showDialog<bool>(context: context, builder: question);
  return answer == true;
}

class BackupWorkingView extends StatelessWidget {
  const BackupWorkingView({
    super.key,
    required this.progress,
    required this.onCancel,
    this.contentBytes,
  });
  final BackupProgress progress;
  final VoidCallback onCancel;
  final int? contentBytes;

  @override
  Widget build(BuildContext context) => _BackupStatePanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: BackupIconBadge(icon: AppIcons.backupEncryption)),
        const SizedBox(height: AppSpacing.lg),
        BackupProgressView(progress: progress, contentBytes: contentBytes),
        const SizedBox(height: AppSpacing.xl),
        // Cancel takes the done and error cards' action layout, so it keeps
        // its width when the card turns into one of them (DATA-46.3).
        _BackupStateActions(
          actions: [
            OutlinedButton(
              onPressed: onCancel,
              child: Text(AppLocalizations.of(context).backupImportCancel),
            ),
          ],
        ),
      ],
    ),
  );
}

class BackupDoneView extends StatelessWidget {
  const BackupDoneView({
    super.key,
    required this.title,
    required this.details,
    required this.actions,
    this.error = false,
    this.subtitle,
    this.receipt,
    this.summary,
    this.busy,
  });
  final String title;
  final String details;
  final List<Widget> actions;
  final bool error;
  final String? subtitle;
  final Widget? receipt;
  final Widget? summary;

  /// A line under [actions] saying why they wait (REG-249.2).
  final Widget? busy;

  @override
  Widget build(BuildContext context) => _BackupStatePanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: BackupIconBadge(
            icon: error ? AppIcons.statusErrorOutline : AppIcons.statusSuccess,
            error: error,
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          title,
          style: Theme.of(context).textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        if (subtitle != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            subtitle!,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if (details.isNotEmpty && details.trim() != title.trim()) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            details,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if (receipt != null) ...[
          const SizedBox(height: AppSpacing.md),
          Center(child: receipt!),
        ],
        if (summary != null) ...[
          const SizedBox(height: AppSpacing.lg),
          summary!,
        ],
        const SizedBox(height: AppSpacing.xl),
        _BackupStateActions(actions: actions),
        if (busy != null) ...[const SizedBox(height: AppSpacing.md), busy!],
      ],
    ),
  );
}

/// A state card's actions: filling the content column below 420 px,
/// centred at their natural width (at least 160 px) on wider windows.
class _BackupStateActions extends StatelessWidget {
  const _BackupStateActions({required this.actions});
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => MediaQuery.sizeOf(context).width < 420
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: actions,
        )
      : Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.sm,
          children: [
            for (final action in actions)
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 160),
                child: action,
              ),
          ],
        );
}

class _BackupStatePanel extends StatelessWidget {
  const _BackupStatePanel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SettingsCard(
    child: Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

InputDecoration backupPassphraseDecoration({
  required String labelText,
  String? errorText,
  Widget? suffixIcon,
  double labelGrowth = 0,
}) => InputDecoration(
  // A resting label wraps between words rather than end in "…" (owner,
  // 2026-11-30, SET-57.4 A; DESIGN.md §7); [labelGrowth], from
  // [backupPassphraseLabelGrowth], makes the field as much taller.
  label: Text(labelText, textAlign: TextAlign.start),
  errorText: errorText,
  errorMaxLines: 3,
  isDense: true,
  contentPadding: EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
    vertical: AppSpacing.sm + labelGrowth / 2,
  ),
  suffixIcon: suffixIcon ?? const SizedBox(width: 48, height: 48),
  suffixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
);

/// How much taller a passphrase field of [fieldWidth] grows so its resting
/// [label], wrapped between words where one line can't hold it, stays
/// inside: 0 where it fits on one line, as it does at the default sizes
/// (owner, 2026-11-30, SET-57.4 A). The label rests in the field less its
/// 16 px start padding, the decorator's two 4 px gaps and the 48 px kept for
/// the eye at its end, in the field's text style (bodyLarge).
double backupPassphraseLabelGrowth(
  BuildContext context,
  String label,
  double fieldWidth,
) {
  final room = fieldWidth - (AppSpacing.md + 2 * AppSpacing.xs + 48);
  if (!room.isFinite || room <= 0) return 0;
  TextPainter laidOut(int? maxLines) => TextPainter(
    text: TextSpan(text: label, style: Theme.of(context).textTheme.bodyLarge),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: maxLines,
  )..layout(maxWidth: room);
  final one = laidOut(1);
  final all = laidOut(null);
  final growth = all.height - one.height;
  one.dispose();
  all.dispose();
  return growth > 0 ? growth : 0;
}

/// Back up's Show in folder: the app's one reveal ([revealInFileManager],
/// as About's Debug log), so Explorer opens once with the backup selected
/// (owner, 2026-11-25, DATA-58.1 A). The folder opens on its own only when
/// the reveal fails: a save grant may cover only the file, especially in
/// the macOS sandbox.
Future<void> showBackupFile(String path) async {
  if (await revealInFileManager(path) == RevealResult.shown) return;
  await openFolderInFileManager(p.dirname(path));
}
