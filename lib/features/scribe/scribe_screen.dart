import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_area.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/fold_out_state_hint.dart';
import '../../ui/widgets/history_search_field.dart';
import '../../ui/widgets/rename_dialog.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../report/content_report.dart';
import '../tools/tool_hub_return.dart';
import '../translate/card_list_scroll_arrow.dart';
import '../translate/translate_card_bars.dart';
import '../translate/translate_read_aloud.dart';
import '../translate/translate_scroll.dart' show settleAtBottom;
import 'scribe_controller.dart';

/// Scribe: an AI writing/notes assistant. A scrollable list of foldable cards,
/// each with an input on top, a divider, and the model output below. History is
/// persisted; a "+" adds a new card (like Translate).
class ScribeScreen extends ConsumerStatefulWidget {
  const ScribeScreen({super.key});

  @override
  ConsumerState<ScribeScreen> createState() => _ScribeScreenState();
}

class _ScribeScreenState extends ConsumerState<ScribeScreen> {
  final _search = TextEditingController();
  String _query = '';

  /// Whether the search above the cards shows: opened from the top bar's
  /// Search (owner, 2026-11-22, as Chat and Draw); closing it clears it.
  bool _searchOpen = false;

  /// Whether the list is tall enough for Search to stay above the cards
  /// ([HistorySearchField.pinnedMinHeight]), as last measured without an
  /// input method's window up.
  bool _searchPinnable = true;

  void _toggleSearch() => setState(() {
    _searchOpen = !_searchOpen;
    if (!_searchOpen) {
      _search.clear();
      _query = '';
    }
  });

  final _scroll = ScrollController();

  /// The note the focus is in, its fields or its buttons: Search lists it
  /// whatever the query, so an edit that stops it matching doesn't take
  /// it, its field and the focus out of the list, and the next keys stay
  /// in it (owner, 2026-11-28, TOOLS-51.2 A, as Translate's cards, TR-44.9
  /// A and TR-47.7 A). Once the focus has left it, it is kept until no
  /// press is down on the list: a press on one of its buttons takes the
  /// focus from its field first on a desktop, and the button must still be
  /// there when the press ends.
  String? _focusedNote;
  bool _focusInNote = false;

  /// Pointers down on the list.
  final _presses = <int>{};

  /// The focus entered note [id] or left it.
  void _noteFocusChanged(String id, bool focused) {
    if (!mounted) return;
    if (focused) {
      if (_focusedNote != id || !_focusInNote) {
        setState(() {
          _focusedNote = id;
          _focusInNote = true;
        });
      }
      return;
    }
    if (_focusedNote != id) return;
    _focusInNote = false;
    _releaseNoteWhenStill();
  }

  /// Search filters the note again once the focus has left it and no press
  /// is down.
  void _releaseNoteWhenStill() {
    if (!mounted || _focusedNote == null || _focusInNote) return;
    if (_presses.isNotEmpty) return;
    setState(() => _focusedNote = null);
  }

  void _pressEnded(PointerEvent event) {
    _presses.remove(event.pointer);
    // After the frame, once the press's tap has landed (on a field, which
    // takes the focus back, or on a button).
    if (_focusedNote != null && !_focusInNote) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) => _releaseNoteWhenStill())
        ..ensureVisualUpdate();
    }
  }

  /// Translate's and the OCR tool's Scroll to bottom, over the notes
  /// (owner, 2026-11-27, TOOLS-50.3 A).
  final _arrow = CardListArrowFeed();

  /// The notes' controls and the +, which the arrow keeps clear of.
  final _cardControls = TranslateCardControls();

  /// Scroll to bottom keeps the list at its end while the notes there
  /// settle, until the user scrolls away ([_scrolled]); its own scrolls
  /// under way are counted, told apart from the user's.
  bool _holdingBottom = false;
  int _ownScrolls = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  /// Scroll to bottom, pressed: down to the newest note and the +.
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
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _pickModel(BuildContext context, WidgetRef ref) {
    final current = ref.read(scribeModelProvider) ?? '';
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: AppLocalizations.of(context).scribeModel,
        currentRef: current,
        onSelected: (r) => ref.read(scribeModelProvider.notifier).set(r),
        modelFilter: isChatModel,
      ),
    );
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

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(scribeControllerProvider);
    final modelRef = ref.watch(scribeModelProvider);
    // Allow adding another card only once the last one has input.
    final canAdd =
        state.entries.isEmpty || state.entries.last.input.trim().isNotEmpty;
    final l10n = AppLocalizations.of(context);
    // A note focused and gone (deleted) is focused no more.
    if (_focusedNote case final id?
        when !state.entries.any((e) => e.id == id)) {
      _focusedNote = null;
      _focusInNote = false;
    }
    // Search keeps the notes whose title, text or shown result matches, the
    // note the focus is in, and a note being run, with its Stop, whose
    // Format or Rewrite run replaces what Search matched from its first
    // words: it leaves when the run ends if its new result doesn't match
    // (owner, 2026-11-28, TOOLS-51.2 A, as Translate's cards, TR-47.6 A,
    // and the OCR tool's, TR-44.6 A). A note matches when every word typed
    // is in its title, text or shown result, in any order (XC-73.6 A).
    final filter = ListSearch(_query);
    Iterable<String> searched(ScribeEntry entry) sync* {
      yield entry.title ?? '';
      yield entry.input;
      // A hidden result isn't shown, so Search doesn't match it; the
      // result is drawn only when the title and text leave a word unfound.
      if (!entry.hidden) yield entry.renderedOutput(l10n);
    }

    final entries = state.entries
        .where(
          (entry) =>
              entry.id == _focusedNote ||
              entry.phase == ScribePhase.working ||
              filter.matches(searched(entry)),
        )
        .toList();

    final back = toolBackLeading(context);
    return Scaffold(
      appBar: AppBar(
        leading: back,
        leadingWidth: back != null ? topBarLeadingWidth(1) : null,
        toolbarHeight: toolModelToolbarHeight(
          ref.watch(uiTextSizeProvider),
          MediaQuery.textScalerOf(context),
        ),
        centerTitle: true,
        // Model picker lives in the toolbar (no separate title).
        title: ToolModelTitle(
          textScaler: MediaQuery.textScalerOf(context),
          leadingWidth: back != null ? topBarLeadingWidth(1) : 0,
          // Search.
          trailingWidth: topBarLeadingWidth(1),
          label:
              _modelName(ref, modelRef) ??
              AppLocalizations.of(context).modelSelect,
          whole: _modelName(ref, modelRef) == null,
          onTap: () => _pickModel(context, ref),
        ),
        actions: [
          TopBarCluster.actions(
            children: [
              HistorySearchToggle(
                open: _searchOpen,
                enabled: state.entries.any(
                  (entry) =>
                      entry.input.trim().isNotEmpty ||
                      (entry.title ?? '').trim().isNotEmpty,
                ),
                onPressed: _toggleSearch,
              ),
            ],
          ),
        ],
      ),
      // Search, when open, is a layer 8 px under the top bar, the first card
      // 16 px under it, or under the top bar, and 16 px between the cards
      // and before "+", as in Translate and the OCR tool (the layer rule,
      // DESIGN.md §4). Clear of a side system bar or cutout, as the top bar
      // (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Pinned above the cards where there is room; on a short window
            // (a phone on its side) Search scrolls with them (the layer
            // rule's Search line, DESIGN.md §4). An input method's window
            // never moves it.
            if (View.of(context).viewInsets.bottom == 0) {
              _searchPinnable =
                  constraints.maxHeight >= HistorySearchField.pinnedMinHeight;
            }
            final search = _searchOpen
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      HistorySearchField(
                        controller: _search,
                        autofocus: true,
                        onClose: _toggleSearch,
                        onChanged: (text) =>
                            setState(() => _query = text.trim().toLowerCase()),
                      ),
                      if (_query.isNotEmpty &&
                          entries.isEmpty &&
                          state.entries.isNotEmpty)
                        // 8 px under the field, as Translate's; "+" keeps
                        // its place (owner, 2026-11-18, REG-303.26 A).
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.sm),
                          child: Center(
                            child: Text(
                              l10n.historyNoMatches,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        ),
                    ],
                  )
                : null;
            final pinned = search != null && _searchPinnable;
            // The search row heading the list, on a short window.
            final header = search != null && !pinned ? 1 : 0;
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
                  child: Stack(
                    children: [
                      NotificationListener<Notification>(
                        onNotification: (notification) =>
                            _arrow.onNotification(notification, _scroll),
                        child: TranslateCardControlScope(
                          controls: _cardControls,
                          // Presses on the list: a note the focus has left
                          // stays until they end (_focusedNote).
                          child: Listener(
                            onPointerDown: (event) =>
                                _presses.add(event.pointer),
                            onPointerUp: _pressEnded,
                            onPointerCancel: _pressEnded,
                            child: _list(
                              context,
                              entries: entries,
                              header: header,
                              search: search,
                              canAdd: canAdd,
                            ),
                          ),
                        ),
                      ),
                      // Centred 16 px above the list's foot, clear of the
                      // notes' controls and the + (as Translate's and the
                      // OCR tool's).
                      Positioned(
                        top: 0,
                        bottom: AppSpacing.md,
                        left: AppSpacing.md,
                        right: AppSpacing.md,
                        child: CardListScrollToBottom(
                          show: _arrow.show,
                          moving: _arrow.moving,
                          listChanges: _arrow.changes,
                          offset: () => _scroll.hasClients
                              ? _scroll.position.pixels
                              : null,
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
        ),
      ),
    );
  }

  /// The notes, oldest at the top, and the + under the newest. The + is
  /// placed by its drawn disc: 16 px under what is above it and over the
  /// list's end, its 48 px target reaching into those gaps (owner,
  /// 2026-11-28, XC-72.2 A).
  Widget _list(
    BuildContext context, {
    required List<ScribeEntry> entries,
    required int header,
    required Widget? search,
    required bool canAdd,
  }) => ListView.separated(
    controller: _scroll,
    // Beside the side rail the list's end clears the system bar below the
    // page (AGT-40.2).
    padding: withSystemBarBelow(
      context,
      EdgeInsets.fromLTRB(
        AppSpacing.md,
        header > 0
            ? AppSpacing.sm
            : AppSpacing.md - (entries.isEmpty ? kCardListAddTargetInset : 0),
        AppSpacing.md,
        AppSpacing.md - kCardListAddTargetInset,
      ),
    ),
    itemCount: entries.length + header + 1,
    // A note keeps its place in the tree, and so its field's focus, when a
    // note above it leaves the list or joins it.
    findItemIndexCallback: (key) {
      if (key is! ValueKey<String>) return null;
      final index = entries.indexWhere((entry) => entry.id == key.value);
      return index < 0 ? null : index + header;
    },
    separatorBuilder: (context, index) => SizedBox(
      height: index == entries.length + header - 1
          ? AppSpacing.md - kCardListAddTargetInset
          : AppSpacing.md,
    ),
    itemBuilder: (context, index) {
      if (index < header) return search!;
      // Last row: the "+" add button.
      if (index == entries.length + header) {
        return Center(
          // Listed, so Scroll to bottom keeps clear of it.
          child: TranslateCardControl(
            child: IconButton(
              tooltip: AppLocalizations.of(context).actionAdd,
              onPressed: canAdd
                  ? () {
                      _search.clear();
                      setState(() {
                        _query = '';
                        _searchOpen = false;
                      });
                      ref.read(scribeControllerProvider.notifier).addEntry();
                    }
                  : null,
              iconSize: kCardListAddIconSize,
              icon: const Icon(AppIcons.add),
              style: IconButton.styleFrom(
                shape: const CircleBorder(),
                backgroundColor: canAdd
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Colors.transparent,
                foregroundColor: canAdd
                    ? Theme.of(context).colorScheme.onPrimaryContainer
                    : context.appHairline,
              ),
            ),
          ),
        );
      }
      final entry = entries[index - header];
      // Takes no focus itself: it tells when the focus is anywhere in the
      // note.
      return Focus(
        key: ValueKey(entry.id),
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => _noteFocusChanged(entry.id, focused),
        child: _ScribeCard(entry: entry),
      );
    },
  );
}

class _ScribeCard extends ConsumerStatefulWidget {
  const _ScribeCard({required this.entry});
  final ScribeEntry entry;

  @override
  ConsumerState<_ScribeCard> createState() => _ScribeCardState();
}

class _ScribeCardState extends ConsumerState<_ScribeCard> {
  late final TextEditingController _input = TextEditingController(
    text: widget.entry.input,
  );
  late final TextEditingController _instruction = TextEditingController(
    text: widget.entry.instruction,
  );
  late bool _showInstruction = widget.entry.instruction.trim().isNotEmpty;

  /// The result's Markdown, kept while its text and size are unchanged: a
  /// keystroke or a streamed part anywhere in Scribe rebuilds every card, and
  /// the same widget isn't parsed again (TOOLS-44 line 4).
  AppMarkdown? _result;

  AppMarkdown _resultMarkdown(String data, double fontSize) {
    final result = _result;
    if (result != null && result.data == data && result.fontSize == fontSize) {
      return result;
    }
    return _result = AppMarkdown(data: data, fontSize: fontSize);
  }

  @override
  void didUpdateWidget(_ScribeCard old) {
    super.didUpdateWidget(old);
    // Keep the field in sync if the entry input changed externally.
    if (widget.entry.input != _input.text) {
      _input.text = widget.entry.input;
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _instruction.dispose();
    super.dispose();
  }

  ScribeController get _ctl => ref.read(scribeControllerProvider.notifier);

  /// Sets the rewrite style then runs (the three rewrite buttons).
  void _rewriteWith(String id, RewriteStyle style) {
    _ctl.setStyle(id, style);
    _ctl.run(id);
  }

  String get _actionLabel => switch (widget.entry.mode) {
    ScribeMode.summarize => AppLocalizations.of(context).scribeModeSummarize,
    ScribeMode.format => AppLocalizations.of(context).scribeModeFormat,
    ScribeMode.rewrite => AppLocalizations.of(context).scribeModeRewrite,
  };

  String get _hint => switch (widget.entry.mode) {
    ScribeMode.summarize => AppLocalizations.of(context).scribeHintSummarize,
    ScribeMode.format => AppLocalizations.of(context).scribeHintFormat,
    ScribeMode.rewrite => AppLocalizations.of(context).scribeHintRewrite,
  };

  String get _foldedTitle {
    final e = widget.entry;
    // Show the model-generated title once available; otherwise "New note".
    if (e.title != null && e.title!.trim().isNotEmpty) return e.title!.trim();
    return AppLocalizations.of(context).scribeNewNote;
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final fontSize = ref.watch(uiTextSizeProvider);
    final working = e.phase == ScribePhase.working;

    // Material (not a plain Container) so the InkWell ink is clipped to the
    // card's rounded shape — otherwise the hover highlight paints square
    // corners on the root Material and flashes during folding.
    return Material(
      color: context.appSurface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: fold toggle + title + rename + delete. A button with its
          // expanded state, said as Collapsed / Expanded and spoken anew
          // after a tap, as an ExpansionTile is (owner, 2026-11-13,
          // SET-35.1; XC-55); Rename and Delete stay buttons of their own.
          FoldOutStateAnnouncer(
            expanded: e.expanded,
            child: Semantics(
              container: true,
              button: true,
              expanded: e.expanded,
              hint: foldOutStateHint(context, expanded: e.expanded),
              child: InkWell(
                onTap: () => _ctl.toggleExpand(e.id),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.sm,
                    AppSpacing.xs,
                    AppSpacing.xs,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        e.expanded ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                        color: context.appSecondaryText,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          _foldedTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      // Rename, Delete and the card's other controls are
                      // listed, so Scroll to bottom keeps clear of them
                      // (TOOLS-50.3 A).
                      TranslateCardControl(
                        child: IconButton(
                          tooltip: AppLocalizations.of(
                            context,
                          ).historyRenameNamed(_foldedTitle),
                          visualDensity: VisualDensity.standard,
                          icon: Icon(
                            AppIcons.edit,
                            size: 18,
                            color: context.appSecondaryText,
                          ),
                          onPressed: () async {
                            final title = await showRenameDialog(
                              context,
                              current: e.title?.trim() ?? '',
                            );
                            if (title != null) _ctl.rename(e.id, title);
                          },
                        ),
                      ),
                      TranslateCardControl(
                        child: IconButton(
                          tooltip: AppLocalizations.of(
                            context,
                          ).historyDeleteNamed(_foldedTitle),
                          visualDensity: VisualDensity.standard,
                          // Red, as every Delete (owner, 2026-11-19, MENU-2 A
                          // note).
                          icon: Icon(
                            AppIcons.delete,
                            size: 18,
                            color: Theme.of(context).colorScheme.error,
                          ),
                          onPressed: () => _ctl.removeEntry(e.id),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (e.expanded) ...[
            Divider(height: 1, color: context.appHairline),
            // Input section.
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Per-card mode selector. Fills the width and drops icons on
                  // narrow screens so the three segments always fit the phone;
                  // a label wider than its segment is drawn smaller, never
                  // split (XC-44).
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final tight = constraints.maxWidth < 360;
                      return TranslateCardControl(
                        child: SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<ScribeMode>(
                            showSelectedIcon: false,
                            style: SegmentedButton.styleFrom(
                              visualDensity: VisualDensity.standard,
                              padding: EdgeInsets.symmetric(
                                horizontal: tight
                                    ? AppSpacing.xs
                                    : AppSpacing.sm,
                              ),
                            ),
                            segments: [
                              ButtonSegment(
                                value: ScribeMode.summarize,
                                icon: tight
                                    ? null
                                    : const Icon(Icons.subject, size: 18),
                                label: WholeWordsText(
                                  AppLocalizations.of(
                                    context,
                                  ).scribeModeSummarize,
                                ),
                              ),
                              ButtonSegment(
                                value: ScribeMode.format,
                                icon: tight
                                    ? null
                                    : const Icon(Icons.auto_fix_high, size: 18),
                                label: WholeWordsText(
                                  AppLocalizations.of(context).scribeModeFormat,
                                ),
                              ),
                              ButtonSegment(
                                value: ScribeMode.rewrite,
                                icon: tight
                                    ? null
                                    : const Icon(Icons.edit_outlined, size: 18),
                                label: WholeWordsText(
                                  AppLocalizations.of(
                                    context,
                                  ).scribeModeRewrite,
                                ),
                              ),
                            ],
                            selected: {e.mode},
                            onSelectionChanged: working
                                ? null
                                : (s) => _ctl.setMode(e.id, s.first),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),
                  // Reusable, selectable, editable text area (rounded 10px via
                  // AppRadius.md; comfortable line height for selection).
                  AppTextArea.editable(
                    controller: _input,
                    hintText: _hint,
                    fontSize: fontSize,
                    minLines: 5,
                    maxLines: 12,
                    onChanged: (v) => _ctl.setInput(e.id, v),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  // Optional extra instructions (above the action buttons).
                  if (_showInstruction)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: TextField(
                        controller: _instruction,
                        minLines: 1,
                        maxLines: 3,
                        onChanged: (v) => _ctl.setInstruction(e.id, v),
                        // Style the instruction text distinctly (accent ink +
                        // medium weight) so it reads differently from input;
                        // `appAccentText` because the accent fill reads only
                        // 4.31:1 on the card, as on a SettingsCard.
                        style: TextStyle(
                          color: context.appAccentText,
                          fontSize: fontSize,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: InputDecoration(
                          // A short hint (TOOLS-38.8), and the field as tall
                          // as the typed instruction rather than the hint: a
                          // hint that still wraps at large text never makes a
                          // shorter instruction's box taller, and shows whole
                          // when the field is empty (owner, 2026-11-11).
                          hintText: AppLocalizations.of(
                            context,
                          ).scribeInstructionsHint,
                          maintainHintSize: false,
                          prefixIcon: Icon(
                            Icons.tips_and_updates_outlined,
                            size: 18,
                            color: context.appAccentText,
                          ),
                          // Square cell for the light bulb; also moves the text
                          // start a bit left.
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                          // Clear button kept full-size, with a gap to the
                          // field's right edge.
                          suffixIcon: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: TranslateCardControl(
                              child: IconButton(
                                tooltip: AppLocalizations.of(
                                  context,
                                ).scribeInstructionsClear,
                                visualDensity: VisualDensity.standard,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 30,
                                  height: 30,
                                ),
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: () {
                                  _instruction.clear();
                                  _ctl.setInstruction(e.id, '');
                                  setState(() => _showInstruction = false);
                                },
                              ),
                            ),
                          ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 0,
                            minHeight: 0,
                          ),
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                        ),
                        contextMenuBuilder: appTextContextMenu,
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TranslateCardControl(
                          child: TextButton.icon(
                            onPressed: () =>
                                setState(() => _showInstruction = true),
                            icon: const Icon(
                              Icons.tips_and_updates_outlined,
                              size: 16,
                            ),
                            label: Text(
                              AppLocalizations.of(
                                context,
                              ).scribeInstructionsAdd,
                            ),
                            // The text buttons' pill with their own default
                            // padding (owner, 2026-11-15).
                            style: TextButton.styleFrom(
                              foregroundColor: context.appAccentText,
                              visualDensity: VisualDensity.standard,
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Rewrite → three action buttons (refine/elaborate/shorten);
                  // other modes → a single action button. All action buttons
                  // show the sparkle icon consistently: shown on wider layouts,
                  // dropped together on narrow screens so the labels have room.
                  // The row and the Stop that replaces it take turns, so the
                  // focus moves with them.
                  TranslateCardControl(
                    child: StopFocusHandoff(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final tight = constraints.maxWidth < 360;
                          final sparkle = tight
                              ? null
                              : const Icon(AppIcons.aiAction, size: 18);
                          // The pills' own default padding (DESIGN.md §2).
                          final style = FilledButton.styleFrom(
                            visualDensity: VisualDensity.standard,
                          );
                          // A button with an icon (the sparkle, or Stop's
                          // square) splits the default padding's sum evenly
                          // before the icon and after the label, so the two
                          // sit on the button's middle (owner, 2026-11-16,
                          // REG-267 line 2, REG-267.2 A).
                          final d =
                              FilledButton.icon(
                                    onPressed: null,
                                    icon: const SizedBox(),
                                    label: const SizedBox(),
                                  )
                                  .defaultStyleOf(context)
                                  .padding!
                                  .resolve(const {})!
                                  .resolve(Directionality.of(context));
                          final evenPadding = FilledButton.styleFrom(
                            padding: EdgeInsets.fromLTRB(
                              d.horizontal / 2,
                              d.top,
                              d.horizontal / 2,
                              d.bottom,
                            ),
                          );
                          Widget actionButton({
                            required String label,
                            required VoidCallback? onPressed,
                            bool stopping = false,
                          }) {
                            final buttonStyle = stopping
                                ? style.merge(LabeledStop.style(context))
                                : style;
                            final actionLabel = stopping
                                ? LabeledStop.label(context)
                                : label;
                            final action = stopping
                                ? () => _ctl.stop(e.id)
                                : onPressed;
                            return sparkle == null && !stopping
                                ? FilledButton(
                                    style: buttonStyle,
                                    onPressed: action,
                                    child: Text(actionLabel),
                                  )
                                : FilledButton.icon(
                                    style: buttonStyle.merge(evenPadding),
                                    onPressed: action,
                                    icon: stopping
                                        ? LabeledStop.icon(context)
                                        : sparkle,
                                    label: Text(actionLabel),
                                  );
                          }

                          if (e.mode == ScribeMode.rewrite && !working) {
                            final l10n = AppLocalizations.of(context);
                            final actions = [
                              (l10n.scribeActionRefine, RewriteStyle.refine),
                              (
                                l10n.scribeActionElaborate,
                                RewriteStyle.elaborate,
                              ),
                              (l10n.scribeActionShorten, RewriteStyle.shorten),
                            ];
                            final buttons = [
                              for (final (label, rewrite) in actions)
                                actionButton(
                                  label: label,
                                  onPressed: () => _rewriteWith(e.id, rewrite),
                                ),
                            ];
                            // Three equal buttons in a row where each label
                            // fits one with its default padding (and the
                            // sparkle, from a 360 px card); otherwise one under
                            // another, full width (owner, 2026-11-15, SCRIBE-1
                            // B). Below the 360 px card the row also needs the
                            // labels to hold a sparkle row at 360 px, so it
                            // never breaks up when the sparkle comes on: Chinese
                            // is a row at every width, English stacks below a
                            // 459 px window, every phone included, and is a row
                            // with the sparkle from 459 px (owner, 2026-11-16,
                            // REG-267 line 13, REG-267.13 B).
                            final labels = [
                              for (final (label, _) in actions) label,
                            ];
                            final fits = tight
                                ? _rewriteRowFits(
                                        context,
                                        width: constraints.maxWidth,
                                        labels: labels,
                                        sparkle: false,
                                      ) &&
                                      _rewriteRowFits(
                                        context,
                                        width: 360,
                                        labels: labels,
                                        sparkle: true,
                                      )
                                : _rewriteRowFits(
                                    context,
                                    width: constraints.maxWidth,
                                    labels: labels,
                                    sparkle: true,
                                  );
                            if (!fits) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final (i, b) in buttons.indexed) ...[
                                    if (i > 0)
                                      const SizedBox(height: AppSpacing.sm),
                                    b,
                                  ],
                                ],
                              );
                            }
                            return Row(
                              children: [
                                for (final (i, b) in buttons.indexed) ...[
                                  if (i > 0)
                                    const SizedBox(width: AppSpacing.sm),
                                  Expanded(child: b),
                                ],
                              ],
                            );
                          }
                          return SizedBox(
                            width: double.infinity,
                            child: actionButton(
                              label: _actionLabel,
                              stopping: working,
                              onPressed: working ? null : () => _ctl.run(e.id),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Output section (divider + content), when present or working.
            if (working ||
                e.hasOutput ||
                e.error != null ||
                e.finishReason != null) ...[
              Divider(height: 1, color: context.appHairline),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                  0,
                ),
                child: _output(context, e, fontSize),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _output(BuildContext context, ScribeEntry e, double fontSize) {
    final l10n = AppLocalizations.of(context);
    final message =
        e.error ??
        (e.finishReason == FinishReason.length
            ? l10n.chatReplyLimit
            : e.finishReason == FinishReason.contentFilter
            ? l10n.chatReplySafety
            : e.llmError == null
            ? null
            : describeError(l10n, e.llmError!, context: ErrorContext.tool));
    if (message != null && !e.hasOutput) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        // With its Retry, listed, so Scroll to bottom keeps clear of it.
        child: TranslateCardControl(
          child: SharedErrorPanel(
            error: message,
            onRetry: () => _ctl.run(e.id),
            errorContext: ErrorContext.tool,
          ),
        ),
      );
    }
    if (e.phase == ScribePhase.working && !e.hasOutput) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              e.status ?? AppLocalizations.of(context).scribeStatusWorking,
              style: TextStyle(color: context.appSecondaryText),
            ),
          ],
        ),
      );
    }
    late final output = e.renderedOutput(l10n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (e.phase == ScribePhase.stopped)
          Text(AppLocalizations.of(context).toolsScribeStopped),
        if (message != null)
          TranslateCardControl(
            child: SharedErrorPanel(
              error: message,
              onRetry: () => _ctl.run(e.id),
              errorContext: ErrorContext.tool,
            ),
          ),
        if (e.hidden)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: TranslateCardControl(
              child: HiddenContentLine(
                content: ReportedContent.result,
                onShow: () => _ctl.setHidden(e.id, false),
                onCard: true,
              ),
            ),
          )
        else ...[
          _resultMarkdown(output, fontSize),
          // The Copy box on the result's edge, as under a Chat reply (owner,
          // 2026-11-11, TOOLS-38.6).
          MessageActions(
            edge: MessageActionsEdge.start,
            // Each listed, so Scroll to bottom keeps clear of them.
            children: [
              TranslateCardControl(child: CopyButton(text: output)),
              // Not while the result streams in: each new part would end it.
              if (e.phase != ScribePhase.working)
                TranslateCardControl(child: TranslateReadAloud(text: output)),
              TranslateCardControl(
                child: SaveToFileButton(
                  text: output,
                  suggestedName: 'scribe-note.md',
                  // With the save's date and time (TR-41 line 11 B).
                  stamped: true,
                  mimeType: 'text/markdown',
                  acceptedTypeGroups: [
                    FileTypeGroups.labeled(
                      FileTypeGroups.markdown,
                      l10n.fileFilterMarkdown,
                    ),
                  ],
                ),
              ),
              // Once the result is complete, like a chat reply's.
              if (e.phase != ScribePhase.working)
                TranslateCardControl(
                  child: MessageActionButton(
                    icon: AppIcons.report,
                    label: l10n.actionReport,
                    onPressed: () => _report(e),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// Opens Report for the result: who wrote it, where its provider takes
  /// reports, and Hide.
  Future<void> _report(ScribeEntry e) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.result,
      modelRef: e.modelRef,
    );
    if (hide && mounted) _ctl.setHidden(e.id, true);
  }
}

/// Whether three equal filled buttons in a row [width] wide, 8 px apart,
/// each hold the widest of [labels] on one line with their type's default
/// padding, and the 18 px sparkle with Material's 8 px gap before the label
/// where [sparkle] shows (SCRIBE-1).
bool _rewriteRowFits(
  BuildContext context, {
  required double width,
  required List<String> labels,
  required bool sparkle,
}) {
  final probe = sparkle
      ? FilledButton.icon(
          onPressed: null,
          icon: const SizedBox(),
          label: const SizedBox(),
        )
      : const FilledButton(onPressed: null, child: SizedBox());
  final padding = probe
      .defaultStyleOf(context)
      .padding!
      .resolve(const {})!
      .resolve(Directionality.of(context));
  var label = 0.0;
  for (final text in labels) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: Theme.of(context).textTheme.labelLarge),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    if (painter.width > label) label = painter.width;
    painter.dispose();
  }
  final slot = (width - 2 * AppSpacing.sm) / 3;
  return slot >= label + padding.horizontal + (sparkle ? 18 + 8 : 0);
}
