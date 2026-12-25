import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';

/// What Draw shows in a [size] square for a picture whose file is gone (or
/// cannot be read), where it once showed a grey square: a broken-picture
/// icon and words under it. A result tile, on a phone too (two to a row
/// there), has room for Translate's "This image is no longer available.";
/// a smaller one, in a very narrow window, shows "Image missing"; a
/// history thumbnail the icon alone. A screen reader hears Translate's
/// words at every size.
class DrawMissingPicture extends StatelessWidget {
  const DrawMissingPicture({super.key, required this.size});

  final double size;

  /// The smallest square with words under the icon, and the smallest with
  /// Translate's whole sentence.
  static const wordsFrom = 64.0, sentenceFrom = 96.0;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = l10n.translateImageMissing;
    final words = size >= sentenceFrom
        ? text
        : size >= wordsFrom
        ? l10n.drawImageMissing
        : null;
    return Semantics(
      image: true,
      label: text,
      child: Container(
        key: const ValueKey('draw-missing-picture'),
        width: size,
        height: size,
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        padding: EdgeInsets.all(
          words == null
              ? 0
              : words == text
              ? AppSpacing.sm
              : AppSpacing.xs,
        ),
        alignment: Alignment.center,
        child: ClipRect(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                AppIcons.pictureMissing,
                size: words == null ? size / 2 : 28,
                color: context.appSecondaryText,
              ),
              if (words != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Flexible(
                  child: ExcludeSemantics(
                    child: Text(
                      words,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.appSecondaryText,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
