import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/attachments/attachment_image.dart';
import '../../data/attachments/attachment_store_provider.dart';
import '../../data/attachments/image_dimensions.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/image_viewer_button.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/stop_controls.dart';
import '../draw/image_viewer_page.dart';
import '../models/ocr_readiness.dart';
import '../models/ocr_readiness_notice.dart';
import '../translate/picture_text_sheet.dart';
import '../translate/translate_card_bars.dart';
import '../translate/translate_missing_image_notice.dart';
import '../translate/translate_read_aloud.dart';
import '../translate/translate_scan_layer.dart';
import 'ocr_line_overlay.dart';
import 'ocr_screen_controller.dart';

/// One picture in the OCR tool's history, laid out as Translate's image
/// cards are (owner, 2026-11-23): its actions centred above, the picture,
/// and its delete below. While it is read the picture shows Translate's
/// scan; then each line found is outlined on it, its text laid over the
/// line to be selected and copied, and the text itself opens from the bar,
/// as Translate's translated text does (owner, 2026-11-24).
class OcrHistoryCard extends ConsumerStatefulWidget {
  const OcrHistoryCard({
    super.key,
    required this.entry,
    this.visionModel,
    this.onTryVision,
  });

  final OcrEntry entry;

  /// The vision model a card with no text offers to read it with, when
  /// on-device OCR found none (review 2026-11-23), and what doing so does.
  final String? visionModel;
  final VoidCallback? onTryVision;

  @override
  ConsumerState<OcrHistoryCard> createState() => _OcrHistoryCardState();
}

class _OcrHistoryCardState extends ConsumerState<OcrHistoryCard>
    with WidgetsBindingObserver, ReducedMotionRebuild {
  /// Each picture's shape by attachment id, from the row the store wrote
  /// when it saved the picture: a card sizes its picture before reading a
  /// pixel, so it never grows under the user's finger (as Translate's).
  static final Map<String, double> _aspects = {};

  /// The picture last shown, kept while the card is built: the newest card
  /// gives its bytes back to the store once another is added.
  Uint8List? _held;
  Future<Uint8List?>? _loading;
  String? _loadingFor;
  double? _aspect;

  /// The picture whose decode failed (a renamed HEIC, a cut-off download):
  /// the card shows the broken-picture notice in its place, as Translate's
  /// panes do, with nothing to open (XC-69.6 A).
  Object? _undecodable;

  static const _minImageHeight = 120.0;

  /// The picture spans the card, up to this high: it is what the card
  /// shows, its lines to be read and selected on it.
  static const _maxImageHeight = 640.0;

  /// The largest decode, in physical pixels, along either side.
  static const _maxDecode = 1600;

  /// The pane width the picture is decoded for. While a window's width keeps
  /// changing it keeps its last decode, drawn scaled, and decodes for the
  /// new width once it has held for [_settleDelay]: one decode per resize,
  /// not one per pixel width (as Translate's cards, TR-35 line 3).
  double? _decodeWidth;
  double? _pendingWidth;
  Timer? _settle;
  static const _settleDelay = Duration(milliseconds: 250);

  double _settledWidth(double live) {
    final settled = _decodeWidth;
    if (settled == null || settled == live) {
      _settle?.cancel();
      _settle = null;
      _pendingWidth = null;
      return _decodeWidth = live;
    }
    if (live != _pendingWidth) {
      _pendingWidth = live;
      _settle?.cancel();
      _settle = Timer(_settleDelay, () {
        _settle = null;
        if (mounted) setState(() => _decodeWidth = _pendingWidth);
      });
    }
    return settled;
  }

  @override
  void dispose() {
    _settle?.cancel();
    _dropHeldPicture();
    super.dispose();
  }

  /// The picture in hand as this card draws it, while it does: a card
  /// added by a read draws the bytes it was read from, and keeps drawing
  /// them once they are saved, so the picture is decoded once, not again
  /// from its file (CHAT-52).
  ResizeImage? _heldPicture;

  /// The picture drawn from [bytes] decoded to fit [width] × [height]. A
  /// picture this card already draws from the bytes in hand stays as it is.
  /// Else a stored picture is drawn from its attachment: the image cache
  /// keeps it under its id and size, not a copy of its file, and a card
  /// shown again reuses it. Only a picture not saved yet is drawn from the
  /// bytes in hand, under a key of its own, never the bytes.
  ImageProvider _pictureFor(Uint8List bytes, int width, int height) {
    final held = _heldPicture;
    if (held != null &&
        identical((held.imageProvider as _HeldBytes).bytes, bytes) &&
        held.width == width &&
        held.height == height) {
      return held;
    }
    _dropHeldPicture();
    final id = widget.entry.attachmentId;
    if (id != null) {
      return AttachmentImage.fit(
        ref.read(attachmentStoreProvider),
        id,
        width: width,
        height: height,
      );
    }
    return _heldPicture = ResizeImage(
      _HeldBytes(bytes),
      width: width,
      height: height,
      policy: ResizeImagePolicy.fit,
    );
  }

  /// Gives the held picture's decode back: nothing else can ask for it by
  /// its key, so in the cache it would only take room.
  void _dropHeldPicture() {
    final held = _heldPicture;
    if (held == null) return;
    _heldPicture = null;
    unawaited(held.evict());
  }

  /// Whether this card was seen being read: its lines then come in one
  /// after another as Translate's do; a card read before shows them at
  /// once.
  bool _sawWorking = false;

  @override
  void initState() {
    super.initState();
    _take(widget.entry);
  }

  @override
  void didUpdateWidget(covariant OcrHistoryCard old) {
    super.didUpdateWidget(old);
    _take(widget.entry);
  }

  void _take(OcrEntry entry) {
    if (entry.phase == OcrPhase.working) _sawWorking = true;
    _takePicture(entry);
  }

  void _takePicture(OcrEntry entry) {
    final bytes = entry.imageBytes;
    if (bytes != null && !identical(bytes, _held)) {
      _held = bytes;
      final size = imageDimensions(bytes);
      if (size != null) _aspect = size.aspect;
    }
    final id = entry.attachmentId;
    if (id == null) return;
    if (_aspects[id] case final known?) {
      _aspect = known;
    } else if (_aspect != null) {
      _aspects[id] = _aspect!;
    } else {
      unawaited(_primeAspect(id));
    }
  }

  Future<void> _primeAspect(String id) async {
    final size = await ref.read(attachmentStoreProvider).dimensionsOf(id);
    if (size == null) return;
    _aspects[id] = size.aspect;
    if (mounted && widget.entry.attachmentId == id) {
      setState(() => _aspect = size.aspect);
    }
  }

  /// The stored picture, read once per attachment and held across rebuilds
  /// (a new future each build would collapse the card while it loads).
  Future<Uint8List?> _load(String id) {
    if (_loadingFor != id || _loading == null) {
      _loadingFor = id;
      _loading = ref.read(attachmentStoreProvider).bytesOf(id).then((bytes) {
        if (bytes != null && mounted && widget.entry.attachmentId == id) {
          _held = bytes;
        }
        return bytes;
      });
    }
    return _loading!;
  }

  /// Whether the viewer is open: a tap on the picture's text and on its
  /// edge both open it, once.
  bool _viewing = false;

  void _openViewer(Uint8List bytes) {
    if (_viewing) return;
    _viewing = true;
    // The shared viewer: it carries the save action every full-screen image
    // gets.
    unawaited(
      ImageViewerPage.show(
        context,
        bytes,
        saveName: 'buddy_ocr',
        mimeType: widget.entry.imageMime,
      ).whenComplete(() => _viewing = false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final held = entry.imageBytes ?? _held;
    final id = entry.attachmentId;
    if (held != null || id == null) {
      return _card(context, held, missing: held == null);
    }
    return FutureBuilder<Uint8List?>(
      future: _load(id),
      builder: (context, snap) => _card(
        context,
        snap.data,
        missing:
            snap.connectionState == ConnectionState.done && snap.data == null,
      ),
    );
  }

  Widget _card(
    BuildContext context,
    Uint8List? bytes, {
    required bool missing,
  }) {
    final entry = widget.entry;
    final text = entry.text;
    return Container(
      key: ValueKey('ocr-card-${entry.id}'),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      // The same small inset above the top bar and below the bottom bar, so
      // the two bars mirror each other, as on Translate's cards.
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        kTranslateCardBarInset,
        AppSpacing.md,
        kTranslateCardBarInset,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kTranslateCardBarHeight,
            ),
            // Run again and the Stop take turns, so the focus moves with
            // them.
            child: Center(
              child: StopFocusHandoff(
                child: _bar(context, text, canRun: bytes != null),
              ),
            ),
          ),
          const SizedBox(height: kTranslateCardBarGap),
          ..._warnings(context),
          _pane(context, bytes, missing: missing),
          // What the file's loss costs here: reading it again (TR-41 line
          // 8 A); its text still opens, copies and saves.
          if (missing)
            TranslateMissingImageReason(
              text: AppLocalizations.of(context).ocrImageMissingDesc,
            ),
          ?_outcome(context),
          const SizedBox(height: kTranslateCardBarGap),
          TranslateCardBottomBar(
            onDelete: () =>
                ref.read(ocrToolControllerProvider.notifier).delete(entry.id),
          ),
        ],
      ),
    );
  }

  /// While the picture is read, its Stop; then reading aloud, copying and
  /// saving its text, once it has some, and Run again. Its text goes to
  /// Translate by Copy and paste, all of it or the part wanted (owner,
  /// 2026-11-24: sending everything read, names and all, wastes tokens).
  Widget _bar(BuildContext context, String text, {required bool canRun}) {
    final l10n = AppLocalizations.of(context);
    final entry = widget.entry;
    final ctl = ref.read(ocrToolControllerProvider.notifier);
    if (entry.phase == OcrPhase.working) {
      return TranslateCardControl(
        child: CircleStopButton(
          diameter: TranslateDeleteButton.size,
          onStop: () => ctl.stop(entry.id),
        ),
      );
    }
    // Its 48 px targets side by side, their icons 28 px apart: one row
    // from a 304 px window (TR-41 line 7 A).
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: AppSpacing.xs,
      children: [
        if (entry.hasText) ...[
          _circle(
            context,
            key: const ValueKey('ocr-detected-text'),
            icon: AppIcons.extractedText,
            tooltip: l10n.ocrDetectedText,
            onPressed: () => _showText(context, text),
          ),
          // Circles, as Translate's picture bar (XC-69.4 A): the compact
          // Read, its Stop the circle Stop, and a compact Copy all.
          TranslateCardControl(
            child: TranslateReadAloud(text: text, compact: true),
          ),
          TranslateCardControl(
            child: CopyButton(
              text: text,
              label: l10n.ocrActionCopyAll,
              compact: true,
            ),
          ),
          // Kept as a file (review 2026-11-23).
          TranslateCardControl(
            child: SaveToFileButton(
              text: text,
              suggestedName: 'buddy_ocr.txt',
              // With the save's date and time (TR-41 line 11 B).
              stamped: true,
              acceptedTypeGroups: [
                FileTypeGroups.labeled(
                  FileTypeGroups.plainText,
                  l10n.fileFilterText,
                ),
              ],
              compact: true,
              // As the bar's other circles; Copy all keeps its 15 px
              // (owner, 2026-11-25, XC-70.2 A, their note).
              iconSize: 20,
            ),
          ),
        ],
        _circle(
          context,
          icon: AppIcons.retry,
          tooltip: l10n.ocrRunAgain,
          onPressed: canRun ? () => ctl.rerun(entry.id) : null,
        ),
      ],
    );
  }

  /// The text found, as Translate shows a picture's translated text: a
  /// sheet with Copy and Read aloud over the text, to read, select and copy.
  void _showText(BuildContext context, String text) {
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => PictureTextSheet(
        key: const ValueKey('ocr-detected-text-sheet'),
        title: AppLocalizations.of(context).ocrDetectedText,
        text: text,
      ),
    );
  }

  /// One of the bar's actions, as Translate's image cards draw theirs.
  Widget _circle(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => TranslateCardControl(
    key: key,
    child: IconButton(
      icon: Icon(icon),
      iconSize: 20,
      tooltip: tooltip,
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        foregroundColor: context.appSecondaryText,
      ),
      onPressed: onPressed,
    ),
  );

  /// The picture across the card, its height following its shape.
  Widget _pane(
    BuildContext context,
    Uint8List? bytes, {
    required bool missing,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = (width / (_aspect ?? 1.0)).clamp(
          _minImageHeight,
          _maxImageHeight,
        );
        final broken = missing || _brokenPicture(bytes);
        return SizedBox(
          height: broken ? null : height,
          child: _picture(
            context,
            bytes,
            Size(width, height),
            missing: missing,
          ),
        );
      },
    );
  }

  Widget _picture(
    BuildContext context,
    Uint8List? bytes,
    Size box, {
    required bool missing,
  }) {
    if (missing || _brokenPicture(bytes)) {
      return const TranslateMissingImagePane();
    }
    if (bytes == null) return const Center(child: CircularProgressIndicator());
    // Decoded to fit its box × DPR, keeping its shape: a 12 MP photo never
    // fills the image cache for a card (TR-32 line 1). The box follows the
    // card's width only, so a window resized in height keeps the decode
    // (REG-291 line 19).
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final width = _settledWidth(box.width);
    final height = (width / (_aspect ?? 1.0)).clamp(
      _minImageHeight,
      _maxImageHeight,
    );
    final decodeWidth = (width * dpr).round().clamp(1, _maxDecode);
    final decodeHeight = (height * dpr).round().clamp(1, _maxDecode);
    final picture = _pictureFor(bytes, decodeWidth, decodeHeight);
    final working = widget.entry.phase == OcrPhase.working;
    final still = reducedMotion(context);
    // Tap the picture, or press Enter or Space on it, for the full-screen
    // viewer; 16 px corners and focus ring on the picture itself (owner,
    // 2026-11-15, R8).
    final button = ImageViewerButton(
      onOpen: () => _openViewer(bytes),
      borderRadius: BorderRadius.circular(AppRadius.md),
      picture: picture,
      // With reduced motion the picture dims under its stage, as
      // Translate's does.
      foreground: working && still ? _stage(context) : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image(
            image: picture,
            excludeFromSemantics: true,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (context, error, stack) {
              _markUndecodable(bytes);
              return const SizedBox.shrink();
            },
          ),
          if (working && still)
            ColoredBox(
              key: const ValueKey('ocr-reading-scrim'),
              color: Theme.of(
                context,
              ).colorScheme.surface.withValues(alpha: 0.60),
            )
          else
            ?_scan(box),
        ],
      ),
    );
    final lines = _lines(box, bytes);
    if (lines == null) return button;
    // Its lines' text over the picture, beside the button rather than in
    // it: a press that selects them focuses them alone, so the picture's
    // focus ring stays for the keyboard. A tap on the picture that selects
    // nothing opens the viewer from them.
    return Stack(fit: StackFit.expand, children: [button, lines]);
  }

  /// Whether [bytes], the picture shown, failed to decode.
  bool _brokenPicture(Uint8List? bytes) =>
      bytes != null && _undecodable == _pictureKey(bytes);

  /// What a decode failure is kept against: the stored picture's id, else
  /// the bytes in hand. Another picture (Run again's, a restore's) is tried
  /// afresh.
  Object _pictureKey(Uint8List bytes) => widget.entry.attachmentId ?? bytes;

  void _markUndecodable(Uint8List bytes) {
    final key = _pictureKey(bytes);
    if (_undecodable == key) return;
    // After the frame that reported it, which is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _undecodable = key);
    });
  }

  /// Where the picture is drawn in [box], once its shape is known.
  Rect? _drawn(Size box) {
    final aspect = _aspect;
    if (aspect == null) return null;
    return Alignment.center.inscribe(
      applyBoxFit(BoxFit.contain, Size(aspect, 1), box).destination,
      Offset.zero & box,
    );
  }

  /// What reading the picture shows over it, placed on the picture as it
  /// is drawn in [box]: while it is read, Translate's sweep of light (owner,
  /// 2026-11-23); then each line found outlined as Translate outlines the
  /// lines it found (owner, 2026-11-24).
  Widget? _scan(Size box) {
    final entry = widget.entry;
    final working = entry.phase == OcrPhase.working;
    final placed = entry.hasBoxes && !working;
    if (!working && !placed) return null;
    final drawn = _drawn(box);
    if (drawn == null) {
      // Not placed until the picture's shape is known; the sweep covers
      // the box meanwhile.
      return working
          ? const TranslateScanLayer(
              key: ValueKey('ocr-reading-scan'),
              found: [],
              boxes: [],
            )
          : null;
    }
    final boxes = [for (final block in entry.boxes) ...block];
    return Stack(
      children: [
        Positioned.fromRect(
          rect: drawn,
          child: TranslateScanLayer(
            key: ValueKey(working ? 'ocr-reading-scan' : 'ocr-line-boxes'),
            found: placed ? [for (final b in boxes) b.rect] : const [],
            foundQuads: placed ? [for (final b in boxes) b.quad] : const [],
            boxes: const [],
            // A card read just now brings its lines in as Translate's do;
            // one read before shows them at once.
            revealFound: _sawWorking,
          ),
        ),
      ],
    );
  }

  /// Each line's text over its box, to be selected and copied (owner,
  /// 2026-11-24), on the picture as it is drawn in [box].
  Widget? _lines(Size box, Uint8List bytes) {
    final entry = widget.entry;
    if (!entry.hasBoxes || entry.phase == OcrPhase.working) return null;
    final drawn = _drawn(box);
    if (drawn == null) return null;
    return Stack(
      children: [
        Positioned.fromRect(
          rect: drawn,
          child: OcrLineOverlay(
            key: ValueKey('ocr-lines-${entry.id}'),
            blocks: entry.blocks,
            boxes: entry.boxes,
            onTap: () => _openViewer(bytes),
          ),
        ),
      ],
    );
  }

  /// The picture's stage over it, with reduced motion, as Translate's.
  Widget _stage(BuildContext context) => Container(
    key: const ValueKey('ocr-reading'),
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.sm,
      vertical: AppSpacing.xs,
    ),
    decoration: ShapeDecoration(
      color: Theme.of(context).colorScheme.surface,
      shape: const StadiumBorder(),
    ),
    child: Text(
      AppLocalizations.of(context).ocrReading,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );

  /// Above the picture, as on Translate's cards: an error with its remedy,
  /// a model that ended early (output limit or safety stop), or a run
  /// stopped with some text found.
  List<Widget> _warnings(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final entry = widget.entry;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: context.appSecondaryText,
    );
    final warnings = [
      // Worded now, in the language shown (XC-69.5).
      if (entry.phase == OcrPhase.error) ocrErrorText(l10n, entry),
      ?ocrFinishText(l10n, entry),
      if (entry.phase == OcrPhase.stopped && entry.hasText) l10n.ocrStopped,
    ];
    // Its remedy's buttons are listed, so Scroll to bottom keeps clear of
    // them (XC-69.7 A).
    final notice = switch (entry.modelReadiness) {
      final readiness? when readiness.remedy != ModelRemedy.none =>
        TranslateCardControl(
          child: OcrReadinessNotice(
            // A download started from it shows its progress here.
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
        ),
      _ => null,
    };
    return [
      for (final warning in warnings)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Text(
            warning,
            textAlign: TextAlign.center,
            style: warning == l10n.ocrStopped
                ? muted
                : TextStyle(color: theme.colorScheme.error),
          ),
        ),
      ?notice,
    ];
  }

  /// Under the picture when it was read and has no text: that it has
  /// none, with a vision model to try; or that it was stopped first.
  Widget? _outcome(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final entry = widget.entry;
    if (entry.hasText) return null;
    final muted = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: context.appSecondaryText);
    final List<Widget> children;
    if (entry.phase == OcrPhase.stopped) {
      children = [Text(l10n.ocrStopped, style: muted)];
    } else if (entry.phase == OcrPhase.done && entry.finishReason == null) {
      children = [
        Text(l10n.ocrErrorNoText, textAlign: TextAlign.center, style: muted),
        // Listed, so Scroll to bottom keeps clear of it (XC-69.7 A).
        if (widget.visionModel case final vision?)
          TranslateCardControl(
            child: TextButton(
              key: const ValueKey('ocr-try-vision'),
              onPressed: widget.onTryVision,
              child: Text(l10n.ocrTryWithModel(vision)),
            ),
          ),
      ];
    } else {
      return null;
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// Bytes in hand as an image whose cache key is an object of its own, never
/// the bytes: a cache entry then holds the decoded picture alone, which the
/// image cache's budget counts, not a whole copy of the file it does not
/// (CHAT-52).
class _HeldBytes extends ImageProvider<Object> {
  _HeldBytes(this.bytes);

  final Uint8List bytes;
  final _key = Object();

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(_key);

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _decode(decode),
        scale: 1,
        debugLabel: 'OCR card picture',
      );

  Future<ui.Codec> _decode(ImageDecoderCallback decode) async =>
      decode(await ui.ImmutableBuffer.fromUint8List(bytes));
}
