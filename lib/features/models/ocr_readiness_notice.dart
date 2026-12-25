import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ort_support.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/ocr/ocr_model_catalog.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/image_picker_buttons.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'model_download_coordinator.dart';
import 'ocr_readiness.dart';

/// Waits visibly for a user-requested disk check, preserving the requested
/// picker in the caller. Failed checks are errors, not a missing-model verdict.
Future<bool> ensureOcrReady(
  BuildContext context,
  WidgetRef ref, {
  required String Function(AppLocalizations) unsupportedMessage,
}) async {
  var value = ref.read(ocrReadinessProvider);
  if (!value.hasError &&
      ocrReadinessOrChecking(value).readiness == ModelReadiness.checking) {
    final completed = await showDialog<bool>(
      context: context,
      builder: (_) => const _OcrCheckingDialog(),
    );
    if (!context.mounted || completed != true) return false;
    value = ref.read(ocrReadinessProvider);
  }
  if (!value.hasError && ocrReadinessOrChecking(value).isReady) return true;
  if (!context.mounted) return false;
  await showAppPickerSheet<void>(
    context: context,
    fitContent: true,
    builder: (context) => Consumer(
      builder: (context, ref, _) {
        final current = ref.watch(ocrReadinessProvider);
        final l10n = AppLocalizations.of(context);
        if (current.hasError) {
          return SharedErrorPanel(
            error: describeError(
              l10n,
              current.error!,
              context: ErrorContext.tool,
            ),
            errorContext: ErrorContext.tool,
          );
        }
        final state = ocrReadinessOrChecking(current);
        if (state.isReady) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.of(context).pop();
            }
          });
        }
        if (state.readiness == ModelReadiness.checking) {
          return _checkingOcr(context);
        }
        return SingleChildScrollView(
          child: OcrReadinessNotice(
            state: state,
            unsupportedMessage: unsupportedMessage(l10n),
          ),
        );
      },
    ),
  );
  return false;
}

class _OcrCheckingDialog extends ConsumerStatefulWidget {
  const _OcrCheckingDialog();

  @override
  ConsumerState<_OcrCheckingDialog> createState() => _OcrCheckingDialogState();
}

class _OcrCheckingDialogState extends ConsumerState<_OcrCheckingDialog> {
  bool _closing = false;

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(ocrReadinessProvider);
    if (!_closing &&
        (value.hasError ||
            ocrReadinessOrChecking(value).readiness !=
                ModelReadiness.checking)) {
      _closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(true);
      });
    }
    return _checkingOcr(context);
  }
}

Widget _checkingOcr(BuildContext context) {
  final label = AppLocalizations.of(context).ocrChecking;
  return Center(
    child: Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(semanticsLabel: label),
            const SizedBox(height: AppSpacing.md),
            Text(label, style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    ),
  );
}

/// The shared, typed rendering of on-device OCR readiness for a tool's
/// empty/blocked state — used by BOTH the OCR tool and Image Translate.
///
/// One widget rather than a copy per screen, because the two surfaces had
/// drifted: each re-derived what to say from a coarse status enum, so the same
/// underlying condition produced different sentences, and neither could describe
/// a download in flight or damaged files at all. Rendering from
/// [ModelReadinessState] makes every state observable in both tools by
/// construction, and keeps the download affordance identical (a shared
/// [OcrModelDownloadButton] width) which the entry-point tests pin.
///
/// Renders NOTHING when the model is ready — the caller's normal content is the
/// whole story then.
class OcrReadinessNotice extends ConsumerWidget {
  const OcrReadinessNotice({
    super.key,
    required this.state,
    required this.unsupportedMessage,
    this.messageless = false,
    this.onCard = false,
  });

  /// The composed readiness (see `ocrReadinessProvider`).
  final ModelReadinessState state;

  /// What to say when this host can't run the engine at all.
  ///
  /// Supplied by the caller, not derived here, because the honest sentence
  /// differs per tool: the OCR tool has a working alternative (its vision
  /// engine) and should point at it, whereas image translation has no non-ORT
  /// path and can only name the OS requirement.
  final String unsupportedMessage;

  /// Render only the progress + remedy, omitting the message.
  ///
  /// For a caller that has ALREADY said what went wrong — an error panel whose
  /// text came from the same readiness — where repeating the sentence would show
  /// the user the same thing twice. The affordance is still worth sharing: it is
  /// the part that must match the state, and the part each screen used to
  /// hardcode.
  final bool messageless;

  /// Drawn on a card's grey (`appSurface`), as an OCR card's and Translate's
  /// picture card's: its buttons take `appAccentText`, as `SettingsCard`'s
  /// do, since the accent reads only 4.31:1 on that grey in light (owner,
  /// 2026-11-30, XC-73.3 A; XC-32). On the page, the accent stays.
  final bool onCard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final download = ref.watch(
      modelDownloadCoordinatorProvider,
    )[OcrModelCatalog.ppOcrV6.id];
    final paused = download?.isPaused ?? false;
    final progressState = paused ? download!.readiness : state;
    // Still while paused, as the Settings row (SET-43): a pause before the
    // first byte, or during a file's check, has no fraction (TR-41).
    final fraction = paused
        ? progressState.determinateFraction ?? 0
        : progressState.determinateFraction;
    final percent = progressState.determinatePercent;
    if (state.isReady) return const SizedBox.shrink();
    // Keep an unsolicited startup check quiet. When the user requests a
    // picker, ensureOcrReady shows the centered checking overlay and waits for
    // the verdict before opening the picker or this notice.
    if (state.readiness == ModelReadiness.checking && !paused) {
      return const SizedBox.shrink();
    }

    final message = paused
        ? l10n.modelDownloadPaused
        : switch (state.readiness) {
            // Named by the tool: the OS requirement, and the way out if there is one.
            ModelReadiness.unsupported => unsupportedMessage,
            // Keep the established sentence for the plain "not downloaded" case: it
            // names PP-OCRv6, which is what the download button offers, and the entry
            // point tests pin that wording.
            ModelReadiness.missing => l10n.ocrErrorOcrUnavailable,
            _ => modelReadinessMessage(
              l10n,
              state,
              displayName: OcrModelCatalog.ppOcrV6.displayName,
            ),
          };

    final notice = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!messageless)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            // Wraps between words; a word too wide even alone is drawn just
            // small enough (XC-45.12; XC-50.21).
            child: WholeWordsText(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                // Damaged files are a fault the user must act on, not a neutral
                // "not set up yet" — colour it like the error it is.
                color: state.readiness == ModelReadiness.corrupt
                    ? theme.colorScheme.error
                    : context.appSecondaryText,
              ),
            ),
          ),
        // Only while bytes are moving against a known total does a bar have a
        // value; every other busy phase is indeterminate by construction.
        if (state.isBusy || paused) ...[
          const SizedBox(height: 16),
          // Centred like the message above it, run by run, so Open settings
          // sits on the notice's centre when it wraps alone (owner,
          // 2026-11-11, TR-30.2).
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 16,
            children: [
              SizedBox(
                width: 200,
                // A pill, as Backup's bar (owner, 2026-11-15, R6 A).
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: LinearProgressIndicator(value: fraction),
                ),
              ),
              if (percent != null) Text('$percent%'),
              TextButton(
                onPressed: () =>
                    context.push('/settings/providers?section=ocr'),
                child: Text(
                  l10n.actionOpenSettings,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ] else if (_remedyAction(context, ref, l10n) case final action?) ...[
          const SizedBox(height: 16),
          action,
        ],
        const SizedBox(height: AppSpacing.md),
      ],
    );
    if (!onCard) return notice;
    return TextButtonTheme(
      data: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: context.appAccentText,
        ).merge(TextButtonTheme.of(context).style),
      ),
      child: notice,
    );
  }

  /// The affordance for [ModelReadinessState.remedy], or null when the state has
  /// no action the user can take here.
  ///
  /// Driven by the typed remedy rather than by the state, so a state that maps to
  /// an existing remedy automatically gets the right control — and an
  /// unsupported host can never be offered a download that cannot help.
  Widget? _remedyAction(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    switch (state.remedy) {
      case ModelRemedy.download:
        // Routes to Settings rather than starting the transfer inline: the
        // download is metered and users expect to start it where they can see
        // its size, and this keeps the tools' empty states read-only.
        return OcrModelDownloadButton(
          onPressed: () => context.push('/settings/providers?section=ocr'),
        );
      case ModelRemedy.redownload:
        return ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
          child: TextButton.icon(
            onPressed: () => context.push('/settings/providers?section=ocr'),
            icon: const Icon(AppIcons.retry),
            label: Text(
              l10n.modelActionRedownload,
              textAlign: TextAlign.center,
              softWrap: true,
            ),
          ),
        );
      case ModelRemedy.cancel:
        return TextButton(
          onPressed: () => context.push('/settings/providers?section=ocr'),
          child: Text(l10n.actionOpenSettings),
        );
      // Nothing to offer: ready needs no action, and unsupported is answered by
      // the message above (a download would not help).
      case ModelRemedy.none:
      case ModelRemedy.explainUnsupported:
        return null;
    }
  }
}

/// The sentence for an OS that can't load the OCR engine, for a tool that has NO
/// alternative path (image translation). Names the requirement and the host's
/// version so the user can tell whether an OS update fixes it.
String ocrUnsupportedOsMessage(AppLocalizations l10n) =>
    l10n.ocrErrorUnsupportedOs(
      OrtSupport.requiredMacOsVersion,
      OrtSupport.currentMacOsVersion ?? 'unknown',
    );

/// The same, for a tool that DOES have an alternative (the OCR tool's vision
/// engine): it points at that instead of dead-ending.
String ocrUnsupportedOsUseVisionMessage(AppLocalizations l10n) =>
    l10n.ocrErrorUnsupportedOsUseVision(
      OrtSupport.requiredMacOsVersion,
      OrtSupport.currentMacOsVersion ?? 'unknown',
    );
