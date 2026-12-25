import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../domain/speech/speech_model.dart';
import '../../features/models/model_download_coordinator.dart';
import '../../features/models/ocr_readiness.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/notification/report.dart';
import '../../services/ocr/ocr_model_manager.dart';
import '../../services/ocr/unused_ocr_models.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/download_indicator.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/stop_controls.dart';
import '../settings/widgets/local_model_widgets.dart';
import '../settings/widgets/settings_section.dart';
import '../settings/widgets/unused_model_cards.dart';

class OcrModelsSection extends ConsumerWidget {
  const OcrModelsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(ocrCatalogProvider);
    return catalog.when(
      loading: () => Center(
        child: CircularProgressIndicator(
          semanticsLabel: AppLocalizations.of(context).commonLoading,
        ),
      ),
      error: (error, _) {
        AppLog.logLazy('ocr', () => 'model catalog failed: $error');
        return ModelCatalogLoadFailed(
          onRetry: () => ref.invalidate(ocrCatalogProvider),
        );
      },
      data: (entries) {
        final pending = ref.watch(deferredItemRemovalsProvider);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in entries) _OcrModelCard(entry: entry),
            _UnusedOcrModels(
              followsCard: entries.any(
                (entry) => !pending.contains('ocr:${entry.model.id}'),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The OCR packages on disk the catalog no longer offers, under Unused
/// models on disk, for the user to delete: nothing deletes them for them
/// (owner, 2026-11-24, as a retired speech model).
class _UnusedOcrModels extends ConsumerWidget {
  const _UnusedOcrModels({required this.followsCard});

  final bool followsCard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final unused = ref.watch(unusedOcrModelsProvider);
    final models = unused.asData?.value ?? const <UnusedOcrModel>[];
    if (unused.hasError) {
      AppLog.logLazy(
        'ocr',
        () => 'unused OCR models not listed: ${unused.error}',
      );
      // Said under the card as the speech list says it, kept while Retry
      // reads it again (owner, 2026-11-25, SET-49 line 4 A), where the
      // list's heading would stand: 16 px under the card, 24 px with none
      // (owner, 2026-11-27, SET-52.7 A).
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: followsCard ? AppSpacing.md : AppSpacing.lg),
          ModelCatalogLoadFailed(
            onRetry: () => ref.invalidate(unusedOcrModelsProvider),
          ),
        ],
      );
    }
    return UnusedModelCards(
      followsCard: followsCard,
      entries: [
        for (final model in models)
          UnusedModelEntry(
            removalKey: 'unused-ocr:${model.id}',
            name: model.name,
            status: switch (model.replacedBy) {
              final replacement? => l10n.speechUnusedModelReplacedBy(
                replacement.displayName,
              ),
              null => l10n.speechUnusedModelStatus,
            },
            sizeBytes: model.sizeBytes,
            delete: (owner) => deleteUnusedOcrModel(owner, model),
          ),
      ],
    );
  }
}

class _OcrModelCard extends ConsumerWidget {
  const _OcrModelCard({required this.entry});

  final OcrCatalogEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref
        .watch(deferredItemRemovalsProvider)
        .contains('ocr:${entry.model.id}')) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // ONE typed readiness for the row: disk state with any in-flight install
    // overlaid. Replaces the old pair of independent reads (a coordinator
    // lookup for "busy" plus a catalog bool for "installed"), which between
    // them could not describe damaged files at all and drove the progress bar
    // from the raw fraction — so a finished transfer sat at 100% through
    // verification and read as a stalled download.
    final readiness = ocrReadinessOrChecking(ref.watch(ocrReadinessProvider));
    final download = ref.watch(
      modelDownloadCoordinatorProvider,
    )[entry.model.id];
    final showDownload = readiness.isBusy || download?.isPaused == true;
    return StopFocusHandoff(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Under the text while downloading, and on a narrow card (SET-30).
          final controlsBelow =
              showDownload ||
              constraints.maxWidth < localModelSideControlsMinWidth;
          return SettingsCard(
            child: Column(
              children: [
                ListTile(
                  // 16 px on the right too while the controls are under the
                  // text, as on the left (owner, 2026-11-12, REG-249.6).
                  contentPadding: EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm,
                    controlsBelow ? AppSpacing.md : AppSpacing.sm,
                    AppSpacing.sm,
                  ),
                  leading: const Icon(AppIcons.navOcr),
                  title: Text(entry.model.displayName),
                  subtitle: Text(
                    '${l10n.ocrModelPpOcrV6Summary}\n'
                    '${formatLocalModelSize(entry.model.sizeBytes)}',
                  ),
                  isThreeLine: true,
                  titleAlignment: ListTileTitleAlignment.center,
                  trailing: controlsBelow
                      ? null
                      : _controls(context, ref, l10n, readiness),
                ),
                if (controlsBelow)
                  LocalModelControlsRow(
                    child: _controls(context, ref, l10n, readiness),
                  ),
                if (showDownload)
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
                        // Determinate ONLY while bytes are moving against a known
                        // total; verifying/extracting/installing have no measurable
                        // fraction, and holding the last one there would read as a
                        // stalled transfer.
                        // A pill, as Backup's bar (owner, 2026-11-15, R6 A).
                        ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          child: LinearProgressIndicator(
                            value: download?.isPaused == true
                                ? download?.readiness.determinateFraction ?? 0
                                : readiness.determinateFraction,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          download?.isPaused == true
                              ? l10n.modelDownloadPaused
                              : modelReadinessMessage(
                                  l10n,
                                  readiness,
                                  displayName: entry.model.displayName,
                                ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                // Damaged files are the one settled state that needs explaining: the
                // row would otherwise look identical to "never downloaded" while the
                // action says "Download again". At the card's start, under the
                // icon, at every width: the card's column centres a line that fits
                // (owner, 2026-11-11, SET-33.19).
                if (readiness.readiness == ModelReadiness.corrupt)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      AppSpacing.sm,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        modelReadinessMessage(
                          l10n,
                          readiness,
                          displayName: entry.model.displayName,
                        ),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _controls(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    ModelReadinessState readiness,
  ) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (readiness.isReady) const InstalledModelStatus(),
      // Flexible: the unsupported sentence wraps in the row's width.
      Flexible(child: _action(context, ref, l10n, readiness)),
      const SizedBox(width: AppSpacing.xs),
      LocalModelActionButton(
        tooltip: l10n.modelActionViewDetails,
        semanticLabel: l10n.modelNamedDetails(entry.model.displayName),
        icon: AppIcons.modelDetails,
        onPressed: () => showAppPickerSheet<void>(
          context: context,
          builder: (context) => _OcrModelDetailsSheet(entry: entry),
        ),
      ),
    ],
  );

  /// The row's trailing control, chosen from the typed remedy rather than from a
  /// chain of booleans — so a state and its affordance cannot drift, and an
  /// unsupported host is never offered a download that can't help.
  ///
  /// Ready is the one state with a control the remedy doesn't name: the model
  /// works, and what the user may still want is to delete it.
  Widget _action(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    ModelReadinessState readiness,
  ) {
    Future<void> perform(Future<void> Function() action) async {
      try {
        await action();
      } catch (error) {
        if (!context.mounted) return;
        final notice = describeErrorNotice(
          l10n,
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
    }

    final coordinator = ref.read(modelDownloadCoordinatorProvider.notifier);
    final download = ref.watch(
      modelDownloadCoordinatorProvider,
    )[entry.model.id];
    final stop = coordinator.stopCallback(entry.model.id);
    if (download != null && stop != null) {
      return DownloadIndicator(
        displayName: entry.model.displayName,
        fraction: download.readiness.determinateFraction,
        discards: stopDiscardsFraction(download.progress, entry.download),
        paused: download.isPaused,
        onCancel: stop,
        onPauseResume: () {
          if (download.isPaused) {
            coordinator.download(
              kind: ModelDownloadKind.ocr,
              modelId: entry.model.id,
              displayName: entry.model.displayName,
            );
          } else {
            coordinator.pause(ModelDownloadKind.ocr, entry.model.id);
          }
        },
      );
    }
    switch (readiness.remedy) {
      case ModelRemedy.cancel:
        // A finishing attempt no longer has a cancellable transport.
        return const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case ModelRemedy.none:
        if (readiness.readiness != ModelReadiness.ready) {
          return const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        }
        return LocalModelActionButton(
          tooltip: l10n.modelActionDelete,
          semanticLabel: l10n.modelNamedDelete(entry.model.displayName),
          color: Theme.of(context).colorScheme.error,
          icon: AppIcons.delete,
          onPressed: () async {
            final confirmed = await confirmDestructive(
              context,
              title: l10n.confirmDestructiveTitle(entry.model.displayName),
              body: l10n.confirmDestructiveModel,
              actionLabel: l10n.actionDelete,
            );
            if (!confirmed || !context.mounted) return;
            await perform(() async {
              final manager = ref.read(ocrModelManagerProvider);
              manager.detachForDeletion(entry.model);
              ref
                  .read(deferredItemRemovalsProvider.notifier)
                  .remove(
                    'ocr:${entry.model.id}',
                    (owner) async {
                      await manager.deleteFiles(entry.model);
                      // The list doesn't re-read on pending removals
                      // (XC-64), so the committed delete re-reads it, as
                      // the speech card's does (REG-297): the old list keeps
                      // the deleted package's download record, its path in
                      // View details and its 100 % for the next download's
                      // Stop (REG-315 line 5). A failed re-read shows as the
                      // list's own load failure, not as this delete's.
                      if (!owner.mounted) return;
                      owner.invalidate(ocrCatalogProvider);
                      await owner
                          .read(ocrCatalogProvider.future)
                          .then<void>((_) {}, onError: (Object _) {});
                    },
                    successMessage: l10n.historyItemDeleted,
                    failureMessage: l10n.removalModelFilesFailed,
                  );
            });
          },
        );
      case ModelRemedy.download:
        if (entry.status == ModelDownloadStatus.failed ||
            entry.status == ModelDownloadStatus.downloading) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              LocalModelControlSemantics(
                label: l10n.modelNamedResume(entry.model.displayName),
                onTap: () => coordinator.download(
                  kind: ModelDownloadKind.ocr,
                  modelId: entry.model.id,
                  displayName: entry.model.displayName,
                ),
                child: TextButton(
                  onPressed: () => ref
                      .read(modelDownloadCoordinatorProvider.notifier)
                      .download(
                        kind: ModelDownloadKind.ocr,
                        modelId: entry.model.id,
                        displayName: entry.model.displayName,
                      ),
                  child: Text(l10n.modelActionResume),
                ),
              ),
              LocalModelActionButton(
                tooltip: l10n.modelActionDiscard,
                semanticLabel: l10n.modelNamedDiscard(entry.model.displayName),
                icon: AppIcons.delete,
                onPressed: () async {
                  final confirmed = await confirmDiscardPartialDownload(
                    context,
                    entry.model.displayName,
                  );
                  if (!confirmed || !context.mounted) return;
                  await perform(
                    () => ref
                        .read(modelDownloadCoordinatorProvider.notifier)
                        .deferDiscard(ModelDownloadKind.ocr, entry.model.id),
                  );
                },
              ),
            ],
          );
        }
        return LocalModelActionButton(
          tooltip: l10n.modelActionDownload,
          semanticLabel: l10n.modelNamedDownload(entry.model.displayName),
          icon: AppIcons.modelDownload,
          onPressed: () => ref
              .read(modelDownloadCoordinatorProvider.notifier)
              .download(
                kind: ModelDownloadKind.ocr,
                modelId: entry.model.id,
                displayName: entry.model.displayName,
              ),
        );
      case ModelRemedy.redownload:
        // Discards the untrusted copy first, then downloads — a plain Download
        // here would start on top of files the app has already refused.
        return LocalModelActionButton(
          tooltip: l10n.modelActionRedownload,
          semanticLabel: l10n.modelNamedRedownload(entry.model.displayName),
          icon: AppIcons.retry,
          onPressed: () => perform(
            () => ref
                .read(modelDownloadCoordinatorProvider.notifier)
                .redownload(
                  kind: ModelDownloadKind.ocr,
                  modelId: entry.model.id,
                  displayName: entry.model.displayName,
                ),
          ),
        );
      case ModelRemedy.explainUnsupported:
        // No action: the models can be downloaded but never run here, so the
        // row states the fact instead of offering a pointless transfer.
        return Text(
          modelReadinessMessage(
            l10n,
            readiness,
            displayName: entry.model.displayName,
          ),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
    }
  }
}

class _OcrModelDetailsSheet extends StatelessWidget {
  const _OcrModelDetailsSheet({required this.entry});

  final OcrCatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final model = entry.model;
    final path = entry.download?.extractSubpath;
    final source = entry.download?.downloadUrl;
    return LocalModelDetailsSheet(
      title: model.displayName,
      summary: l10n.ocrModelPpOcrV6Summary,
      children: [
        LocalModelDetailRow(
          label: l10n.modelDetailSize,
          value: formatLocalModelSize(model.sizeBytes),
        ),
        // PaddleOCR's license (owner, 2026-11-20, MODEL-1 B).
        LocalModelDetailRow(
          label: l10n.modelDetailLicense,
          value: 'Apache-2.0',
        ),
        LocalModelDetailRow(
          label: l10n.modelDetailNotes,
          value: l10n.ocrModelPpOcrV6Notes,
        ),
        LocalModelDetailRow(
          label: l10n.ocrModelDetailFiles,
          value: model.files.map((file) => file.name).join('\n'),
          selectable: true,
        ),
        if (path != null && path.isNotEmpty)
          LocalModelDetailRow(
            label: l10n.ocrModelDetailPath,
            value: path,
            selectable: true,
          ),
        if (source != null && source.isNotEmpty)
          LocalModelDetailRow(
            label: l10n.ocrModelDetailSource,
            value: source,
            selectable: true,
          ),
      ],
    );
  }
}
