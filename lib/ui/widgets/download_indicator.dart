import 'package:material_ui/material_ui.dart';

import '../../domain/speech/speech_model.dart';
import '../../features/settings/widgets/local_model_widgets.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/download_progress.dart';
import '../app_icons.dart';
import 'stop_controls.dart';

/// Confirms Stop only when more than 5% of the model would be thrown away
/// ([fraction], see [stopDiscardsFraction]). Stopping discards partial files;
/// pausing retains them without confirmation.
Future<bool> confirmStopDownload(BuildContext context, double? fraction) async {
  if (fraction == null || fraction <= 0.05) return true;
  final l10n = AppLocalizations.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.modelCancelDownloadConfirmTitle),
          content: Text(l10n.modelCancelDownloadConfirmBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.actionCancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.modelCancelDownloadConfirmAction),
            ),
          ],
        ),
      ) ==
      true;
}

/// The share of a model that Stop would throw away: what has arrived while
/// bytes move; all of it once the transfer has ended (verifying, extracting,
/// installing); and, before an attempt's first progress or while its size is
/// unknown, what the interrupted attempt's [row] records as on disk.
///
/// Not the progress ring's fraction, which is null in exactly those phases,
/// so a Stop there would discard a whole model without asking (APP-22).
double? stopDiscardsFraction(DownloadProgress? live, ModelDownload? row) =>
    switch (live?.phase) {
      DownloadPhase.verifying ||
      DownloadPhase.extracting ||
      DownloadPhase.installing => 1,
      DownloadPhase.downloading || null => switch ((
        live?.determinateFraction,
        row?.progress,
      )) {
        (final double live, final double row) => live > row ? live : row,
        (final double live, _) => live,
        (_, final double row) => row,
        _ => null,
      },
    };

/// A model download's Pause/Resume and Stop, built like read aloud's
/// controls (owner, 2026-11-16): Pause/Resume is an icon button like the
/// model row's others ([LocalModelActionButton]: its 24 px icon, colour,
/// 32 px highlight and 48 px target), and Stop is the Stop that stands for
/// such a button ([CircleStopButton.forIcon]): its ring and fill the icon's
/// size, the button's own highlight, and the ring filling with the download.
/// Pausing keeps the partial; Stop confirms when more than 5% of the model
/// would go ([discards]) and discards it.
class DownloadIndicator extends StatefulWidget {
  const DownloadIndicator({
    super.key,
    required this.onCancel,
    this.onPauseResume,
    this.paused = false,
    this.fraction,
    this.discards,
    this.displayName,
  });

  /// 0..1 download fraction, or null while the size is unknown: the Stop's
  /// ring then spins.
  final double? fraction;

  /// The share of the model Stop would throw away ([stopDiscardsFraction]),
  /// which decides whether Stop asks first; [fraction] when null.
  final double? discards;

  /// Invoked when the user confirms stopping and discarding the partial.
  final VoidCallback onCancel;

  final VoidCallback? onPauseResume;
  final bool paused;
  final String? displayName;

  @override
  State<DownloadIndicator> createState() => _DownloadIndicatorState();
}

class _DownloadIndicatorState extends State<DownloadIndicator> {
  Future<void> _handleCancel(BuildContext context) async {
    final discards = widget.discards ?? widget.fraction;
    final cancel = widget.onCancel;
    if (!await confirmStopDownload(context, discards)) return;
    if (!mounted || widget.onCancel != cancel) return;
    cancel();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final paused = widget.paused;
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      runSpacing: 4,
      children: [
        LocalModelActionButton(
          tooltip: paused ? l10n.modelResumeDownload : l10n.modelPauseDownload,
          semanticLabel: widget.displayName == null
              ? null
              : paused
              ? l10n.modelNamedResume(widget.displayName!)
              : l10n.modelNamedPause(widget.displayName!),
          icon: paused ? AppIcons.downloadResume : AppIcons.downloadPause,
          onPressed: widget.onPauseResume,
        ),
        LocalModelControlSemantics(
          label: widget.displayName == null
              ? l10n.actionStop
              : l10n.modelNamedStop(widget.displayName!),
          onTap: () => _handleCancel(context),
          child: CircleStopButton.forIcon(
            onStop: () => _handleCancel(context),
            iconSize: localModelActionIconSize,
            highlight: localModelActionSlot,
            // A paused download of unknown size shows an empty, still ring.
            progress: paused ? widget.fraction ?? 0 : widget.fraction,
            spinning: !paused,
          ),
        ),
      ],
    );
  }
}
