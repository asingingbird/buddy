import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/widgets/save_image_action.dart';
import '../../ui/widgets/save_location.dart';
import '../../ui/widgets/top_bar.dart';
import 'translate_controller.dart'
    show ImageEntry, OcrBox, TranslatePhase, translateControllerProvider;
import 'translate_overlay.dart';

class TranslateImageViewer extends StatefulWidget {
  const TranslateImageViewer({
    super.key,
    required this.bytes,
    required this.boxes,
    required this.obstacles,
    this.walls = const [],
    this.textLocale,
    required this.initialShowOriginal,
    this.entryId,
  });

  final Uint8List bytes;

  /// The card it was opened from: while that picture is translated, the
  /// viewer shows its translations as they arrive, as the card does, and
  /// saves once it is done (owner, 2026-11-23). Null: [boxes] as given.
  final String? entryId;
  final List<OcrBox> boxes;
  final List<List<double>> obstacles;

  /// Frames and rules the translations try to stay inside (IMG-10 B).
  final List<List<double>> walls;

  /// The translation's language (TranslateImageOverlay.textLocale).
  final Locale? textLocale;
  final bool initialShowOriginal;

  @override
  State<TranslateImageViewer> createState() => _TranslateImageViewerState();
}

class _TranslateImageViewerState extends State<TranslateImageViewer> {
  late bool _showOriginal = widget.initialShowOriginal;
  final _overlayKey = GlobalKey<TranslateImageOverlayState>();
  bool _exporting = false;

  /// What is drawn: the card's entry as it is now, while [widget.entryId]
  /// is followed; else the boxes given.
  late List<OcrBox> _boxes = widget.boxes;
  late List<List<double>> _obstacles = widget.obstacles;
  late List<List<double>> _walls = widget.walls;
  late Locale? _textLocale = widget.textLocale;
  bool _working = false;

  Future<void> _save() async {
    if (_exporting || _working) return;
    setState(() => _exporting = true);
    try {
      final original = _showOriginal || _boxes.isEmpty;
      // A translation that cannot be drawn is reported
      // (exportTranslatedPicture).
      final bytes = original
          ? widget.bytes
          : await exportTranslatedPicture(context, _overlayKey.currentState);
      if (!mounted || bytes == null) return;
      await saveImageBytes(
        context,
        bytes: bytes,
        // With the save's date and time, so one save never replaces
        // another (TR-41 line 11 B).
        suggestedName:
            '${stampedFileName('buddy_translate')}${original ? '_original' : ''}',
        mimeType: original ? translationImageMime(bytes) : 'image/png',
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entryId = widget.entryId;
    if (entryId == null) return _viewer(context);
    return Consumer(
      builder: (context, ref, _) {
        final entry = ref.watch(
          translateControllerProvider.select(
            (s) => s.imageEntries.where((e) => e.id == entryId).firstOrNull,
          ),
        );
        _follow(entry);
        return _viewer(context);
      },
    );
  }

  /// [entry] as the card shows it now; gone (deleted), the last drawing.
  void _follow(ImageEntry? entry) {
    if (entry == null) return;
    _boxes = entry.boxes;
    _obstacles = entry.obstacles;
    _walls = entry.walls;
    _textLocale = entry.translationLanguage?.locale;
    _working = entry.phase == TranslatePhase.working;
  }

  Widget _viewer(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      // The opaque theme toolbar sits above the image, preserving contrast
      // for both light documents and dark photographs.
      //
      // This viewer can't just reuse ImageViewerPage: it owns the
      // original/translation toggle and renders TranslateImageOverlay rather
      // than raw bytes.
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        elevation: 0,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        leadingWidth: topBarLeadingWidth(1),
        // Close icon rather than the default back arrow, matching DrawLightbox —
        // this is a dismissable full-screen viewer, not a navigation step.
        leading: TopBarCluster.leading(
          children: [
            TopBarIconButton(
              icon: const Icon(AppIcons.close),
              tooltip: AppLocalizations.of(context).actionClose,
              color: Theme.of(context).colorScheme.onSurface,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        actions: [
          TopBarCluster.actions(
            children: [
              TopBarIconButton(
                icon: Icon(
                  _showOriginal
                      ? AppIcons.viewTranslated
                      : AppIcons.viewOriginal,
                ),
                tooltip: _showOriginal
                    ? AppLocalizations.of(
                        context,
                      ).translateActionShowTranslation
                    : AppLocalizations.of(context).translateActionShowOriginal,
                color: Theme.of(context).colorScheme.onSurface,
                onPressed: _exporting
                    ? null
                    : () => setState(() {
                        _showOriginal = !_showOriginal;
                      }),
              ),
              // Export the same native-resolution composite shown by the viewer.
              TopBarIconButton(
                icon: _exporting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.download),
                tooltip: AppLocalizations.of(context).drawSaveToDevice,
                color: Theme.of(context).colorScheme.onSurface,
                // Saved once the picture is translated, not half-drawn.
                onPressed: _exporting || _working ? null : _save,
              ),
            ],
          ),
        ],
      ),
      // Clear of a side system bar or cutout, so the picture centres under
      // the title (XC-53).
      body: SafeArea(
        top: false,
        bottom: false,
        child: InteractiveViewer(
          maxScale: 5.0,
          minScale: 0.5,
          child: Center(
            child: TranslateImageOverlay(
              key: _overlayKey,
              bytes: widget.bytes,
              boxes: _showOriginal ? const [] : _boxes,
              obstacles: _showOriginal ? const [] : _obstacles,
              walls: _showOriginal ? const [] : _walls,
              textLocale: _textLocale,
              // Shown at most 4096 px on its longer side (review
              // 2026-11-23): a 48 MP photo held 600 MB at full size, the
              // picture, its drawing and their pixels. Save draws it at
              // full size.
              displaySize: const Size(4096, 4096),
            ),
          ),
        ),
      ),
    );
  }
}
