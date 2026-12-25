import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/activity_registry.dart';
import '../../core/list_search.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/saved_words_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../services/dictionary/dictionary_cache.dart';
import '../../services/dictionary/pronunciation_clip_player.dart';
import '../../services/dictionary/youdao_dictionary_service.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/llm/llm_service_provider.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/relative_time.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/sources_section.dart';
import '../../ui/widgets/top_bar.dart';
import '../chat/chat_copy_text.dart';
import '../report/content_report.dart';
import '../settings/widgets/settings_section.dart';
import 'dictionary_controller.dart';
import 'dictionary_entry.dart';
import 'dictionary_request_owner.dart';
import 'dictionary_screen.dart';
import 'saved_word_removals.dart';
import 'widgets/youdao_result_card.dart';

/// The starred dictionary words. Two view modes:
/// - LIST: compact rows; tapping opens the word's detail page (Back returns
///   here to the list).
/// - CARD: a swipeable deck — each word is a poker-style card showing the full
///   lookup content, navigated by swipe or the prev/next buttons.
class SavedWordsScreen extends ConsumerStatefulWidget {
  const SavedWordsScreen({super.key});

  @override
  ConsumerState<SavedWordsScreen> createState() => _SavedWordsScreenState();
}

class _SavedWordsScreenState extends ConsumerState<SavedWordsScreen> {
  /// Persisted preference: remember the list vs card view choice.
  static const _kCardViewPref = 'dictionary.savedWords.cardView';

  late Future<List<SavedWord>> _future;
  bool _cardView = false;
  final _operations = DictionaryRequestOwner(cancel: (token) => token.cancel());
  final _search = TextEditingController();
  String _query = '';
  final _settling = <(String, String)>{};

  /// Whether the search field shows: opened from the top bar's Search, as
  /// Translate's, Scribe's and the OCR tool's (owner, 2026-12-01: "in
  /// lookup->saved words, let's also add a search button in the top bar,
  /// next to the view switch, only show the search box when user clicked
  /// the search button, like what's in chat"); closing it clears it.
  bool _searchOpen = false;

  void _toggleSearch() => setState(() {
    _searchOpen = !_searchOpen;
    if (!_searchOpen) {
      _search.clear();
      _query = '';
      _fieldScroll.off.value = 0;
    }
  });

  /// The search field and what is under it keep their state when a short
  /// window moves them into or out of the page that scrolls as one.
  final _fieldKey = GlobalKey();
  final _contentKey = GlobalKey();

  /// In a short window, the cards' scroll views move the search field first.
  final _fieldScroll = _FieldFirstScrollController();

  /// The least card that shows a saved word's headword with its star, its
  /// pronunciation and its first meaning, at the default text: the first
  /// meaning ends 207 px into the card under Youdao's UK and US buttons (one
  /// row on a phone on its side; 199 under a pinyin or IPA line), plus the
  /// 16 px its meanings box keeps under a line (TOOLS-38.15).
  static const _cardRoom = 223.0;

  @override
  void initState() {
    super.initState();
    _future = ref.read(savedWordsRepoProvider).all();
    // Restore the remembered view mode.
    ref.read(settingsRepoProvider).getBool(_kCardViewPref).then((v) {
      if (v != null && mounted) setState(() => _cardView = v);
    });
  }

  @override
  void dispose() {
    _operations.cancelAll();
    _search.dispose();
    _fieldScroll.dispose();
    super.dispose();
  }

  Future<void> _reload(Set<(String, String)> settled) async {
    _settling.addAll(settled);
    // A word kept while its removal is written reads back once the write lands.
    final removals = ref.read(savedWordRemovalsProvider.notifier);
    await Future.wait([
      for (final (word, direction) in settled)
        removals.written(word, direction),
    ]);
    if (!mounted) return;
    final words = await ref.read(savedWordsRepoProvider).all();
    if (!mounted) return;
    setState(() {
      _settling.removeAll(settled);
      _future = Future.value(words);
      // Nothing left to search: Search goes with the top bar's buttons.
      if (words.isEmpty && _searchOpen) {
        _searchOpen = false;
        _search.clear();
        _query = '';
      }
    });
  }

  String _rel(BuildContext context, DateTime at) =>
      formatRelativeTime(AppLocalizations.of(context), at);

  @override
  Widget build(BuildContext context) {
    final pending = ref.watch(savedWordRemovalsProvider);
    ref.listen(savedWordRemovalsProvider, (previous, next) {
      final settled = (previous ?? {}).difference(next);
      if (settled.isNotEmpty) _reload(settled);
    });
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context).dictionarySavedWordsTitle),
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        actions: [
          FutureBuilder<List<SavedWord>>(
            future: _future,
            builder: (context, snap) {
              if ((snap.data?.isEmpty ?? true)) return const SizedBox.shrink();
              return TopBarCluster.actions(
                children: [
                  // Search, before the view switch, as Chat's before its
                  // other buttons (owner, 2026-12-01).
                  HistorySearchToggle(
                    open: _searchOpen,
                    enabled: true,
                    onPressed: _toggleSearch,
                  ),
                  // List / card view toggle.
                  TopBarIconButton(
                    tooltip: _cardView
                        ? AppLocalizations.of(context).dictionaryListView
                        : AppLocalizations.of(context).dictionaryCardView,
                    icon: Icon(
                      _cardView ? AppIcons.viewList : AppIcons.viewCards,
                    ),
                    onPressed: () {
                      final next = !_cardView;
                      setState(() => _cardView = next);
                      ref
                          .read(settingsRepoProvider)
                          .setBool(_kCardViewPref, next);
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
      // Clear of a side system bar or cutout, as the top bar, in list and
      // card view (XC-53).
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            final fieldHeight = HistorySearchField.heightOf(context);
            final open = _searchOpen;
            // Card view leaves its card less than [_cardRoom] (owner,
            // 2026-11-12, TOOLS-38.15, recommended option): under the open
            // field with its 8 px above and 16 below, or 16 px under the top
            // bar while Search is closed.
            final short =
                _cardView &&
                _CardDeck.cardHeight(
                      context,
                      height -
                          (open
                              ? fieldHeight + AppSpacing.sm + AppSpacing.md
                              : AppSpacing.md),
                    ) <
                    _cardRoom;
            // 8 px under the top bar and 16 above the first word or card
            // (the layer rule, DESIGN.md §4); a compact deck's card keeps
            // its own 8 above it, so there the field keeps 8 (TOOLS-38.15).
            final below = short ? AppSpacing.sm : AppSpacing.md;
            final fieldExtent = fieldHeight + AppSpacing.sm + below;
            // With Search closed the first word or card stands 16 px under
            // the top bar (a compact deck's card its own 8).
            final top = open ? 0.0 : AppSpacing.md;
            final field = Padding(
              key: _fieldKey,
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                below,
              ),
              child: HistorySearchField(
                controller: _search,
                autofocus: true,
                onClose: _toggleSearch,
                onChanged: (text) =>
                    setState(() => _query = text.trim().toLowerCase()),
              ),
            );
            final content = FutureBuilder<List<SavedWord>>(
              key: _contentKey,
              future: _future,
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                // Every word typed, in any order (XC-73.6 A).
                final filter = ListSearch(_query);
                final words = (snap.data ?? <SavedWord>[])
                    .where(
                      (w) =>
                          !pending.contains((w.word, w.direction)) &&
                          !_settling.contains((w.word, w.direction)) &&
                          filter.matches([w.word]),
                    )
                    .toList();
                if (words.isEmpty) {
                  // No card is left to bring the field back with: it comes
                  // back with its query (REG-248).
                  if (short && _fieldScroll.off.value > 0) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _fieldScroll.off.value = 0;
                    });
                  }
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.xl),
                      child: Text(
                        _query.isEmpty
                            ? AppLocalizations.of(
                                context,
                              ).dictionarySavedEmptyState
                            : AppLocalizations.of(context).historyNoMatches,
                        textAlign: TextAlign.center,
                        style: AppTypography.body(
                          context,
                        ).copyWith(color: context.appSecondaryText),
                      ),
                    ),
                  );
                }
                return _cardView
                    ? _CardDeck(
                        key: ValueKey(_query),
                        words: words,
                        owner: _operations,
                        compact: short,
                        top: top,
                      )
                    : _buildList(context, words, top: top);
              },
            );
            // Where the deck would leave its card too little, as on a phone on
            // its side, the open field scrolls away with it: a swipe up on the
            // card moves the field off first, then scrolls the card, and a
            // swipe down at the card's top brings it back (owner, 2026-11-12,
            // TOOLS-38.15, recommended option). Closed, the compact deck has
            // the page to itself.
            if (short && !open) return content;
            if (short) {
              _fieldScroll.extent = fieldExtent;
              return ValueListenableBuilder<double>(
                valueListenable: _fieldScroll.off,
                builder: (context, off, content) => Column(
                  children: [
                    ClipRect(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        // The part of the field not scrolled off, and no more
                        // than the page where the keyboard leaves it less.
                        heightFactor:
                            min(fieldExtent - min(off, fieldExtent), height) /
                            fieldExtent,
                        child: field,
                      ),
                    ),
                    Expanded(child: content!),
                  ],
                ),
                child: PrimaryScrollController(
                  controller: _fieldScroll,
                  automaticallyInheritForPlatforms: TargetPlatform.values
                      .toSet(),
                  child: Listener(
                    onPointerSignal: _fieldScroll.wheel,
                    child: content,
                  ),
                ),
              );
            }
            return Column(
              children: [
                if (open) field,
                Expanded(child: content),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Opens a saved word's full lookup as a detail page pushed ON TOP of this
  /// list, so Back returns to the saved-words list (not the Tools hub). Reuses
  /// the same card as the swipeable card view.
  void _openDetail(BuildContext context, SavedWord w) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(
            centerTitle: true,
            leading: const TopBarBackButton(),
            leadingWidth: topBarLeadingWidth(1),
            title: Text(w.word),
          ),
          body: SafeArea(
            child: Padding(
              // 16 px under the top bar and on every side, as card view
              // draws the same card (the layer rule, DESIGN.md §4; owner,
              // 2026-11-25, TOOLS-48 line 5 A).
              padding: const EdgeInsets.all(AppSpacing.md),
              child: _WordCard(
                key: ValueKey('${w.direction}/${w.word}'),
                word: w,
                owner: _operations,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The words as the chat's Skills and MCP tools sheets list theirs: rows
  /// stacked in one card on the page's 16 px edges, each with the sheets'
  /// title and grey line under it, and a full-width divider between them
  /// (owner, 2026-12-01: "the list view of saved words should use similiar
  /// UI as the chat config bar skill/mcp servers list"), its text 16 px into
  /// the card, the theme's row inset, as a row with no picture (owner,
  /// 2026-12-01, BD-SAVED-ROW-INSET B); [top] over the card, the 16 px under
  /// the top bar while Search is closed.
  Widget _buildList(
    BuildContext context,
    List<SavedWord> words, {
    required double top,
  }) {
    final theme = Theme.of(context);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.md,
            top,
            AppSpacing.md,
            AppSpacing.md,
          ),
          sliver: SliverStackedRowsCard(
            itemCount: words.length,
            itemBuilder: (context, i) => _row(context, theme, words[i]),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, ThemeData theme, SavedWord w) {
    return ListTile(
      key: ValueKey((w.word, w.direction)),
      // The theme's row inset, 16 px: a word has no picture to stand 8 px
      // in beside, as the sheets' rows have (owner, 2026-12-01,
      // BD-SAVED-ROW-INSET B).
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      title: Text(w.word, style: theme.textTheme.bodyMedium),
      subtitle: Text(
        "${w.direction == 'zh2en' ? AppLocalizations.of(context).dictionaryDirZhToEn : AppLocalizations.of(context).dictionaryDirEnToZh} · ${AppLocalizations.of(context).dictionarySavedAgo(_rel(context, w.savedAt))}",
        style: theme.textTheme.bodySmall?.copyWith(
          color: context.appSecondaryText,
        ),
      ),
      trailing: IconButton(
        icon: Icon(
          AppIcons.starFilled,
          color: Theme.of(context).colorScheme.primary,
        ),
        tooltip: AppLocalizations.of(context).removeNamed(w.word),
        onPressed: () {
          _operations.cancelAll();
          ref
              .read(savedWordRemovalsProvider.notifier)
              .remove(w.word, w.direction);
        },
      ),
      onTap: () => _openDetail(context, w),
    );
  }
}

/// The cards' scroll controller in a short window: a scroll on a card moves
/// Saved words' search field first. A swipe up scrolls the field off, then
/// the card; a swipe down scrolls the card back to its top, then brings the
/// field back (owner, 2026-11-12, TOOLS-38.15, recommended option). A card
/// that fits takes the drag too, for the field only, and a wheel the card
/// can't take moves the field through [wheel] (REG-248).
class _FieldFirstScrollController extends ScrollController {
  /// How far the field is scrolled off, from 0 to [extent].
  final off = ValueNotifier<double>(0);

  /// The field's height with its padding.
  double extent = 0;

  /// Moves the field by what it can take of [delta] (off where positive)
  /// and returns that part.
  double _take(double delta) {
    final hidden = min(off.value, extent);
    final take = delta > 0 ? min(delta, extent - hidden) : max(delta, -hidden);
    if (take != 0) off.value = hidden + take;
    return take;
  }

  /// What is left for [position] of a scroll by [delta] (down its content
  /// where positive) once the field has moved by its part.
  double _rest(ScrollPosition position, double delta) {
    if (delta > 0) return delta - _take(delta);
    // Back up the card first: only what its top leaves brings the field back.
    final card = max(
      delta,
      min(0.0, position.minScrollExtent - position.pixels),
    );
    return delta - _take(delta - card);
  }

  /// A mouse wheel over the cards. The shown card's [Scrollable] takes it
  /// first where its content can move that way; otherwise (a card that
  /// fits, or one at its top) it would go nowhere, and the field moves.
  void wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // Shift turns a mouse wheel sideways, as Scrollable reads it.
    if (event.kind == PointerDeviceKind.mouse &&
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    final delta = event.scrollDelta.dy;
    final hidden = min(off.value, extent);
    if (delta > 0 ? hidden >= extent : delta == 0 || hidden <= 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      _take((event as PointerScrollEvent).scrollDelta.dy);
      event.respond(allowPlatformDefault: false);
    });
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _FieldFirstScrollPosition(
    this,
    // Every card takes a drag, so one that fits still moves the field.
    physics: const AlwaysScrollableScrollPhysics().applyTo(physics),
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );

  @override
  void dispose() {
    off.dispose();
    super.dispose();
  }
}

class _FieldFirstScrollPosition extends ScrollPositionWithSingleContext {
  _FieldFirstScrollPosition(
    this._field, {
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final _FieldFirstScrollController _field;

  /// Whether the card's content scrolls by itself: one that fits doesn't,
  /// and its drag moves the field only.
  bool get _cardScrolls =>
      (physics.parent ?? physics).shouldAcceptUserOffset(this);

  /// A drag: a finger moving up ([delta] < 0) scrolls down the content.
  @override
  void applyUserOffset(double delta) {
    final rest = -_field._rest(this, -delta);
    if (rest != 0 && _cardScrolls) super.applyUserOffset(rest);
  }

  /// A card that fits doesn't fling.
  @override
  void goBallistic(double velocity) {
    if (_cardScrolls) return super.goBallistic(velocity);
    goIdle();
  }

  /// A mouse wheel or trackpad.
  @override
  void pointerScroll(double delta) {
    final rest = _field._rest(this, delta);
    if (rest != 0) super.pointerScroll(rest);
  }
}

/// A swipeable deck of saved words: each page is a poker-style card showing the
/// full lookup content. Navigate by horizontal swipe or the prev/next buttons.
///
/// [compact] in a window too short for the deck's card, where the page
/// scrolls as one with the search field: there the "1 / 3" line folds and
/// the card keeps 8 px above and below, its sides the page's 16 (owner,
/// 2026-11-12, TOOLS-38.15, recommended option).
class _CardDeck extends StatefulWidget {
  const _CardDeck({
    super.key,
    required this.words,
    required this.owner,
    required this.compact,
    this.top = 0,
  });
  final List<SavedWord> words;
  final DictionaryRequestOwner owner;
  final bool compact;

  /// The room over the card where it is not [compact]: the 16 px under the
  /// top bar while Search is closed; none under the open field, which keeps
  /// the card's 16 px above it.
  final double top;

  /// The card a deck [height] tall, under the room above it, leaves where it
  /// is not [compact]: what its 16 px below, the "1 / 3" line and the room
  /// under the line (16 px, or the gesture bar where that is taller) leave.
  static double cardHeight(BuildContext context, double height) {
    final painter = TextPainter(
      text: TextSpan(
        text: '1 / 1',
        style: DefaultTextStyle.of(
          context,
        ).style.merge(AppTypography.micro(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final line = painter.height;
    painter.dispose();
    final bottom = max(AppSpacing.md, MediaQuery.paddingOf(context).bottom);
    return height - AppSpacing.md - line - bottom;
  }

  @override
  State<_CardDeck> createState() => _CardDeckState();
}

class _CardDeckState extends State<_CardDeck> {
  late final PageController _controller;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    // Full-width viewport so neighbouring cards don't peek at the edges; the
    // per-card padding provides the gap from the screen edges.
    _controller = PageController();
  }

  @override
  void didUpdateWidget(covariant _CardDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous =
        oldWidget.words[_index.clamp(0, oldWidget.words.length - 1)];
    final retained = widget.words.indexWhere(
      (w) => w.word == previous.word && w.direction == previous.direction,
    );
    final next = retained >= 0
        ? retained
        : _index.clamp(0, widget.words.length - 1);
    if (next == _index) return;
    _index = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controller.hasClients) _controller.jumpToPage(_index);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static Key _pageKey(SavedWord word) => ValueKey((word.word, word.direction));

  void _goTo(int i) {
    if (i < 0 || i >= widget.words.length) return;
    _controller.animateToPage(
      i,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Beside the side rail the page reaches the window's bottom, so the
    // gesture bar or home indicator is its bottom padding (the narrow
    // layout's bar takes it): the deck ends above it, the bar standing in
    // for the 16 px under "1 / 3" where it is taller. A compact deck's card
    // ends 8 px above it.
    return SafeArea(
      top: false,
      left: false,
      right: false,
      minimum: widget.compact
          ? EdgeInsets.zero
          : const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                PageView.builder(
                  controller: _controller,
                  itemCount: widget.words.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  // Each page is keyed by its word, so an Undo that puts a word
                  // back before the current one moves the later cards with their
                  // loaded content instead of rebuilding them.
                  findChildIndexCallback: (key) {
                    final index = widget.words.indexWhere(
                      (w) => key == _pageKey(w),
                    );
                    return index < 0 ? null : index;
                  },
                  itemBuilder: (context, i) => Padding(
                    key: _pageKey(widget.words[i]),
                    // The card on the page's 16 px edges, as wide as the search
                    // field (owner, 2026-11-11, TOOLS-38.2), and 16 px under
                    // the field, which keeps that room, or under the top bar
                    // (the layer rule).
                    padding: widget.compact
                        ? const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                            vertical: AppSpacing.sm,
                          )
                        : EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            widget.top,
                            AppSpacing.md,
                            AppSpacing.md,
                          ),
                    child: _WordCard(
                      word: widget.words[i],
                      owner: widget.owner,
                    ),
                  ),
                ),
                // Prev / next buttons, vertically centered over the card and
                // painted last so they receive taps before the PageView.
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _DeckArrow(
                          icon: AppIcons.navPrev,
                          enabled: _index > 0,
                          onTap: () => _goTo(_index - 1),
                        ),
                        _DeckArrow(
                          icon: AppIcons.navNext,
                          enabled: _index < widget.words.length - 1,
                          onTap: () => _goTo(_index + 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Position indicator "3 / 12".
          if (!widget.compact)
            Text(
              '${_index + 1} / ${widget.words.length}',
              style: AppTypography.micro(
                context,
              ).copyWith(color: context.appSecondaryText),
            ),
        ],
      ),
    );
  }
}

/// A circular prev/next button; hidden (but keeps its slot) when disabled.
class _DeckArrow extends StatelessWidget {
  const _DeckArrow({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: icon == AppIcons.navPrev
          ? AppLocalizations.of(context).savedWordPrevious
          : AppLocalizations.of(context).savedWordNext,
      button: true,
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0,
        child: IgnorePointer(
          ignoring: !enabled,
          child: Material(
            color: context.appSurface,
            shape: const CircleBorder(),
            elevation: 2,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(15),
                child: Icon(icon, size: 18, color: context.appAccent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One saved word as a poker-style card. Fetches the full lookup content
/// (cache-first, then the Youdao service) and renders it via [YoudaoResultCard].
class _WordCard extends ConsumerStatefulWidget {
  const _WordCard({super.key, required this.word, required this.owner});
  final SavedWord word;
  final DictionaryRequestOwner owner;

  @override
  ConsumerState<_WordCard> createState() => _WordCardState();
}

class _WordCardState extends ConsumerState<_WordCard>
    with AutomaticKeepAliveClientMixin {
  late Future<YoudaoEntry?> _future;

  /// Plays the card's Youdao recordings; disposed with the card.
  late final _clips = PronunciationClipPlayer(
    download: (url) =>
        ref.read(youdaoDictionaryServiceProvider).downloadAudio(url),
    onFailed: _clipFailed,
  );
  DictionaryRequestOwner get _operations => widget.owner;
  final _cardKey = Object();
  late final _loadKey = (_cardKey, 'load');
  late final _enrichmentKey = (_cardKey, 'enrichment');
  Object? _enrichmentError;

  /// Lookup's AI answer saved with the word, read afresh when the card loads,
  /// so a Hide made since the list was read is in it.
  SavedAiAnswer? _answer;

  /// The refresh writes the dictionary cache and the saved word's row, so Back
  /// up and Restore wait for it; closing the card releases it.
  final _activity = ActivityOwner(Activity.dictionary);

  /// True while the Forms & Synonyms call is in flight, so the card shows its
  /// page-flip animation.
  bool _enriching = false;

  /// The entry after a successful refresh, shown in place of the loaded one so
  /// the scroll position is preserved.
  YoudaoEntry? _enriched;

  /// The block that was on screen before a retry, kept until the retry succeeds
  /// so a failure can offer it back instead of losing it.
  WordEnrichment? _previous;

  /// True when the last retry produced nothing usable.
  bool _refreshFailed = false;

  /// True when the last call was stopped before it gave a block (Stop, or its
  /// model or provider removed), so the card says Stopped rather than that
  /// the word has none (owner, 2026-11-18, TOOLS-44.1 A).
  bool _enrichStopped = false;

  /// Fetches the Forms & Synonyms block for a saved word that has none yet (or
  /// replaces it on a retry). The result is cached by [fetchEnrichment] — into
  /// the dictionary cache AND onto this saved-word row — so it is paid for once.
  Future<void> _fetchEnrichment(YoudaoEntry entry) async {
    final modelRef = ref.read(dictionaryModelProvider);
    if (_enriching || modelRef == null || modelRef.isEmpty) return;
    final op = _operations.begin(_enrichmentKey);
    final cancel = LlmCancelToken();
    _operations.attach(_enrichmentKey, op, cancel);
    Object? failure;
    setState(() {
      // Remember what was showing; the cache row is only overwritten on success,
      // so a failed retry costs the user nothing.
      _previous = entry.enrichment ?? _previous;
      _enriching = true;
      _refreshFailed = false;
      _enrichStopped = false;
      _enrichmentError = null;
    });
    try {
      final enriched = await _activity.run(
        () => DictionaryController.fetchEnrichment(
          modelRef: modelRef,
          llm: ref.read(llmServiceProvider),
          cache: ref.read(dictionaryCacheProvider),
          savedWords: ref.read(savedWordsRepoProvider),
          entry: entry.withoutEnrichment(),
          cancel: cancel,
          onError: (error) => failure = error,
        ),
      );
      if (!mounted || op.isStale) return;
      setState(() {
        _enriching = false;
        _enrichmentError = failure;
        // Cancelled outside its Stop (its model or provider removed): what
        // Stop leaves (XC-68 line 1), the block shown before it included,
        // not a failed refresh (TOOLS-46).
        _enrichStopped = enriched == null && cancel.isCancelled;
        // Overlay the new entry rather than replacing `_future`: swapping the
        // Future makes FutureBuilder show its loading branch for a frame, which
        // destroys the scroll view and springs the page back to the top.
        if (enriched != null) {
          _enriched = enriched;
          _previous = null;
        } else if (!_enrichStopped) {
          _refreshFailed = _previous != null;
        }
      });
    } catch (error) {
      if (!mounted || op.isStale) return;
      setState(() {
        _enriching = false;
        _enrichmentError = error;
        _refreshFailed = _previous != null;
      });
    } finally {
      _operations.release(_enrichmentKey, op);
    }
  }

  void _stopEnrichment() {
    _operations.cancel(_enrichmentKey);
    setState(() {
      if (_enriching) _enrichStopped = true;
      _enriching = false;
      _enrichmentError = null;
    });
  }

  void _retryLoad() {
    setState(() {
      _future = _load();
    });
  }

  /// Opens Report for the saved answer: who wrote it, where its provider
  /// takes reports, and Hide.
  Future<void> _reportAnswer(SavedAiAnswer answer) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.result,
      modelRef: answer.modelRef,
    );
    if (hide && mounted) await _setAnswerHidden(answer, true);
  }

  /// Hides the saved answer on this device (Report → Hide), or shows it, and
  /// the same answer on Lookup's page with it.
  Future<void> _setAnswerHidden(SavedAiAnswer answer, bool hidden) async {
    setState(() => _answer = answer.copyWith(hidden: hidden));
    if (ref.read(dictionaryControllerProvider.exists)) {
      ref
          .read(dictionaryControllerProvider.notifier)
          .savedAnswerHidden(
            widget.word.word,
            widget.word.direction,
            answer.markdown,
            hidden,
          );
    }
    await ref
        .read(savedWordsRepoProvider)
        .setAnswerHidden(widget.word.word, widget.word.direction, hidden);
  }

  /// Shows the word's Forms & Synonyms block again (Show on the line a Hide in
  /// Lookup left), here, in the cache and on the saved row, and on Lookup's
  /// page when it shows the same block. Saved words has no Report for the
  /// block, so this is its only way back.
  Future<void> _showEnrichment(YoudaoEntry entry) async {
    final enrichment = entry.enrichment;
    if (enrichment == null) return;
    final shown = entry.copyWith(
      enrichment: enrichment.copyWith(hidden: false),
    );
    setState(() => _enriched = shown);
    if (ref.read(dictionaryControllerProvider.exists)) {
      ref
          .read(dictionaryControllerProvider.notifier)
          .savedEnrichmentHidden(shown);
    }
    await DictionaryController.storeEnrichmentHidden(
      cache: ref.read(dictionaryCacheProvider),
      savedWords: ref.read(savedWordsRepoProvider),
      entry: shown,
    );
  }

  @override
  bool get wantKeepAlive => true; // keep fetched cards alive across swipes

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _operations.cancel(_loadKey);
    _operations.cancel(_enrichmentKey);
    _activity.releaseAll();
    unawaited(_clips.dispose());
    super.dispose();
  }

  /// A pronunciation clip failed, before it played or while it played. A
  /// recording the user's proxy couldn't fetch names the proxy, not the
  /// connection (owner, 2026-11-27, SET-51.7 A).
  void _clipFailed(Object error, StackTrace? stack) {
    if (!mounted) return;
    final notice = wordRecordingFailureNotice(
      AppLocalizations.of(context),
      error,
    );
    Report.errorFrom(
      ref,
      'dictionary',
      notice.message,
      summary: notice.summary,
      error: error,
      stack: stack,
    );
  }

  /// Opens the phrase in the full dictionary screen pushed ON TOP of the deck,
  /// so the system/AppBar Back returns to this card.
  void _openPhrase(String phrase) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DictionaryScreen(initialWord: phrase),
      ),
    );
  }

  DictDirection get _dir => widget.word.direction == 'zh2en'
      ? DictDirection.zh2en
      : DictDirection.en2zh;

  Future<YoudaoEntry?> _load() async {
    final op = _operations.begin(_loadKey);
    final cancel = LlmCancelToken();
    _operations.attach(_loadKey, op, cancel);
    try {
      if (widget.word.aiAnswer case final listed?) {
        final stored = await ref
            .read(savedWordsRepoProvider)
            .enrichmentOf(widget.word.word, widget.word.direction);
        if (!mounted || op.isStale) return null;
        _answer = SavedAiAnswer.parse(stored) ?? listed;
        return null;
      }
      // Cache-first (30-day JSON cache), then the live service as a fallback.
      final cached = await ref
          .read(dictionaryCacheProvider)
          .get(widget.word.word, _dir);
      if (!mounted || op.isStale) return null;
      final entry =
          cached ??
          await ref
              .read(youdaoDictionaryServiceProvider)
              .lookup(widget.word.word, cancel: cancel);
      if (!mounted || op.isStale || entry == null) return null;
      // A starred word keeps its own Forms & Synonyms, so the block survives the
      // cache expiring (and a restore, which excludes the cache). Prefer whatever
      // the entry already carries; fall back to the stored copy.
      if (entry.enrichment != null) return entry;
      final stored = await ref
          .read(savedWordsRepoProvider)
          .enrichmentOf(widget.word.word, widget.word.direction);
      if (!mounted || op.isStale) return null;
      if (stored == null || stored.isEmpty) return entry;
      try {
        final json = jsonDecode(stored);
        if (json is! Map<String, dynamic>) return entry;
        return entry.copyWith(enrichment: WordEnrichment.fromJson(json));
      } catch (_) {
        return entry;
      }
    } finally {
      _operations.release(_loadKey, op);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final hasAi = ref.watch(dictionaryModelProvider)?.isNotEmpty ?? false;
    ref.listen(dictionaryModelProvider, (_, model) {
      if ((model == null || model.isEmpty) && _enriching) _stopEnrichment();
    });
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.appHairline),
      ),
      clipBehavior: Clip.antiAlias,
      // A transparent Material so descendant InkWells (e.g. the pronunciation
      // button in YoudaoResultCard) paint their tap ripple — a bare Container
      // has no Material ancestor, so the highlight wouldn't show here like it
      // does on the lookup screen.
      child: Material(
        type: MaterialType.transparency,
        child: FutureBuilder<YoudaoEntry?>(
          future: _future,
          builder: (context, snap) {
            // Drawn as centred, in a scroll view as every card is, so that
            // in a short window a drag on it moves the search field
            // (REG-248).
            if (snap.connectionState != ConnectionState.done) {
              return const ScrollWhenShort(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              // The card is as tall as the page leaves it: on a phone on its
              // side that is shorter than the panel, so it scrolls to its
              // message and Retry (owner, 2026-11-11, TOOLS-35).
              return ScrollWhenShort(
                child: SharedErrorPanel(
                  error: snap.error!,
                  onRetry: _retryLoad,
                  errorContext: ErrorContext.tool,
                ),
              );
            }
            final entry = _enriched ?? snap.data;
            if (_answer case final answer?) {
              final markdown = DictionaryController.normalizeAiMarkdown(
                answer.markdown,
                headword: widget.word.word,
                l10n: AppLocalizations.of(context),
              );
              // Its sources' pages are not saved, so it is shown as Copy and
              // Read take it, without its citation numbers: those it had
              // live, as Lookup's own Copy leaves its text ("values[1]"
              // stays where it had no source 1; owner, 2026-11-30,
              // REG-321.1 B), or, saved before they were kept, every one.
              final shown = chatClipboardText(
                markdown,
                citationNumbers: answer.citationNumbers,
              );
              // Lookup's AI-card header: the word as title, with its star.
              return SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    HeadwordHeader(
                      widget.word.word,
                      actions: [
                        SaveWordStar(
                          word: widget.word.word,
                          direction: widget.word.direction,
                          markdown: markdown,
                          modelRef: answer.modelRef,
                          hidden: answer.hidden,
                          citationNumbers: answer.citationNumbers,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (answer.hidden)
                      HiddenContentLine(
                        content: ReportedContent.result,
                        onShow: () => _setAnswerHidden(answer, false),
                        onCard: true,
                      )
                    else ...[
                      AppMarkdown(
                        data: shown,
                        fontSize: ref.watch(uiTextSizeProvider),
                        // A saved Lookup answer: its [[word]] suggestions
                        // read as words, as in Lookup (CHAT-57.9 A).
                        wordMarkers: true,
                      ),
                      // Lookup's row: Copy, Read and Report.
                      LookupAnswerActions(
                        markdown: shown,
                        citationNumbers: answer.citationNumbers,
                        onReport: () => _reportAnswer(answer),
                      ),
                    ],
                  ],
                ),
              );
            }
            if (entry == null) {
              return ScrollWhenShort(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(
                    AppLocalizations.of(
                      context,
                    ).dictionaryErrorLoadWord(widget.word.word),
                    textAlign: TextAlign.center,
                    style: AppTypography.body(
                      context,
                    ).copyWith(color: context.appSecondaryText),
                  ),
                ),
              );
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasAi && _enrichmentError != null)
                    SharedErrorPanel(
                      error: _enrichmentError!,
                      onRetry: () => _fetchEnrichment(entry),
                      // Lookup's own advice, not Chat's (XC-66.2 A).
                      errorContext: ErrorContext.tool,
                    ),
                  YoudaoResultCard(
                    entry: entry,
                    onPlayUrl: _clips.play,
                    onPhrase: _openPhrase,
                    enrichPending: _enriching,
                    enrichStopped: _enrichStopped,
                    showEnrichment: hasAi,
                    onEnrichStop: _stopEnrichment,
                    onEnrichRefresh: !hasAi
                        ? null
                        : () => _fetchEnrichment(entry),
                    onRestorePreviousEnrichment: _refreshFailed
                        ? () => setState(() {
                            _enriched = entry.copyWith(enrichment: _previous);
                            _previous = null;
                            _refreshFailed = false;
                          })
                        : null,
                    onEnrichShow: () => _showEnrichment(entry),
                  ),
                  // Sources at the card's section gap under Forms & synonyms,
                  // as in Lookup (owner, 2026-12-01: ""Forms & synonyms"
                  // should keep a proper padding with "Sources"").
                  if (SourcesSection.shows(entry.sources)) ...[
                    const SizedBox(height: YoudaoResultCard.sectionGap),
                    SourcesSection(sources: entry.sources),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
