import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../domain/image/image.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/save_image_action.dart';
import '../../ui/widgets/top_bar.dart';
import '../translate/translate_missing_image_notice.dart';
import 'draw_controller.dart';

/// Full-screen viewer for an attempt's generated candidates. Opens at the
/// tapped [initialIndex] and lets the user swipe / arrow left-right through all
/// candidates without closing. Save / use-as-reference act on the current one.
/// It follows its card by id, so pictures arriving while it is open (a model
/// without native batches brings them one by one) show here too: the counter
/// and Next appear, the picture shown staying in place (owner, 2026-11-27,
/// DRAW-44.1 A).
class DrawLightbox extends ConsumerStatefulWidget {
  const DrawLightbox({
    super.key,
    required this.attempt,
    required this.initialIndex,
  });

  final DrawAttempt attempt;
  final int initialIndex;

  @override
  ConsumerState<DrawLightbox> createState() => _DrawLightboxState();
}

class _DrawLightboxState extends ConsumerState<DrawLightbox> {
  late final PageController _pageController;
  late int _index;

  // Cache the bytes future per candidate so swiping/nav rebuilds don't re-fetch
  // and flash the image in and out.
  final Map<String, Future<Uint8List?>> _bytesCache = {};

  /// The card's pictures as last built: as Draw holds the card now, or as it
  /// was opened if the card is gone.
  late List<DrawCandidate> _candidates = widget.attempt.candidates;

  /// The picture shown, which stays shown as the card's pictures change.
  String? _shownId;

  /// Takes the card's pictures as Draw holds them now, keeping the picture
  /// shown in view.
  void _follow(List<DrawCandidate> candidates) {
    if (identical(candidates, _candidates)) return;
    _candidates = candidates;
    final at = candidates.indexWhere((c) => c.fileId == _shownId);
    final index = at >= 0 ? at : _index.clamp(0, candidates.length - 1);
    _shownId = candidates[index].fileId;
    if (index == _index) return;
    _index = index;
    // Its page moved: the PageView shows it again from the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pageController.hasClients) {
        _pageController.jumpToPage(_index);
      }
    });
  }

  Future<Uint8List?> _bytesFor(DrawCandidate c) => _bytesCache.putIfAbsent(
    c.fileId,
    () => ref.read(attachmentStoreProvider).bytesOf(c.fileId),
  );

  /// The pictures shown as no longer available (their file gone, or bytes
  /// that don't decode): Save and Use as reference, which need the picture,
  /// are off for them, as on the grid's tile (DRAW-40).
  final Set<String> _missing = {};

  /// [pane] for [fileId], marked missing after this frame.
  Widget _missingPane(String fileId) {
    if (!_missing.contains(fileId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _missing.add(fileId));
      });
    }
    return const TranslateMissingImagePane();
  }

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, _candidates.length - 1);
    _shownId = _candidates[_index].fileId;
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  DrawCandidate get _current => _candidates[_index];

  void _goTo(int i) {
    if (i < 0 || i >= _candidates.length) return;
    _pageController.animateToPage(
      i,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  Future<void> _saveToDevice() async {
    final store = ref.read(attachmentStoreProvider);
    final candidate = _current;
    final bytes = await store.bytesOf(candidate.fileId);
    if (bytes == null || !mounted) return;
    await saveImageBytes(
      context,
      bytes: bytes,
      suggestedName: 'buddy_${candidate.fileId}',
      mimeType: candidate.mime,
    );
  }

  Future<void> _useAsReference() async {
    final store = ref.read(attachmentStoreProvider);
    final candidate = _current;
    final bytes = await store.bytesOf(candidate.fileId);
    if (bytes != null) {
      final added = ref
          .read(drawControllerProvider.notifier)
          .addReference(ReferenceImage(bytes: bytes, mime: candidate.mime));
      if (!mounted) return;
      if (!added) {
        Report.info(
          'draw',
          AppLocalizations.of(context).drawReferenceLimit,
          widgetRef: ref,
          warning: true,
        );
        return;
      }
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final card = ref.watch(
      drawControllerProvider.select(
        (s) => s.attempts.where((a) => a.id == widget.attempt.id).firstOrNull,
      ),
    );
    _follow(
      card == null || card.candidates.isEmpty
          ? widget.attempt.candidates
          : card.candidates,
    );
    final multi = _candidates.length > 1;
    // As in the grid: unresolved capabilities (null) disable the action with
    // its ordinary label; the capability text is for a model taking none.
    final maxReferences = ref
        .watch(drawControllerProvider)
        .capabilities
        ?.maxReferences;
    final missing = _missing.contains(_current.fileId);

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      // Keep chrome on an opaque theme surface, never over the image, so its
      // controls stay readable regardless of the artwork's colours.
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        leadingWidth: topBarLeadingWidth(1),
        leading: TopBarCluster.leading(
          children: [
            TopBarIconButton(
              icon: const Icon(AppIcons.close),
              tooltip: l10n.actionClose,
              color: Theme.of(context).colorScheme.onSurface,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        title: multi
            ? Text(
                '${_index + 1} / ${_candidates.length}',
                style: TextStyle(
                  fontSize: AppTypography.scaled(context, 1.1),
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              )
            : null,
        actions: [
          TopBarCluster.actions(
            children: [
              TopBarIconButton(
                icon: const Icon(AppIcons.addReference),
                tooltip: maxReferences == 0
                    ? l10n.drawReferenceUnsupported
                    : l10n.drawUseAsReference,
                color: Theme.of(context).colorScheme.onSurface,
                onPressed: (maxReferences ?? 0) > 0 && !missing
                    ? _useAsReference
                    : null,
              ),
              // Save is the LAST action in every viewer — it is the one action they
              // all share, so a fixed slot means it never moves as the surrounding
              // actions differ from screen to screen.
              TopBarIconButton(
                icon: const Icon(AppIcons.download),
                tooltip: l10n.drawSaveToDevice,
                color: Theme.of(context).colorScheme.onSurface,
                onPressed: missing ? null : _saveToDevice,
              ),
            ],
          ),
        ],
      ),
      // The picture and its arrows clear of a side system bar or cutout, as
      // the top bar, so Next ends 16 px before it and the picture centres under
      // the counter; beside the side rail the rail keeps its side (XC-46.1).
      body: SafeArea(
        top: false,
        bottom: false,
        child: Stack(
          alignment: Alignment.center,
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: _candidates.length,
              onPageChanged: (i) => setState(() {
                _index = i;
                _shownId = _candidates[i].fileId;
              }),
              itemBuilder: (context, i) {
                final c = _candidates[i];
                return Center(
                  child: InteractiveViewer(
                    child: FutureBuilder<Uint8List?>(
                      future: _bytesFor(c),
                      builder: (context, snap) {
                        final bytes = snap.data;
                        if (bytes != null) {
                          return Image.memory(
                            bytes,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => _missingPane(c.fileId),
                          );
                        }
                        // Read and not there: its file is gone.
                        if (snap.connectionState == ConnectionState.done) {
                          return _missingPane(c.fileId);
                        }
                        return const CircularProgressIndicator();
                      },
                    ),
                  ),
                );
              },
            ),
            // Left / right navigation affordances (desktop / large screens).
            if (multi) ...[
              Positioned(
                left: 16,
                child: _NavArrow(
                  icon: AppIcons.navPrev,
                  label: l10n.actionPrevious,
                  enabled: _index > 0,
                  onTap: () => _goTo(_index - 1),
                ),
              ),
              Positioned(
                right: 16,
                child: _NavArrow(
                  icon: AppIcons.navNext,
                  label: l10n.actionNext,
                  enabled: _index < _candidates.length - 1,
                  onTap: () => _goTo(_index + 1),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NavArrow extends StatelessWidget {
  const _NavArrow({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          // The tooltip names the button; a Semantics label around it would
          // be a second stop for a screen reader (REG-249.4).
          child: IconButton(
            tooltip: label,
            onPressed: onTap,
            padding: const EdgeInsets.all(12),
            icon: Icon(
              icon,
              color: Theme.of(context).colorScheme.onSurface,
              size: 32,
            ),
          ),
        ),
      ),
    );
  }
}
