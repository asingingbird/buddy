import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/save_image_action.dart';
import '../../ui/widgets/top_bar.dart';

/// A minimal full-screen, pinch/pan zoomable image viewer for raw bytes (e.g.
/// a reference image in the Draw composer). For persisted candidates that need
/// use-as-reference and paging, use DrawLightbox instead.
///
/// Always offers a save action: an image the user opened full-screen is one
/// they may want to keep, whichever screen it came from.
///
/// When [onAnnotate] is provided, an "Annotate" action is shown in the app bar
/// (the viewer pops itself, then invokes the callback).
class ImageViewerPage extends StatelessWidget {
  const ImageViewerPage({
    super.key,
    required this.bytes,
    this.title,
    this.onAnnotate,
    this.saveName = 'buddy_image',
    this.mimeType = 'image/png',
  });

  final Uint8List bytes;
  final String? title;
  final VoidCallback? onAnnotate;

  /// Filename stem for the saved copy, without an extension; the same for
  /// every picture, so it is offered with the save's date and time
  /// (TR-41 line 11 B).
  final String saveName;
  final String mimeType;

  static Future<void> show(
    BuildContext context,
    Uint8List bytes, {
    String? title,
    VoidCallback? onAnnotate,
    String saveName = 'buddy_image',
    String mimeType = 'image/png',
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImageViewerPage(
          bytes: bytes,
          title: title,
          onAnnotate: onAnnotate,
          saveName: saveName,
          mimeType: mimeType,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      // An opaque theme toolbar keeps image colours from reducing contrast.
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        leadingWidth: topBarLeadingWidth(1),
        leading: TopBarCluster.leading(
          children: [
            TopBarIconButton(
              tooltip: AppLocalizations.of(context).actionClose,
              icon: const Icon(AppIcons.close),
              color: Theme.of(context).colorScheme.onSurface,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        title: title == null ? null : Text(title!),
        actions: [
          TopBarCluster.actions(
            children: [
              if (onAnnotate != null)
                TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    onAnnotate!();
                  },
                  style: TextButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                  child: Text(
                    AppLocalizations.of(context).chatAnnotate,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              // Last, matching every other viewer: save is the one action they all
              // share, so it keeps a fixed slot regardless of the actions beside it.
              SaveImageButton(
                bytes: bytes,
                suggestedName: saveName,
                mimeType: mimeType,
                stamped: true,
              ),
            ],
          ),
        ],
      ),
      // The picture clear of a side system bar or cutout, as the top bar, so
      // it centres on what you can see and pinch-zoom stays inside that area;
      // beside the side rail the rail keeps its side (UNC-220).
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(child: InteractiveViewer(child: Image.memory(bytes))),
      ),
    );
  }
}
