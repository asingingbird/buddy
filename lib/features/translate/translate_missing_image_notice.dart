import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';

/// Shown in a pane whose image can no longer be shown — the attachment row is
/// gone, the file it points at is missing (e.g. the app container was cleared,
/// or a backup restored the database without the image files), or that pane's
/// decode failed.
///
/// This used to render an endless spinner, because `bytesOf` returns null both
/// while loading and when the image is unrecoverable. A dead reference cannot fix
/// itself, so the pane says so; the card's bottom bar's delete removes the row.
/// Each pane says it for itself, so a card keeps its two panes side by side and
/// a pane that can still show its image does. The card's pair grows to this
/// notice's height rather than holding it in the image box (REG-227).
class TranslateMissingImagePane extends StatelessWidget {
  const TranslateMissingImagePane({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            AppIcons.pictureMissing,
            size: 40,
            color: context.appSecondaryText,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            AppLocalizations.of(context).translateImageMissing,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

/// Why both panes are missing, once under them: the card's file is gone.
/// [text] says what that costs on another tool's card (the OCR tool's: it
/// can't be read again; TR-41 line 8 A); Translate's says it can't be
/// translated again.
class TranslateMissingImageReason extends StatelessWidget {
  const TranslateMissingImageReason({super.key, this.text});

  final String? text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xs),
    child: Text(
      text ?? AppLocalizations.of(context).translateImageMissingDesc,
      textAlign: TextAlign.center,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: context.appSecondaryText),
    ),
  );
}
