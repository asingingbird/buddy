import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/attachments/attachment_image.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/image_viewer_button.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/save_image_action.dart';
import '../../ui/widgets/save_location.dart';
import '../models/ocr_readiness.dart';
import '../models/ocr_readiness_notice.dart';
import 'translate_card_bars.dart';
import 'translate_controller.dart';
import 'translate_image_toolbar.dart';
import 'translate_image_viewer.dart';
import 'translate_missing_image_notice.dart';
import 'translate_overlay.dart';
import 'translate_scan_layer.dart';

class TranslateImageCard extends ConsumerStatefulWidget {
  const TranslateImageCard({
    super.key,
    required this.entry,
    required this.reorderIndex,
    required this.canReorder,
  });
  final ImageEntry entry;

  /// The card's index in the reorderable list, for its drag handle.
  final int reorderIndex;
  final bool canReorder;

  @override
  ConsumerState<TranslateImageCard> createState() => _TranslateImageCardState();
}

class _TranslateImageCardState extends ConsumerState<TranslateImageCard>
    with WidgetsBindingObserver, ReducedMotionRebuild {
  final _overlayKey = GlobalKey<TranslateImageOverlayState>();
  bool _exporting = false;

  /// A pane whose image could not be decoded shows the missing-image pane
  /// and is no button; the other pane still shows its image.
  bool _sourceFailed = false;
  bool _targetFailed = false;

  /// Whether the card was made before OCR found its lines, so its scan
  /// brings them in top to bottom; made again later in a run (scrolled
  /// back into view, Translate opened again), it outlines them at once
  /// (owner, 2026-11-27, TR-47.2 A).
  late final bool _revealFound;

  @override
  void initState() {
    super.initState();
    _revealFound = widget.entry.found.isEmpty;
    // Ask for the shape immediately, so the card can claim its real height on
    // the first frame rather than after the image loads.
    final id = widget.entry.attachmentId;
    if (id != null) unawaited(_primeAspect(id));
  }

  @override
  void didUpdateWidget(covariant TranslateImageCard old) {
    super.didUpdateWidget(old);
    final id = widget.entry.attachmentId;
    if (id != null && id != old.entry.attachmentId) {
      _sourceFailed = _targetFailed = false;
      _decodePaneWidth = null;
      unawaited(_primeAspect(id));
    }
  }

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  /// The pane width both panes are decoded for. While a window's width keeps
  /// changing they keep their last decode, drawn scaled and gapless as before,
  /// and decode for the new width once it has held for [_settleDelay]: one
  /// decode per resize, not a full decode and a cache entry per pixel width
  /// (TR-35 line 3). A new picture decodes at once.
  double? _decodePaneWidth;
  double? _pendingPaneWidth;
  Timer? _settle;
  static const _settleDelay = Duration(milliseconds: 250);

  double _settledPaneWidth(double live) {
    final settled = _decodePaneWidth;
    if (settled == null || settled == live) {
      _settle?.cancel();
      _settle = null;
      _pendingPaneWidth = null;
      return _decodePaneWidth = live;
    }
    if (live != _pendingPaneWidth) {
      _pendingPaneWidth = live;
      _settle?.cancel();
      _settle = Timer(_settleDelay, () {
        _settle = null;
        if (mounted) setState(() => _decodePaneWidth = _pendingPaneWidth);
      });
    }
    return settled;
  }

  /// Known aspect ratios by attachment id.
  ///
  /// Seeded from the attachment row, which records width/height at SAVE time —
  /// so a card knows its shape before a single pixel is read, and never has to
  /// resize once the image arrives. Resizing after layout is what moved the
  /// scroll position under the user's finger.
  ///
  /// Static because the shape of an image is a property of the image, not of
  /// this widget: a card rebuilt, scrolled away and returned to must reach the
  /// same answer without paying for it again.
  static final Map<String, double> _aspectCache = {};

  /// Reads the stored dimensions into [_aspectCache] and rebuilds if they were
  /// not already known. No decode, just the row the store already wrote.
  Future<void> _primeAspect(String attachmentId) async {
    if (_aspectCache.containsKey(attachmentId)) return;
    // Attachments saved before dimensions were recorded (and any restored from
    // an older backup) have null width/height; the store measures and backfills
    // them on read, so an existing library heals itself one image at a time
    // instead of needing a migration that reads every file at once.
    final size = await ref
        .read(attachmentStoreProvider)
        .dimensionsOf(attachmentId);
    if (size == null) return;
    _aspectCache[attachmentId] = size.aspect;
    if (mounted) setState(() {});
  }

  /// The attachment read, held across rebuilds.
  ///
  /// Built in [build] this was a NEW future every rebuild, so the FutureBuilder
  /// reset to `waiting` and the card collapsed to an unsized spinner before
  /// expanding again. That is why scrolling UP jumped while scrolling down felt
  /// fine: moving down only reveals cards the viewport hasn't measured, but
  /// moving up re-enters cards the list has already sized, and each one briefly
  /// lost its height — so SliverList corrected the extents underneath the
  /// gesture and the view skipped past the image being scrolled to.
  Future<Uint8List?>? _bytesFuture;
  String? _bytesFutureFor;

  Future<Uint8List?> _bytes(String attachmentId) {
    if (_bytesFutureFor != attachmentId || _bytesFuture == null) {
      _bytesFutureFor = attachmentId;
      _bytesFuture = ref.read(attachmentStoreProvider).bytesOf(attachmentId);
    }
    return _bytesFuture!;
  }

  /// Saves the translated composite at its native resolution; one that
  /// cannot be drawn is reported (exportTranslatedPicture).
  Future<void> _saveImage() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await exportTranslatedPicture(
        context,
        _overlayKey.currentState,
      );
      if (bytes == null || !mounted) return;
      await saveImageBytes(
        context,
        bytes: bytes,
        // Its viewer's name, with the save's date and time (TR-41 line
        // 11 B).
        suggestedName: stampedFileName('buddy_translate'),
        mimeType: 'image/png',
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _openViewer(Uint8List bytes, {bool source = false}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => TranslateImageViewer(
          bytes: bytes,
          // Opened while the picture is translated, it follows the card.
          entryId: widget.entry.id,
          boxes: widget.entry.boxes,
          obstacles: widget.entry.obstacles,
          walls: widget.entry.walls,
          textLocale: widget.entry.translationLanguage?.locale,
          initialShowOriginal: source,
        ),
      ),
    );
  }

  static const _minImageHeight = 120.0;
  static const _maxImageHeight = 480.0;

  /// The largest decode, in physical pixels, along either side of a pane.
  static const _maxDecode = 1600;

  /// The centre column between the panes, as on text cards: the divider.
  static const _centerGutter = 48.0;

  Widget _imagePair(Uint8List? bytes, double aspect, {required bool missing}) {
    final divider = SizedBox(
      width: _centerGutter,
      child: TranslateCardDivider(
        axis: Axis.vertical,
        handle: TranslateDragHandle(
          index: widget.reorderIndex,
          enabled: widget.canReorder,
          axis: Axis.vertical,
        ),
      ),
    );
    // A pane that can't show its image (the file is gone, or its decode
    // failed) says so in a notice that sets the pair's height, at least the
    // image box's 120 px, so the notice never runs over the delete below.
    // Both panes stay side by side, with the divider and grip between them as
    // on every other card (owner, 2026-11-08, REG-227).
    Widget fitted(Widget source, Widget target) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _minImageHeight),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: source),
            divider,
            Expanded(child: target),
          ],
        ),
      ),
    );
    if (missing) {
      return fitted(
        const TranslateMissingImagePane(),
        const TranslateMissingImagePane(),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final paneWidth = ((constraints.maxWidth - _centerGutter) / 2).clamp(
          1.0,
          double.infinity,
        );
        final height = (paneWidth / aspect).clamp(
          _minImageHeight,
          _maxImageHeight,
        );
        // Both panes decode to fit their box, so an image whose shape is not
        // known yet (or never, when its header can't be read) is never decoded
        // larger than the pane shows it.
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final decodePane = _settledPaneWidth(paneWidth);
        final decodeWidth = (decodePane * dpr).round().clamp(1, _maxDecode);
        final decodeHeight =
            ((decodePane / aspect).clamp(_minImageHeight, _maxImageHeight) *
                    dpr)
                .round()
                .clamp(1, _maxDecode);
        // Drawn from its attachment: the image cache keeps the picture
        // under its id and size, not a copy of its file, and a card
        // scrolled back into view reuses it (CHAT-52).
        final picture = bytes == null
            ? null
            : AttachmentImage.fit(
                ref.read(attachmentStoreProvider),
                widget.entry.attachmentId!,
                width: decodeWidth,
                height: decodeHeight,
              );
        // 16 px corners and focus ring, as OCR's image, on the picture
        // itself where it doesn't fill its pane (owner, 2026-11-15, R8).
        final corners = BorderRadius.circular(AppRadius.md);
        final source = bytes == null
            ? const Center(child: CircularProgressIndicator())
            : _sourceFailed
            ? const TranslateMissingImagePane()
            : ImageViewerButton(
                key: ValueKey('translate.source.${widget.entry.id}'),
                label: AppLocalizations.of(context).openOriginalImage,
                onOpen: () => _openViewer(bytes, source: true),
                borderRadius: corners,
                picture: picture,
                child: Image(
                  image: picture!,
                  excludeFromSemantics: true,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stack) {
                    _paneFailed(source: true);
                    // Its notice follows on the next frame, in a pair grown
                    // to fit it; in the image box it would overflow.
                    return const SizedBox.shrink();
                  },
                ),
              );
        // While it is translated (IMG-13 A) the picture is scanned: a light
        // while OCR reads, its lines outlined, each batch's translations
        // fading in. With reduced motion it dims under its stage instead.
        final working = widget.entry.phase == TranslatePhase.working;
        final still = reducedMotion(context);
        final target = bytes == null
            ? const Center(child: CircularProgressIndicator())
            : _targetFailed
            ? const TranslateMissingImagePane()
            : ImageViewerButton(
                key: ValueKey('translate.target.${widget.entry.id}'),
                label: AppLocalizations.of(context).openTranslatedImage,
                onOpen: () => _openViewer(bytes),
                borderRadius: corners,
                // The translation is drawn over the same picture, the same
                // shape in the same box.
                picture: picture,
                // With reduced motion the scrim dims the picture; its stage
                // is drawn whole over the pane, also on a picture lower or
                // narrower than it (REG-267 line 5).
                foreground: working && still
                    ? Container(
                        key: const ValueKey('translate-working-stage'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: AppSpacing.xs,
                        ),
                        decoration: ShapeDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          shape: const StadiumBorder(),
                        ),
                        child: Text(
                          widget.entry.found.isEmpty
                              ? AppLocalizations.of(
                                  context,
                                ).translateImageReading
                              : AppLocalizations.of(
                                  context,
                                ).translateImageTranslating,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                        ),
                      )
                    : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    TranslateImageOverlay(
                      key: _overlayKey,
                      bytes: bytes,
                      boxes: widget.entry.boxes,
                      obstacles: widget.entry.obstacles,
                      walls: widget.entry.walls,
                      textLocale: widget.entry.translationLanguage?.locale,
                      displaySize: Size(
                        decodeWidth.toDouble(),
                        decodeHeight.toDouble(),
                      ),
                      onDecodeFailed: () => _paneFailed(source: false),
                      fadeChanges: working && !still,
                      foreground: working && !still
                          ? TranslateScanLayer(
                              key: const ValueKey('translate-working-scan'),
                              found: widget.entry.found,
                              foundQuads: widget.entry.foundQuads,
                              boxes: widget.entry.boxes,
                              revealFound: _revealFound,
                            )
                          : null,
                    ),
                    if (working && still)
                      ColoredBox(
                        key: const ValueKey('translate-working-scrim'),
                        color: Theme.of(
                          context,
                        ).colorScheme.surface.withValues(alpha: 0.60),
                      ),
                  ],
                ),
              );
        if (bytes != null && (_sourceFailed || _targetFailed)) {
          // A pane still showing its image keeps its image box.
          Widget box(Widget pane, {required bool failed}) => failed
              ? pane
              : Center(
                  child: SizedBox(
                    width: double.infinity,
                    height: height,
                    child: pane,
                  ),
                );
          return fitted(
            box(source, failed: _sourceFailed),
            box(target, failed: _targetFailed),
          );
        }
        return SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: source),
              divider,
              Expanded(child: target),
            ],
          ),
        );
      },
    );
  }

  /// A pane's decode failed: from then on it shows the missing-image pane,
  /// not a button, and the pair grows to fit it. The overlay reports it from
  /// its decode, so it applies at once, before the overlay's own notice is
  /// laid out in the image box; the source image reports it while building,
  /// so it applies after the frame.
  void _paneFailed({required bool source}) {
    if (source ? _sourceFailed : _targetFailed) return;
    void fail() {
      if (!mounted) return;
      setState(() {
        if (source) {
          _sourceFailed = true;
        } else {
          _targetFailed = true;
        }
      });
    }

    if (!source) {
      fail();
      return;
    }
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => fail())
      ..ensureVisualUpdate();
  }

  Widget _warnings(BuildContext context) {
    final entry = widget.entry;
    final l10n = AppLocalizations.of(context);
    // A run's error over the translation kept from before it (owner,
    // 2026-11-23), then a partial result's count, the output limit and the
    // last cause, each on its own line.
    final lines = [
      if (entry.error case final error? when error.isNotEmpty) error,
      if (entry.batchesFailed > 0 && entry.phase == TranslatePhase.done) ...[
        l10n.translateErrorPartialBatches(entry.batchesFailed),
        if (entry.outputLimitReached) l10n.translateErrorOutputLimit,
        if (entry.batchCause case final cause? when cause.isNotEmpty) cause,
      ],
    ];
    final warning = lines.isEmpty ? null : lines.join('\n');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (warning != null)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              warning,
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (entry.ocrReadiness case final readiness?
            when readiness.remedy != ModelRemedy.none)
          OcrReadinessNotice(
            // A download started from it shows its progress here; when it
            // is done, the image is ready again (the controller).
            state: switch (ocrReadinessOrChecking(
              ref.watch(ocrReadinessProvider),
            )) {
              final live when live.isBusy => live,
              _ => readiness,
            },
            unsupportedMessage: '',
            messageless: true,
            onCard: true,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes(widget.entry.attachmentId!),
    builder: (context, snap) {
      final bytes = snap.data;
      final missing =
          snap.connectionState == ConnectionState.done && bytes == null;
      return Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        // The same small inset above the top bar and below the bottom bar, so
        // the two bars mirror each other.
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          kTranslateCardBarInset,
          AppSpacing.md,
          kTranslateCardBarInset,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kTranslateCardBarHeight,
              ),
              child: Center(
                child: TranslateImageToolbar(
                  entry: widget.entry,
                  // View, Save and Retry work from the translated image, so
                  // they need it to show.
                  imageAvailable: bytes != null && !_targetFailed,
                  actions: TranslateImageActions(
                    exporting: _exporting,
                    view: () {
                      if (bytes != null) _openViewer(bytes);
                    },
                    save: () {
                      if (bytes != null) unawaited(_saveImage());
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(height: kTranslateCardBarGap),
            _warnings(context),
            _imagePair(
              bytes,
              _aspectCache[widget.entry.attachmentId] ?? 1.0,
              missing: missing,
            ),
            if (missing) const TranslateMissingImageReason(),
            if (widget.entry.phase != TranslatePhase.working &&
                widget.entry.boxes.isEmpty &&
                widget.entry.resultText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                // Only the no-text hint or "No text needed translating." shows
                // here (a picture with text has boxes), so its lines centre
                // under the picture (owner, 2026-11-11, XC-49).
                child: SelectableText(
                  widget.entry.resultText,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: ref.watch(uiTextSizeProvider)),
                  contextMenuBuilder: appTextContextMenu,
                ),
              ),
            const SizedBox(height: kTranslateCardBarGap),
            // The delete, under the panes rather than beside them.
            TranslateCardBottomBar(
              onDelete: () => ref
                  .read(translateControllerProvider.notifier)
                  .deleteImageEntry(widget.entry.id),
            ),
          ],
        ),
      );
    },
  );
}
