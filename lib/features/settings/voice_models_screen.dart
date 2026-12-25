import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/byte_size.dart';
import '../../core/log.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speech_model.dart';
import '../../domain/speech/speech_model_copy.dart';
import '../../features/models/model_download_coordinator.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/notification/report.dart';
import '../../services/speech/models/speech_model_manager.dart';
import '../../services/speech/models/unused_speech_models.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/download_indicator.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/stop_controls.dart';
import 'cloud_speech_models_section.dart';
import 'unused_speech_models_section.dart';
import 'widgets/local_model_widgets.dart';
import 'widgets/settings_section.dart';

/// Model-management content for Providers & Models.
///
/// Dictation/read-aloud headings and Cloud speech stay visible regardless of the
/// on-device catalog's state. Those two lists show loading or failure beneath
/// their headings (SET-38.1 A); Unused models has a heading only while visible
/// non-pending rows remain (owner, 2026-11-18, SET-43.4 A).
class VoiceModelsSection extends ConsumerWidget {
  const VoiceModelsSection({super.key, this.catalog});

  final AsyncValue<List<CatalogEntry>>? catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final AsyncValue<List<CatalogEntry>> value =
        catalog ?? ref.watch(speechCatalogProvider);
    final List<Widget> Function(ModelKind kind) onDevice = value.when(
      loading: () =>
          (_) => [
            Center(
              child: CircularProgressIndicator(
                semanticsLabel: l10n.commonLoading,
              ),
            ),
          ],
      error: (e, _) {
        AppLog.logLazy('speech', () => 'model catalog failed: $e');
        return (_) => [
          ModelCatalogLoadFailed(
            onRetry: () => ref.invalidate(speechCatalogProvider),
          ),
        ];
      },
      data: (entries) =>
          (kind) => [
            for (final e in entries)
              if (e.model.kind == kind) _ModelCard(entry: e),
          ],
    );
    final unused = ref.watch(unusedSpeechModelsProvider);
    final pending = ref.watch(deferredItemRemovalsProvider);
    final ttsCardPrecedes =
        value.asData?.value.any(
          (e) =>
              e.model.kind == ModelKind.tts &&
              !pending.contains('speech:${e.model.id}'),
        ) ==
        true;
    final cloudFollowsCard =
        !unused.hasError &&
        (unused.asData?.value.any(
                  (model) => !pending.contains(
                    'unused-speech:${model.directory.path}',
                  ),
                ) ==
                true ||
            ttsCardPrecedes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionLabel(label: l10n.settingsVoiceInputStt),
        const SizedBox(height: AppSpacing.sm),
        ...onDevice(ModelKind.stt),
        SizedBox(
          height:
              value.asData?.value.any((e) => e.model.kind == ModelKind.stt) ==
                  true
              ? AppSpacing.md
              : AppSpacing.lg,
        ),
        SettingsSectionLabel(label: l10n.settingsVoiceReadAloudTts),
        const SizedBox(height: AppSpacing.sm),
        ...onDevice(ModelKind.tts),
        UnusedSpeechModelsSection(followsCard: ttsCardPrecedes),
        SizedBox(height: cloudFollowsCard ? AppSpacing.md : AppSpacing.lg),
        const CloudSpeechModelsSection(),
      ],
    );
  }
}

class _ModelCard extends ConsumerStatefulWidget {
  const _ModelCard({required this.entry});
  final CatalogEntry entry;

  @override
  ConsumerState<_ModelCard> createState() => _ModelCardState();
}

class _ModelCardState extends ConsumerState<_ModelCard> {
  CatalogEntry get entry => widget.entry;

  /// True from the tap that starts a download until the REFRESHED catalog has
  /// been read back.
  ///
  /// [entry] is a snapshot the parent owns, and the parent rebuilds from
  /// [speechCatalogProvider]. The coordinator invalidates that provider and
  /// then drops its map entry in a `finally` — but the re-read is asynchronous
  /// (disk reconcile + DB) and `when` keeps serving the PREVIOUS data while a
  /// refresh is in flight. So a card derived from the coordinator plus its
  /// snapshot un-busied itself against a stale entry: the progress panel
  /// vanished and the Download button came back on a model whose files had just
  /// landed. Owning the span locally is what closes that window.
  bool _finishing = false;

  /// Live progress comes from the app-scoped coordinator, NOT local state — so
  /// the download keeps running (and this card reflects it) even after the user
  /// leaves and returns to this screen.
  DownloadProgress? get _progress =>
      ref.watch(modelDownloadCoordinatorProvider)[entry.model.id]?.progress;

  bool get _downloading =>
      ref.watch(modelDownloadCoordinatorProvider).containsKey(entry.model.id);

  bool get _paused =>
      ref.watch(modelDownloadCoordinatorProvider)[entry.model.id]?.isPaused ==
      true;

  // A card reopened during a transfer did not start it locally. Keep its stale
  // busy snapshot guarded until the coordinator's catalog refresh completes.
  bool get _refreshingInstall =>
      entry.isBusy && ref.watch(speechCatalogProvider).isRefreshing;

  /// Only this run's coordinator or a pending catalog refresh owns busy UI.
  /// Persisted downloading/extracting rows without a live attempt are
  /// interrupted downloads: retain their bytes and offer Resume and Discard.
  bool get _busy => _downloading || _finishing || _refreshingInstall;

  /// Busy with the post-download catalog refresh rather than the transfer: the
  /// coordinator has let go, so there is no fraction left to show and there is
  /// nothing to cancel — the archive is already extracted and installed.
  bool get _installing => (_finishing || _refreshingInstall) && !_downloading;

  /// This card's state in the canonical local-model vocabulary (see
  /// [ModelReadinessState]) — used ONLY to drive the progress bar value and its
  /// label, so both read the SAME honest-progress rule OCR's card does (a
  /// percentage exists only while bytes are moving; verify/extract/install
  /// are always indeterminate).
  ///
  /// [entry] already carries the disk state through [CatalogEntry.readiness];
  /// [_installing] is the one thing that state can't see — the catalog gap
  /// after the coordinator lets go and before the refreshed catalog lands, where
  /// neither disk nor the coordinator has anything left to report. Modelled as
  /// the same phase the manager itself reports right before `ready` so the
  /// message and bar match what the row showed a moment earlier.
  ModelReadinessState get _readiness => _installing
      ? ModelReadinessState.installing(
          const DownloadProgress(phase: DownloadPhase.installing),
        )
      : entry.readiness(inFlight: _progress);

  @override
  Widget build(BuildContext context) {
    if (ref
        .watch(deferredItemRemovalsProvider)
        .contains('speech:${entry.model.id}')) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = entry.model;
    final showProgress = _busy;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: SettingsCard(
        child: StopFocusHandoff(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Under the text while downloading, and on a narrow card (SET-30).
              final controlsBelow =
                  _busy ||
                  constraints.maxWidth < localModelSideControlsMinWidth;
              return Column(
                children: [
                  ListTile(
                    // Explicit vertical padding so the trailing controls'
                    // circular highlight keeps clear of the card's top/bottom
                    // hairline (a three-line ListTile top-aligns trailing,
                    // hugging the border). 16 px on the right too while the
                    // controls are under the text, as on the left (owner,
                    // 2026-11-12, REG-249.6).
                    contentPadding: EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      AppSpacing.sm,
                      controlsBelow ? AppSpacing.md : AppSpacing.sm,
                      AppSpacing.sm,
                    ),
                    title: Text(m.displayName),
                    subtitle: Text(
                      '${speechModelCopy(l10n, m).summary}\n'
                      '${formatLocalModelSize(m.sizeBytes)}'
                      '${m.streaming ? l10n.modelStatusStreaming : ''}'
                      '${_isResumable ? l10n.modelStatusInterrupted : ''}',
                    ),
                    isThreeLine: true,
                    // Center leading/trailing vertically instead of the
                    // three-line default (top-aligned), so the action buttons
                    // sit mid-tile with clear space from the top border rather
                    // than hugging it.
                    titleAlignment: ListTileTitleAlignment.center,
                    trailing: controlsBelow ? null : _actionControl(theme),
                  ),
                  if (controlsBelow)
                    LocalModelControlsRow(child: _actionControl(theme)),
                  if (showProgress)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        0,
                        AppSpacing.md,
                        AppSpacing.sm,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            // A paused transfer stays still, including phases
                            // whose active progress is indeterminate.
                            child: LinearProgressIndicator(
                              value: _paused
                                  ? (_progress?.determinateFraction ?? 0)
                                  : _readiness.determinateFraction,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _progressLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Trailing controls, laid out as a fixed grid so they align column-wise
  /// across every row regardless of state:
  ///
  ///   [ status text (flex) ] [ primary action slot ] [ view slot ]
  ///
  /// The status text ("Installed") is the only variable-width part and sits on
  /// the LEFT; the primary-action and view buttons are both fixed
  /// [localModelActionSlot] wide, so they align in every installation state.
  Widget _actionControl(ThemeData theme) {
    final l10n = AppLocalizations.of(context);
    final Widget status; // variable-width label, or an empty shrink
    final Widget primary; // fixed-slot: download / delete / resume-indicator

    if (_busy) {
      status = const SizedBox.shrink();
      if (_installing) {
        // Post-download catalog refresh: the files are already extracted and
        // installed, so there is nothing to cancel and no fraction to draw —
        // a plain indeterminate ring in the same slot, never the Download
        // button.
        primary = Tooltip(
          message: l10n.modelStatusInstalling,
          child: SizedBox(
            width: localModelActionSlot,
            height: localModelActionSlot,
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
        );
      } else {
        // Pause keeps the partial; the distinct Stop discards it.
        final coordinator = ref.read(modelDownloadCoordinatorProvider.notifier);
        final cancel = coordinator.stopCallback(entry.model.id);
        primary = cancel == null
            ? const SizedBox(
                width: localModelActionSlot,
                height: localModelActionSlot,
                child: Center(child: CircularProgressIndicator()),
              )
            : DownloadIndicator(
                displayName: entry.model.displayName,
                fraction: _readiness.determinateFraction,
                discards: stopDiscardsFraction(_progress, entry.download),
                onCancel: cancel,
                paused: _paused,
                onPauseResume: () {
                  if (_paused) {
                    _download();
                  } else {
                    coordinator.pause(ModelDownloadKind.speech, entry.model.id);
                  }
                },
              );
      }
    } else if (entry.isInstalled) {
      status = const InstalledModelStatus();
      primary = LocalModelActionButton(
        tooltip: l10n.modelActionDelete,
        semanticLabel: l10n.modelNamedDelete(entry.model.displayName),
        icon: AppIcons.delete,
        color: theme.colorScheme.error,
        onPressed: _delete,
      );
    } else if (_isResumable) {
      // Interrupted download → Resume label + a discard control in the slot.
      status = LocalModelControlSemantics(
        label: l10n.modelNamedResume(entry.model.displayName),
        onTap: _download,
        child: TextButton(
          onPressed: _download,
          child: Text(l10n.modelActionResume),
        ),
      );
      primary = LocalModelActionButton(
        tooltip: l10n.modelActionDiscard,
        semanticLabel: l10n.modelNamedDiscard(entry.model.displayName),
        icon: AppIcons.delete,
        color: theme.colorScheme.error,
        onPressed: _discard,
      );
    } else {
      status = const SizedBox.shrink();
      primary = LocalModelActionButton(
        tooltip: l10n.modelActionDownload,
        semanticLabel: l10n.modelNamedDownload(entry.model.displayName),
        icon: AppIcons.modelDownload,
        onPressed: _download,
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        status,
        primary,
        const SizedBox(width: AppSpacing.xs),
        // The view/details button is always last and always present, so it
        // forms a consistent rightmost column across all rows.
        LocalModelActionButton(
          tooltip: l10n.modelActionViewDetails,
          semanticLabel: l10n.modelNamedDetails(entry.model.displayName),
          icon: AppIcons.modelDetails,
          onPressed: _showDetails,
        ),
      ],
    );
  }

  /// A leftover download row that never reached `ready` and isn't actively
  /// downloading = an interrupted download the user can resume or discard.
  bool get _isResumable {
    if (_busy || entry.isInstalled) return false;
    final d = entry.download;
    return d != null && d.status != ModelDownloadStatus.ready;
  }

  Future<void> _discard() async {
    final confirmed = await confirmDiscardPartialDownload(
      context,
      entry.model.displayName,
    );
    if (!confirmed || !mounted) return;
    try {
      await ref
          .read(modelDownloadCoordinatorProvider.notifier)
          .deferDiscard(ModelDownloadKind.speech, entry.model.id);
      if (mounted) ref.invalidate(speechCatalogProvider);
    } catch (error) {
      _reportError(error);
    }
  }

  Future<void> _download() async {
    // Claim the busy span BEFORE handing off, and hold it across the catalog
    // re-read — the coordinator's entry disappears the moment the download
    // settles, which is strictly earlier than the point at which the parent can
    // hand this card a refreshed [entry].
    setState(() => _finishing = true);
    try {
      // The coordinator owns the download so it survives leaving this screen,
      // notifies on completion, AND invalidates the speech catalog itself
      // (app-scoped) — this widget must NOT invalidate from a continuation that
      // may resume after disposal.
      await ref
          .read(modelDownloadCoordinatorProvider.notifier)
          .download(
            kind: ModelDownloadKind.speech,
            modelId: entry.model.id,
            displayName: entry.model.displayName,
          );
      // Await the REFRESHED catalog rather than polling or delaying: this
      // future resolves once the disk reconcile + DB read the parent rebuilds
      // from has completed, so by the time we release the busy span the parent
      // has the real row (ready / failed / absent). The invalidate is what makes
      // the await meaningful — reading `.future` on a still-cached provider
      // returns the STALE list immediately. It also covers the paths the
      // coordinator deliberately leaves alone (a cancel, or a failure that
      // marked the row `failed` → Resume), and it is guarded by `mounted`
      // because an unmounted ref would throw here.
      if (mounted) {
        ref.invalidate(speechCatalogProvider);
        await ref.read(speechCatalogProvider.future);
      }
    } catch (error) {
      _reportError(error);
    } finally {
      // Released only here, so a throw or a cancel still lands the card on the
      // real catalog answer (Installed / Resume / Download) instead of stranding
      // it in a permanent busy state.
      if (mounted) setState(() => _finishing = false);
    }
  }

  /// User-facing phase text, e.g. "Downloading… 50 MB / 700 MB", "Extracting…".
  ///
  /// Two phases have no coordinator progress and must NOT share a label: before
  /// the download starts we are genuinely preparing, whereas after it finishes
  /// the archive has been extracted and the files are in place — we are waiting
  /// only on the catalog re-read, which reads as "Installing…".
  String get _progressLabel {
    final l10n = AppLocalizations.of(context);
    if (_paused) return l10n.modelDownloadPaused;
    if (_installing) return l10n.modelStatusInstalling;
    final p = _progress;
    if (p == null) return l10n.modelStatusPreparing;
    switch (p.phase) {
      case DownloadPhase.downloading:
        final got = _ModelCardState.size(p.receivedBytes);
        final total = _ModelCardState.size(p.totalBytes);
        if (got != null && total != null) {
          return l10n.modelStatusDownloading(got, total);
        }
        return l10n.modelStatusDownloadingNoSize;
      case DownloadPhase.verifying:
        return l10n.modelStatusVerifying;
      case DownloadPhase.extracting:
        return l10n.modelStatusExtracting;
      case DownloadPhase.installing:
        return l10n.modelStatusInstalling;
    }
  }

  /// A size in the progress line, as on the card: GB from 1 GB ("1.2 GB /
  /// 2.2 GB"), MB below (owner, 2026-11-25, XC-70.7 A).
  static String? size(int? bytes) =>
      bytes == null ? null : formatByteSize(bytes, style: ByteSizeStyle.model);

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmDestructive(
      context,
      title: l10n.confirmDestructiveTitle(entry.model.displayName),
      body: l10n.confirmDestructiveModel,
      actionLabel: l10n.actionDelete,
    );
    if (!confirmed || !mounted) return;
    try {
      final manager = ref.read(speechModelManagerProvider);
      final id = entry.model.id;
      await manager.detachForDeletion(id);
      ref
          .read(deferredItemRemovalsProvider.notifier)
          .remove(
            'speech:$id',
            (owner) async {
              await manager.deleteFiles(id);
              // The catalog doesn't re-read on pending removals (XC-64), so
              // the committed delete re-reads it, before the row comes back:
              // the old list still says Installed (REG-297). A failed re-read
              // shows as the list's own load failure, not as this delete's.
              if (!owner.mounted) return;
              owner.invalidate(speechCatalogProvider);
              await owner
                  .read(speechCatalogProvider.future)
                  .then<void>((_) {}, onError: (Object _) {});
            },
            successMessage: l10n.historyItemDeleted,
            failureMessage: l10n.removalModelFilesFailed,
          );
    } catch (error) {
      _reportError(error);
    }
  }

  void _reportError(Object error) {
    if (!mounted) return;
    final notice = describeErrorNotice(
      AppLocalizations.of(context),
      error,
      context: ErrorContext.tool,
    );
    Report.errorContext(
      context,
      'models',
      notice.message,
      summary: notice.summary,
      error: error,
    );
  }

  void _showDetails() {
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => _ModelDetailsSheet(entry: entry),
    );
  }
}

/// The "view details / peek" sheet: full description so the user can decide
/// before committing a download.
class _ModelDetailsSheet extends StatelessWidget {
  const _ModelDetailsSheet({required this.entry});
  final CatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = entry.model;
    // The catalog's prose is canonical English (quoted in logs, matched by the
    // backend resolver); this resolves what to SHOW from the model's id.
    final copy = speechModelCopy(l10n, m);
    return LocalModelDetailsSheet(
      title: m.displayName,
      summary: copy.summary,
      children: [
        LocalModelDetailRow(
          label: l10n.modelDetailSize,
          value: formatLocalModelSize(m.sizeBytes),
        ),
        LocalModelDetailRow(
          label: l10n.modelDetailMode,
          value: m.streaming
              ? l10n.modelStatusStreamingLive
              : l10n.modelStatusBatchPushToTalk,
        ),
        if (copy.languages.isNotEmpty)
          LocalModelDetailRow(
            label: l10n.modelDetailLanguages,
            // As text, not chips (owner, 2026-11-20).
            value: copy.languages.join(l10n.listSeparator),
          ),
        if (copy.license case final license?)
          LocalModelDetailRow(label: l10n.modelDetailLicense, value: license),
        if (copy.notes != null)
          LocalModelDetailRow(label: l10n.modelDetailNotes, value: copy.notes!),
        if (copy.strengths.isNotEmpty || copy.limitations.isNotEmpty)
          const Divider(height: AppSpacing.lg),
        if (copy.strengths.isNotEmpty) ...[
          Text(l10n.modelActionStrengths, style: theme.textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          for (final s in copy.strengths) _bullet(theme, s, good: true),
        ],
        if (copy.limitations.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Text(l10n.modelActionLimitations, style: theme.textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          for (final l in copy.limitations) _bullet(theme, l, good: false),
        ],
      ],
    );
  }

  Widget _bullet(ThemeData theme, String text, {required bool good}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirstLineIcon(
          good ? AppIcons.statusCheck : AppIcons.statusWarning,
          style: theme.textTheme.bodyMedium,
          size: 16,
          color: good ? theme.colorScheme.primary : theme.colorScheme.error,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
      ],
    ),
  );
}
