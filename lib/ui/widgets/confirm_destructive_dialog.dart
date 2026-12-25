import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Shows a standardized confirmation before sensitive removal or deletion.
/// Saved-list callers explain their Undo window; confirmed wipes remain separate.
/// [cancelLabel] names staying put where Cancel would be unclear (Keep
/// editing, before discarding what isn't saved).
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  required String body,
  String? actionLabel,
  String? cancelLabel,
}) async {
  final l10n = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(cancelLabel ?? l10n.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(context, true),
          // Its lines centred once it wraps, so none reaches the pill's
          // rounded ends (owner, 2026-11-11, XC-47).
          child: Text(
            actionLabel ?? l10n.actionDelete,
            textAlign: TextAlign.center,
          ),
        ),
      ],
    ),
  );
  return result == true;
}

/// Discard offers Undo before deleting resumable bytes; Stop keeps them.
Future<bool> confirmDiscardPartialDownload(
  BuildContext context,
  String displayName,
) {
  final l10n = AppLocalizations.of(context);
  return confirmDestructive(
    context,
    title: l10n.confirmDiscardPartialTitle(displayName),
    body: l10n.confirmDiscardPartialBody,
    actionLabel: l10n.modelActionDiscard,
  );
}
