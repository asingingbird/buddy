import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' show kLocalTagId;
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/notification/report.dart';
import '../../services/ocr/ocr_service.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/clipboard_image.dart';
import '../../ui/file_picking.dart' show deletePhotoCopies;
import '../../ui/image_picking.dart';
import '../../ui/lost_photos.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/file_drop_target.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/image_pick_error.dart';
import '../../ui/widgets/image_picker_buttons.dart';
import '../../ui/widgets/picture_paste.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/working_card_follow.dart';
import '../models/model_picker_sheet.dart';
import '../models/ocr_readiness.dart';
import '../models/ocr_readiness_notice.dart';
import '../providers/providers_controller.dart';
import '../tools/tool_hub_return.dart';
import '../translate/card_list_scroll_arrow.dart';
import '../translate/translate_card_bars.dart';
import '../translate/translate_scroll.dart' show settleAtBottom;
import 'ocr_history_card.dart';
import 'ocr_line_overlay.dart';
import 'ocr_screen_controller.dart';
import 'ocr_settings.dart';

const _onDeviceModelRef = 'on-device:pp-ocrv6';

/// Standalone OCR tool: pick a photo, extract its text (on-device or via a
/// vision model — chosen inline here), view the image full-screen, and read
/// aloud or copy the extracted text.
class OcrScreen extends ConsumerStatefulWidget {
  const OcrScreen({super.key});

  @override
  ConsumerState<OcrScreen> createState() => _OcrScreenState();
}

class _OcrScreenState extends ConsumerState<OcrScreen> {
  bool get _isMobile =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_follow.scrolled);
    _scroll.addListener(_scrolled);
    // A photo the camera or photo picker handed back after Android ended
    // Buddy is read as a picked one is (owner, 2026-11-30, PLAT-41 A).
    listenForLostPhotos(
      ref,
      tool: LostPhotoTool.ocr,
      mounted: () => mounted,
      use: (photos) async =>
          _useImage(await readPickedImage(photos.files.first)),
    );
    Future.microtask(() async {
      await ref.read(ocrEngineProvider.notifier).ready;
      if (mounted && ref.read(ocrEngineProvider) == OcrEngineKind.local) {
        unawaited(ref.read(ocrServiceProvider).prewarm());
      }
    });
  }

  Future<void> _capture(ImageSource source) async {
    try {
      final x = await pickingPhotosFor(
        ref.read(settingsRepoProvider),
        () => const LostPhotoPlace(LostPhotoTool.ocr),
        () => ImagePicker().pickImage(source: source, maxWidth: 4096),
      );
      if (x == null) return;
      // image_picker's copy goes once read (DATA-64 line 6).
      final bytes = await x.readAsBytes().whenComplete(
        () => deletePhotoCopies([x]),
      );
      // As every new picture does, it clears Search (TR-41).
      await _useImage(
        PickedImage(bytes: bytes, mime: x.mimeType ?? mimeForFileName(x.name)),
      );
    } catch (error, stack) {
      if (mounted) _pickerError(error, stack);
    }
  }

  Future<void> _pickFile() async {
    try {
      // The photo album on phones, the file system on desktop — see pickImages.
      final picked = await pickImages(
        AppLocalizations.of(context),
        settings: ref.read(settingsRepoProvider),
        multiple: false,
      );
      if (!mounted || picked.isEmpty) return;
      await _useImage(picked.first);
    } catch (error, stack) {
      if (mounted) _pickerError(error, stack);
    }
  }

  Future<void> _imageSource({bool camera = false}) async {
    if (ref.read(ocrEngineProvider) == OcrEngineKind.local &&
        !await ensureOcrReady(
          context,
          ref,
          unsupportedMessage: ocrUnsupportedOsUseVisionMessage,
        )) {
      return;
    }
    if (!mounted) return;
    if (camera || _isMobile) {
      await _capture(camera ? ImageSource.camera : ImageSource.gallery);
    } else {
      await _pickFile();
    }
  }

  Future<void> _useImage(PickedImage image) async {
    if (!mounted) return;
    // A picture added here is followed as it is read, not held as the
    // list opened on its history (TR-41 line 6 C): its read may end before
    // the list is first built with it.
    _opened = true;
    if (_query.isNotEmpty) setState(_clearSearch);
    await ref
        .read(ocrToolControllerProvider.notifier)
        .recognize(image.bytes, mime: image.mime);
  }

  Future<void> _dropImage(List<XFile> files) async {
    try {
      final image = files.isEmpty ? null : await readPickedImage(files.first);
      if (image != null) await _useImage(image);
    } catch (error, stack) {
      if (mounted) _pickerError(error, stack);
    }
  }

  void _pickerError(Object error, StackTrace stack) => reportImagePickError(
    context,
    ref,
    'ocr',
    ErrorContext.tool,
    error,
    stack,
  );

  final _scroll = _OpensAtEnd();
  final _search = TextEditingController();

  /// A picture added is followed while it is read (owner, 2026-11-24).
  late final _follow = WorkingCardFollow(
    controller: _scroll,
    isWorking: (id) =>
        ref.read(ocrToolControllerProvider).entry(id)?.phase ==
        OcrPhase.working,
  );
  bool _searchOpen = false;
  String _query = '';

  /// Whether the list has opened on its cards: on its newest card, held in
  /// view from its top bar when taller than the list (TR-41 line 6 C).
  bool _opened = false;

  /// Translate's Scroll to bottom, over the cards (owner, 2026-11-24,
  /// XC-69.7 A).
  final _arrow = CardListArrowFeed();

  /// The cards' controls, which the arrow keeps clear of.
  final _cardControls = TranslateCardControls();

  /// Each listed card's widget as last made, with what it was made from:
  /// its entry (the controller keeps an unchanged entry as the same object)
  /// and the vision model a card with no text offers. A card whose inputs
  /// are the same is handed back as the same widget, which Flutter doesn't
  /// build again: a word a vision model streams into one card builds that
  /// card alone, not every card and its line overlay (TR-49 line 2), as
  /// Translate's list does (TR-47 line 9).
  final _builtCards = <String, ({(OcrEntry, String?) inputs, Widget card})>{};

  /// Scroll to bottom keeps the list at its end while the cards there
  /// settle, until the user scrolls away ([_scrolled]); its own scrolls
  /// under way are counted, told apart from the user's.
  bool _holdingBottom = false;
  int _ownScrolls = 0;

  /// Scroll to bottom, pressed: back to the newest card and the add card,
  /// as Translate's goes back to its blank card.
  void _scrollToBottom() {
    _holdingBottom = true;
    unawaited(
      settleAtBottom(
        _scroll,
        keepFollowing: () => mounted && _holdingBottom,
        moving: (moving) => _ownScrolls += moving ? 1 : -1,
      ),
    );
  }

  /// The list scrolled: the arrow shows away from the bottom, and a scroll
  /// of the user's that leaves it ends Scroll to bottom's hold there.
  void _scrolled() {
    final away = _arrow.update(_scroll);
    if (away &&
        (_ownScrolls == 0 ||
            _scroll.position.userScrollDirection != ScrollDirection.idle)) {
      _holdingBottom = false;
    }
  }

  @override
  void dispose() {
    _arrow.dispose();
    _follow.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _toggleSearch() => setState(() {
    _searchOpen = !_searchOpen;
    if (!_searchOpen) _clearSearch();
    // Search shows other cards: the newest one is no longer held.
    if (_follow.holding != null) _follow.stop();
  });

  void _clearSearch() {
    _search.clear();
    _query = '';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final st = ref.watch(ocrToolControllerProvider);
    // Screen readers hear when the picture has been read (review
    // 2026-11-23: nothing said so, under an unlabelled spinner), and when
    // its read failed, the card's red sentence (owner, 2026-11-25, TR-44.7
    // A); a vision read that ended early, at the safety filter or the
    // output limit, the red sentence the card shows, after the lines it
    // found (owner, 2026-11-27, TR-47.3 A: it was "No text found").
    ref.listen(ocrToolControllerProvider, (previous, next) {
      for (final entry in next.entries) {
        if (previous?.entry(entry.id)?.phase != OcrPhase.working) continue;
        if (entry.phase == OcrPhase.error) {
          _announce(ocrErrorText(l10n, entry));
          continue;
        }
        if (entry.phase != OcrPhase.done) continue;
        final lines = entry.blocks.fold(0, (n, b) => n + b.length);
        _announce(switch ((lines, ocrFinishText(l10n, entry))) {
          (0, null) => l10n.ocrErrorNoText,
          (0, final early?) => early,
          (_, null) => l10n.ocrFoundLines(lines),
          (_, final early?) => l10n.ocrFoundLinesThen(
            l10n.ocrFoundLines(lines),
            early,
          ),
        });
      }
      // A card just added and being read, not the history read at launch:
      // the list goes to it and stays on it while it is read, until the
      // user scrolls (owner, 2026-11-24).
      if (next.latest case final latest?
          when latest.phase == OcrPhase.working &&
              previous?.entry(latest.id) == null) {
        _dropSelection();
        _follow.start(latest.id);
      } else {
        // The card held as the list opened, deleted: nothing to hold.
        if (_follow.holding case final held? when next.entry(held) == null) {
          _follow.stop();
        }
        _follow.update();
      }
      // Search ends with the last card.
      if (next.entries.isEmpty && _searchOpen) {
        setState(() {
          _searchOpen = false;
          _clearSearch();
        });
      }
    });

    final back = toolBackLeading(context);
    final engine = ref.watch(ocrEngineProvider);
    final visionRef = ref.watch(ocrVisionModelProvider);
    // One picker selects both on-device OCR and vision models.
    final isVision = engine == OcrEngineKind.vision;
    final modelLabel = isVision
        ? (_modelName(ref, visionRef) ?? l10n.modelSelect)
        : 'PP-OCRv6';
    final history = st.entries.isNotEmpty;
    // The list opens on its newest card, from its top bar when it is
    // taller than the list, as right after a pick: on every open, and when
    // the history read at launch comes in (TR-41 line 6 C). A card still
    // being read as the tool opens again is held too, so its Stop shows,
    // and its bar once the read ends; a picture added here is followed
    // instead ([_useImage]).
    if (st.latest case final latest? when !_opened) {
      _opened = true;
      _follow.hold(latest.id);
    }
    final screen = Scaffold(
      appBar: AppBar(
        leading: back,
        leadingWidth: back != null ? topBarLeadingWidth(1) : null,
        toolbarHeight: toolModelToolbarHeight(
          ref.watch(uiTextSizeProvider),
          MediaQuery.textScalerOf(context),
        ),
        centerTitle: true,
        title: ToolModelTitle(
          textScaler: MediaQuery.textScalerOf(context),
          leadingWidth: back != null ? topBarLeadingWidth(1) : 0,
          // Search.
          trailingWidth: history ? topBarLeadingWidth(1) : 0,
          label: modelLabel,
          whole: isVision && _modelName(ref, visionRef) == null,
          onTap: () => _pickModel(context, ref),
        ),
        actions: [
          // Search through the pictures' text (owner, 2026-11-23).
          if (history)
            TopBarCluster.actions(
              children: [
                HistorySearchToggle(
                  open: _searchOpen,
                  enabled: true,
                  onPressed: _toggleSearch,
                ),
              ],
            ),
        ],
      ),
      body: SafeArea(child: history ? _history(context, st) : _picker(context)),
    );
    // A picture on the clipboard is pasted as a dropped one is read (owner,
    // 2026-11-23); a text field focused keeps its own paste.
    return PicturePaste.region(
      onPictures: _paste,
      onNoPicture: () => Report.info(
        'ocr',
        AppLocalizations.of(context).clipboardNoPicture,
        context: context,
        warning: true,
      ),
      child: screen,
    );
  }

  /// The pasted [pictures], read as dropped ones are: the first, with its
  /// errors reported as a drop's, so a copied file Buddy may not read says
  /// so (device check 996, 2026-11-28).
  Future<void> _paste(List<XFile> pictures) async {
    if (ref.read(ocrEngineProvider) == OcrEngineKind.local &&
        !await ensureOcrReady(
          context,
          ref,
          unsupportedMessage: ocrUnsupportedOsUseVisionMessage,
        )) {
      return;
    }
    if (!mounted) return;
    await _dropImage(pictures);
  }

  /// A selection on a card's picture goes as another picture comes in: the
  /// cards move up for it, and a phone's handles, drawn over the list,
  /// would ride up with them past its top.
  void _dropSelection() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.findAncestorWidgetOfExactType<OcrLineOverlay>() !=
        null) {
      focus!.unfocus();
    }
  }

  void _announce(String words) {
    SemanticsService.sendAnnouncement(
      View.of(context),
      words,
      Directionality.of(context),
    ).catchError((Object exception, StackTrace stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: exception,
          stack: stack,
          library: 'buddy',
          context: ErrorDescription('while announcing an OCR result'),
        ),
      );
    });
  }

  String? _modelName(WidgetRef ref, String? modelRef) {
    if (modelRef == null || modelRef.isEmpty) return null;
    final data = ref.watch(providersControllerProvider).asData?.value;
    if (data == null) return null;
    final slash = modelRef.indexOf('/');
    if (slash < 0) return null;
    final pid = modelRef.substring(0, slash),
        mid = modelRef.substring(slash + 1);
    for (final p in data.providers) {
      if (p.id != pid) continue;
      for (final m in data.modelsFor(p.id)) {
        if (m.id == mid) return m.displayName;
      }
    }
    return null;
  }

  void _pickModel(BuildContext context, WidgetRef ref) {
    final currentRef = ref.read(ocrEngineProvider) == OcrEngineKind.local
        ? _onDeviceModelRef
        : ref.read(ocrVisionModelProvider) ?? '';
    final l10n = AppLocalizations.of(context);
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: l10n.ocrPickModel,
        currentRef: currentRef,
        fixedOptions: [
          ModelPickerOption(
            value: _onDeviceModelRef,
            label: 'PP-OCRv6',
            provider: l10n.settingsVoiceOnDevice,
            tagIds: const [kLocalTagId],
          ),
        ],
        // The model chosen reads the next picture: no card is read again,
        // so no request is spent and no reading replaced unasked; a card's
        // Run again (or Try with) reads it with that model (owner,
        // 2026-11-25, TR-44.5 A).
        onSelected: (r) async {
          if (r == currentRef) return;
          if (r == _onDeviceModelRef) {
            await ref.read(ocrEngineProvider.notifier).set(OcrEngineKind.local);
          } else {
            await ref.read(ocrVisionModelProvider.notifier).set(r);
            await ref
                .read(ocrEngineProvider.notifier)
                .set(OcrEngineKind.vision);
          }
        },
        // Vision-INPUT models only.
        modelFilter: (m) => isChatModel(m) && m.caps.vision,
      ),
    );
  }

  Widget _picker(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final local = ref.watch(ocrEngineProvider) == OcrEngineKind.local;
    // Vision needs no local model, so its readiness is trivially ready — the
    // notice below then renders nothing and the pickers stay enabled.
    final readiness = local
        ? ocrReadinessOrChecking(ref.watch(ocrReadinessProvider))
        : const ModelReadinessState.ready();
    // Anything but ready blocks picking an image: a busy install has no engine
    // loaded yet, and damaged files would fail mid-recognition.
    final unavailable = !readiness.isReady;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.lg,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(
                0.0,
                constraints.maxHeight - 2 * AppSpacing.lg,
              ),
            ),
            child: Center(
              child: FileDropTarget(
                enabled: !unavailable,
                imagesOnly: true,
                hint: l10n.fileDropImageHint,
                onFiles: _dropImage,
                onError: _pickerError,
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        AppIcons.navOcr,
                        size: 48,
                        color: context.appSecondaryText,
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        l10n.ocrToolPickerGuidance,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: context.appSecondaryText,
                        ),
                      ),
                      if (pastesPictures)
                        Text(
                          l10n.ocrPasteHint(pasteShortcutLabel),
                          key: const ValueKey('ocr-paste-hint'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: context.appSecondaryText),
                        ),
                      const SizedBox(height: AppSpacing.lg),
                      // Every readiness state — missing, downloading (with an honest
                      // percentage only while bytes move), verifying, extracting,
                      // installing, damaged, unsupported — plus its typed remedy, in one
                      // place shared with Image Translate.
                      OcrReadinessNotice(
                        state: readiness,
                        unsupportedMessage: ocrUnsupportedOsUseVisionMessage(
                          l10n,
                        ),
                      ),
                      if (_isMobile) ...[
                        TakePhotoButton(
                          onPressed:
                              unavailable &&
                                  readiness.readiness != ModelReadiness.checking
                              ? null
                              : () => _imageSource(camera: true),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                      ChooseImageButton(
                        onPressed:
                            unavailable &&
                                readiness.readiness != ModelReadiness.checking
                            ? null
                            : _imageSource,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Card [entry] in the list, with its follow target and the gap under
  /// it: the widget made last time while its entry and [vision] are the
  /// same ([_builtCards]).
  Widget _card(OcrEntry entry, String? vision) {
    final inputs = (entry, vision);
    if (_builtCards[entry.id] case final built? when built.inputs == inputs) {
      return built.card;
    }
    final card = Padding(
      key: ValueKey(entry.id),
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: _follow.target(
        entry.id,
        OcrHistoryCard(
          entry: entry,
          visionModel: vision,
          // That picture alone: later ones stay on the device (TR-41 line 5
          // A).
          onTryVision: () => ref
              .read(ocrToolControllerProvider.notifier)
              .rerun(entry.id, engine: OcrEngineKind.vision),
        ),
      ),
    );
    _builtCards[entry.id] = (inputs: inputs, card: card);
    return card;
  }

  /// The pictures read, oldest at the top and the newest at the bottom
  /// above the card that adds another, as Translate lists its cards (owner,
  /// 2026-11-23); Search above the list.
  Widget _history(BuildContext context, OcrToolState st) {
    final l10n = AppLocalizations.of(context);
    // A card being read is listed whatever the query, with its scan and its
    // Stop: its text is empty until the read ends, and leaves the list then
    // if it doesn't match (owner, 2026-11-25, TR-44.6 A). A card matches
    // when every word typed is in its text, in any order (XC-73.6 A).
    final filter = ListSearch(_query);
    final shown = [
      for (final entry in st.entries)
        if (filter.isEmpty ||
            entry.phase == OcrPhase.working ||
            filter.matches([entry.text]))
          entry,
    ];
    // On-device OCR found nothing: the vision model the user set may read
    // it (review 2026-11-23).
    final vision = ref.watch(ocrEngineProvider) == OcrEngineKind.local
        ? _modelName(ref, ref.watch(ocrVisionModelProvider))
        : null;
    // A card no longer listed is made afresh when it is again.
    final listedIds = {for (final entry in st.entries) entry.id};
    _builtCards.removeWhere((id, _) => !listedIds.contains(id));
    final controls = [
      if (_searchOpen) ...[
        HistorySearchField(
          key: const ValueKey('ocr-search'),
          controller: _search,
          autofocus: true,
          onClose: _toggleSearch,
          onChanged: (text) =>
              setState(() => _query = text.trim().toLowerCase()),
        ),
        if (_query.isNotEmpty && shown.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Center(
              child: Text(
                l10n.historyNoMatches,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.appSecondaryText,
                ),
              ),
            ),
          ),
      ],
    ];
    final search = controls.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: controls,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Search is a layer between the top bar and the cards, 8 px under
        // the bar and 16 px above the first card (the layer rule, DESIGN.md
        // §4): pinned above the cards where there is room; on a short
        // window (a phone on its side) it scrolls with them, so the cards
        // keep the height and the page scrolls as one (TR-27.4). An input
        // method's window never moves it.
        if (View.of(context).viewInsets.bottom == 0) {
          _searchPinnable =
              constraints.maxHeight >= HistorySearchField.pinnedMinHeight;
        }
        final pinned = search != null && _searchPinnable;
        final listed = search != null && !pinned;
        final lead = listed ? 1 : 0;
        // A card keeps its state when another is added or Search hides one;
        // so does the add card under them.
        int? indexOf(Key key) {
          if (key == _addCardKey) return lead + shown.length;
          if (key is! ValueKey<String>) return null;
          final i = shown.indexWhere((entry) => entry.id == key.value);
          return i < 0 ? null : lead + i;
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?(pinned
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      AppSpacing.sm,
                      AppSpacing.md,
                      0,
                    ),
                    child: search,
                  )
                : null),
            Expanded(
              // Oldest at the top, the newest at the bottom above the add
              // card, so a short list sits under the top bar (the layer
              // rule, R5). The list opens on its end ([_OpensAtEnd]); a
              // card followed while it is read is kept in view as it
              // changes size.
              child: Stack(
                children: [
                  NotificationListener<Notification>(
                    onNotification: (notification) {
                      if (notification is ScrollMetricsNotification) {
                        _follow.update();
                      }
                      return _arrow.onNotification(notification, _scroll);
                    },
                    child: TranslateCardControlScope(
                      controls: _cardControls,
                      child: ListView.custom(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          listed ? AppSpacing.sm : AppSpacing.md,
                          AppSpacing.md,
                          AppSpacing.md,
                        ),
                        childrenDelegate: SliverChildBuilderDelegate(
                          (context, index) {
                            if (index < lead) {
                              return Padding(
                                padding: const EdgeInsets.only(
                                  bottom: AppSpacing.md,
                                ),
                                child: search,
                              );
                            }
                            if (index - lead == shown.length) {
                              return _addCard(context);
                            }
                            return _card(shown[index - lead], vision);
                          },
                          childCount: lead + shown.length + 1,
                          findChildIndexCallback: indexOf,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: AppSpacing.md,
                    left: AppSpacing.md,
                    right: AppSpacing.md,
                    child: CardListScrollToBottom(
                      show: _arrow.show,
                      moving: _arrow.moving,
                      listChanges: _arrow.changes,
                      offset: () =>
                          _scroll.hasClients ? _scroll.position.pixels : null,
                      controls: _cardControls,
                      onPressed: _scrollToBottom,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Whether the list is tall enough for Search to stay above the cards,
  /// as last measured without an input method's window up.
  bool _searchPinnable = true;

  static const _addCardKey = ValueKey('ocr-add-card');

  /// The card at the bottom of the list that adds a picture: Choose image
  /// (and Take photo on a phone), a drop, or a paste.
  Widget _addCard(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final local = ref.watch(ocrEngineProvider) == OcrEngineKind.local;
    final readiness = local
        ? ocrReadinessOrChecking(ref.watch(ocrReadinessProvider))
        : const ModelReadinessState.ready();
    final unavailable = !readiness.isReady;
    final blocked =
        unavailable && readiness.readiness != ModelReadiness.checking;
    return Container(
      key: _addCardKey,
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: FileDropTarget(
        enabled: !unavailable,
        imagesOnly: true,
        hint: l10n.fileDropImageHint,
        onFiles: _dropImage,
        onError: _pickerError,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          // The card's width, so its buttons and hint centre in it.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            // Its buttons are listed, so Scroll to bottom keeps clear of
            // them (XC-69.7 A).
            children: [
              TranslateCardControl(
                // On the card's grey, as an OCR card's notice (XC-73.3 A).
                child: OcrReadinessNotice(
                  state: readiness,
                  unsupportedMessage: ocrUnsupportedOsUseVisionMessage(l10n),
                  onCard: true,
                ),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  if (_isMobile)
                    TranslateCardControl(
                      child: TakePhotoButton(
                        onPressed: blocked
                            ? null
                            : () => _imageSource(camera: true),
                      ),
                    ),
                  TranslateCardControl(
                    child: ChooseImageButton(
                      onPressed: blocked ? null : _imageSource,
                    ),
                  ),
                ],
              ),
              if (pastesPictures)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: Text(
                    l10n.ocrPasteHint(pasteShortcutLabel),
                    key: const ValueKey('ocr-paste-hint'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: context.appSecondaryText,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The OCR tool's list controller: the list opens on its end, the newest
/// card and the add card, in the frame it is first laid out, before that
/// frame is painted, rather than at its top and then scrolled (TR-41 line
/// 6 C). Its newest card is then held in view ([WorkingCardFollow.hold]).
class _OpensAtEnd extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _OpensAtEndPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    keepScrollOffset: keepScrollOffset,
    debugLabel: debugLabel,
  );
}

class _OpensAtEndPosition extends ScrollPositionWithSingleContext {
  _OpensAtEndPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.keepScrollOffset,
    super.debugLabel,
  }) : _opening = oldPosition == null;

  /// Set until the end of the first frame the list is laid out in. A
  /// position taking over from another (new scroll physics) keeps its place.
  bool _opening;

  /// The moves to the end in that frame: the end of a list whose last cards
  /// have not been laid out yet is an estimate, made exact once they are.
  int _moves = 0;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_opening) {
      if (_moves == 0) {
        SchedulerBinding.instance.addPostFrameCallback((_) => _opening = false);
      }
      if (_moves < 4 && (pixels - maxScrollExtent).abs() > 0.5) {
        _moves++;
        correctPixels(maxScrollExtent);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
