import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/stop_controls.dart';
import 'picture_text_sheet.dart';
import 'translate_card_bars.dart';
import 'translate_controller.dart';
import 'translate_settings.dart';

/// The image card's top bar, centred: while translating, the per-image Stop,
/// with the batch progress beside it when the image takes several batches;
/// afterwards full-screen viewing, export and the translated text once a
/// translation exists, and Retry, which translates the image again into the
/// current target language. Delete lives in the card's bottom bar.
class TranslateImageToolbar extends ConsumerWidget {
  const TranslateImageToolbar({
    super.key,
    required this.entry,
    required this.actions,
    this.imageAvailable = true,
  });

  final ImageEntry entry;
  final TranslateImageActions actions;
  final bool imageAvailable;

  // Retry and the Stop take turns in the bar, so the focus moves with them.
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      StopFocusHandoff(child: _bar(context, ref));

  Widget _bar(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    if (entry.phase == TranslatePhase.working) {
      final total = entry.batchesTotal;
      // The Stop stays in the bar's centre: the progress takes the left half
      // beside it, an empty right half balancing it. "1 of 1" says nothing,
      // so a single batch shows no count.
      return Row(
        children: [
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: total > 1
                  ? Padding(
                      padding: const EdgeInsetsDirectional.only(
                        end: AppSpacing.md,
                      ),
                      // Its lines end beside the Stop when it wraps, as a
                      // one-line count does (owner, 2026-11-11, TR-30.3).
                      child: Text(
                        l10n.translateImageBatchProgress(
                          entry.batchesDone,
                          total,
                        ),
                        textAlign: TextAlign.end,
                      ),
                    )
                  : null,
            ),
          ),
          // The delete's size, the two circles mirroring each other across
          // the panes. One of the card's controls, which Scroll to bottom
          // keeps clear of.
          TranslateCardControl(
            child: CircleStopButton(
              diameter: TranslateDeleteButton.size,
              // One batch has no progress worth a fraction: the ring spins.
              progress: total > 1 ? entry.batchesDone / total : null,
              onStop: () => ref
                  .read(translateControllerProvider.notifier)
                  .cancelImage(entry.id),
            ),
          ),
          const Spacer(),
        ],
      );
    }
    // View, save and the text only mean anything once a translation exists.
    final translated = entry.boxes.isNotEmpty;
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        if (translated) ...[
          _circle(
            context,
            icon: AppIcons.viewFullScreen,
            tooltip: l10n.translateActionViewImage,
            onPressed: actions.exporting || !imageAvailable
                ? null
                : actions.view,
          ),
          // While the image is saved its spinner takes Save's own place, as
          // in the full-screen viewer, so no button moves under the finger
          // (owner, 2026-11-11, TR-30.4).
          _circle(
            context,
            icon: AppIcons.download,
            busy: actions.exporting,
            tooltip: l10n.drawSaveToDevice,
            onPressed: actions.exporting || !imageAvailable
                ? null
                : actions.save,
          ),
          _circle(
            context,
            icon: AppIcons.extractedText,
            tooltip: l10n.translateTitleText,
            onPressed: () => _showTextSheet(context, ref),
          ),
        ],
        _circle(
          context,
          icon: AppIcons.retry,
          tooltip: l10n.actionRetry,
          onPressed: actions.exporting || !imageAvailable
              ? null
              : () => ref
                    .read(translateControllerProvider.notifier)
                    .translateImage(entry.id),
        ),
      ],
    );
  }

  /// One of the bar's actions, which Scroll to bottom keeps clear of; [busy]
  /// shows a spinner in place of its icon.
  Widget _circle(
    BuildContext context, {
    required IconData icon,
    required VoidCallback? onPressed,
    required String tooltip,
    bool busy = false,
  }) => TranslateCardControl(
    child: IconButton(
      icon: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon),
      iconSize: 20,
      tooltip: tooltip,
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        foregroundColor: context.appSecondaryText,
      ),
      onPressed: onPressed,
    ),
  );

  /// The translations painted over the image (each translated region's
  /// text, without the recognized source; regions whose translation equals
  /// the source are not in it) as a scrollable sheet, so they are still
  /// selectable and copyable as plain text.
  void _showTextSheet(BuildContext context, WidgetRef ref) {
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) => PictureTextSheet(
          title: AppLocalizations.of(context).translateTitleText,
          text: entry.resultText,
          localeId:
              (entry.translationLanguage ??
                      ref.watch(translateControllerProvider).target ??
                      ref.watch(translateTargetProvider) ??
                      TranslateLang.en)
                  .name,
        ),
      ),
    );
  }
}

/// Actions owned by the paired image card.
@immutable
class TranslateImageActions {
  const TranslateImageActions({
    required this.save,
    required this.view,
    this.exporting = false,
  });

  final bool exporting;

  /// Opens the translated image full screen; the viewer can also show the source.
  final VoidCallback view;

  /// Exports the native-resolution translated composite.
  final VoidCallback save;
}
