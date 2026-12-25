import 'package:material_ui/material_ui.dart';
import '../../l10n/app_localizations.dart';

import '../app_icons.dart';
import '../tokens.dart';

/// Shared image-source buttons of the OCR tool's empty state and its add card.
/// Centralised so the icon, colour, shape, AND size stay identical across the
/// app and across platforms.
///
/// Both buttons are blue [FilledButton]s with a rounded-rect ([AppRadius.md])
/// shape and the same minimum size. They may grow when the UI font is enlarged.

/// Minimum width sized for the default labels; height is a touch-target floor.
const double _kImageButtonWidth = 160;
const double _kImageButtonHeight = 44;

double _pairedImageButtonWidth(BuildContext context) {
  final l10n = AppLocalizations.of(context);
  final style = Theme.of(context).textTheme.labelLarge ?? const TextStyle();
  var widest = 0.0;
  for (final label in [l10n.ocrActionTakePhoto, l10n.ocrActionChooseImage]) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    if (painter.width > widest) widest = painter.width;
  }
  // FilledButton.icon: 24px icon + 8px gap + 24px horizontal padding each side.
  final desired = widest + 24 + 8 + 48;
  final available = MediaQuery.sizeOf(context).width - 2 * AppSpacing.md;
  if (available <= 0) return _kImageButtonWidth;
  if (available < _kImageButtonWidth) return available;
  return desired.clamp(_kImageButtonWidth, available);
}

ButtonStyle _imageButtonStyle(BuildContext context) {
  final width = _pairedImageButtonWidth(context);
  return FilledButton.styleFrom(
    backgroundColor: Theme.of(context).colorScheme.primary,
    foregroundColor: Theme.of(context).colorScheme.onPrimary,
    minimumSize: Size(width, _kImageButtonHeight),
    maximumSize: Size.fromWidth(width),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
    ),
  );
}

/// "Take photo" — opens the camera (mobile only).
class TakePhotoButton extends StatelessWidget {
  const TakePhotoButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      style: _imageButtonStyle(context),
      icon: const Icon(AppIcons.attachCamera),
      label: Text(
        AppLocalizations.of(context).ocrActionTakePhoto,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// "Choose image" — picks an image from the gallery (mobile) or files (desktop).
/// Same blue style AND size as [TakePhotoButton] so the pair always matches.
class ChooseImageButton extends StatelessWidget {
  const ChooseImageButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      style: _imageButtonStyle(context),
      icon: const Icon(AppIcons.attachPhoto),
      label: Text(
        AppLocalizations.of(context).ocrActionChooseImage,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// Shared PP-OCRv6 download action used by OCR and Image Translate.
/// It sizes to its label, so the label stays on one line wherever it fits and
/// wraps only when the window is too narrow; the same label gives both empty
/// states the same width.
class OcrModelDownloadButton extends StatelessWidget {
  const OcrModelDownloadButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final available = MediaQuery.sizeOf(context).width - 2 * AppSpacing.lg;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: available > 0 ? available : 0),
      child: TextButton.icon(
        onPressed: onPressed,
        icon: const Icon(AppIcons.modelDownload),
        label: Text(
          AppLocalizations.of(context).ocrActionDownloadModel,
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}
