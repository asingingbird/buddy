import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/search/search.dart';
import '../../l10n/app_localizations.dart';
import '../../services/dictionary/pronunciation_clip_player.dart';
import '../../services/dictionary/youdao_dictionary_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/book_flip_loader.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/field_row_under_bar.dart';
import '../../ui/widgets/fold_card.dart';
import '../../ui/widgets/primary_action_button.dart';
import '../../ui/widgets/reaching_target.dart';
import '../../ui/widgets/scroll_column.dart';
import '../../ui/widgets/scroll_when_short.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/searches_block.dart';
import '../../ui/widgets/sources_section.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../../ui/widgets/top_bar.dart';
import '../chat/chat_copy_text.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../report/content_report.dart';
import '../tools/tool_hub_return.dart';
import '../translate/translate_read_aloud.dart';
import '../weather/tool_error_view.dart';
import 'dictionary_controller.dart';
import 'dictionary_request_owner.dart';
import 'saved_words_screen.dart';
import 'widgets/explore_panel.dart';
import 'widgets/youdao_result_card.dart';

/// Bilingual (en<->zh) dictionary. Fast structured lookup (Youdao / Free
/// Dictionary) with an LLM + web-search fallback, plus saved words and
/// tap-through phrase drill-down. Selectable result text; TTS pronunciation.
class DictionaryScreen extends StatelessWidget {
  const DictionaryScreen({super.key, this.initialWord});

  /// When set, the screen looks this word up on open (used when navigating to a
  /// phrase from the saved-words card so Back returns to the card).
  final String? initialWord;

  @override
  Widget build(BuildContext context) {
    final page = _DictionaryPage(initialWord: initialWord);
    if (initialWord == null) return page;
    return ProviderScope(
      overrides: [
        dictionaryControllerProvider.overrideWith(DictionaryController.new),
        dictionaryRequestOwnerProvider.overrideWith(
          createDictionaryRequestOwner,
        ),
      ],
      child: page,
    );
  }
}

class _DictionaryPage extends ConsumerStatefulWidget {
  const _DictionaryPage({this.initialWord});
  final String? initialWord;

  @override
  ConsumerState<_DictionaryPage> createState() => _DictionaryScreenState();
}

class _DictionaryScreenState extends ConsumerState<_DictionaryPage> {
  final _input = TextEditingController();

  /// Plays Youdao's native US/UK MP3 recordings; disposed with the screen.
  late final _clips = PronunciationClipPlayer(
    download: (url) =>
        ref.read(youdaoDictionaryServiceProvider).downloadAudio(url),
    onFailed: _clipFailed,
  );

  @override
  void initState() {
    super.initState();
    // An EMPTY field means no result, however it was emptied.
    //
    // The ✕ button called _clear(), which drops the result state as well as
    // the text — but deleting the word character by character reached the same
    // empty field with the previous entry still on screen, so the tool looked
    // stuck on a word the user had just erased.
    //
    // Listening to the controller catches every route to empty: backspace,
    // select-all-delete, an IME clearing its composition, or a paste of "".
    _input.addListener(_onInputChanged);
    final w = widget.initialWord?.trim();
    // A Lookup page pushed over Tools is disposed when left, but its result
    // stays in the controller: reopened, the field shows that word again.
    final kept = w == null ? ref.read(dictionaryControllerProvider).word : null;
    if (kept != null) _input.text = kept;
    if (w != null && w.isNotEmpty) {
      // Fresh controller state for this pushed screen, then look the word up.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _input.text = w;
        ref.read(dictionaryControllerProvider.notifier)
          ..clear()
          ..lookup(w);
      });
    }
  }

  @override
  void dispose() {
    // Lookups belong to the controller and keep running when a Lookup page
    // pushed over the Tools hub is left. A phrase drill-down's own controller
    // cancels with its ProviderScope.
    _input.removeListener(_onInputChanged);
    unawaited(_clips.dispose());
    _input.dispose();
    super.dispose();
  }

  /// Drops the result once the field is empty, so the screen returns to Explore
  /// exactly as the ✕ button does.
  void _onInputChanged() {
    if (_input.text.isNotEmpty) return;
    // Guarded on the STATE, not on identity: DictState has no value equality,
    // so comparing to a fresh instance would always differ and clear() would
    // run on every keystroke in an already-empty field — cancelling nothing,
    // but churning state the Explore panel is built on.
    final st = ref.read(dictionaryControllerProvider);
    if (st.phase == DictPhase.idle && st.word == null) return;
    ref.read(dictionaryControllerProvider.notifier).clear();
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

  /// The field's Look up, Enter or the keyboard's done: a new word, so a new
  /// back-stack.
  void _run() {
    FocusScope.of(context).unfocus();
    ref.read(dictionaryControllerProvider.notifier).lookupTyped(_input.text);
  }

  /// Empties the field AND drops the result, returning to the Explore panel —
  /// clearing the text alone would leave the last entry on screen.
  void _clear() {
    _input.clear();
    ref.read(dictionaryControllerProvider.notifier).clear();
  }

  void _lookup(String word, {bool pushHistory = false}) {
    _input.text = word;
    FocusScope.of(context).unfocus();
    ref
        .read(dictionaryControllerProvider.notifier)
        .lookup(word, pushHistory: pushHistory);
  }

  void _pickModel() {
    final current = ref.read(dictionaryModelProvider) ?? '';
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        title: AppLocalizations.of(context).dictionaryModelTitle,
        currentRef: current,
        onSelected: (r) => ref.read(dictionaryModelProvider.notifier).set(r),
        modelFilter: isChatModel,
        fixedOptions: [
          ModelPickerOption(
            value: '',
            label: AppLocalizations.of(context).dictionaryOnly,
            icon: AppIcons.navDictionary,
          ),
        ],
      ),
    );
  }

  String? _modelName(String? modelRef) {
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

  void _openSaved() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SavedWordsScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dictionaryControllerProvider);
    ref.listen(dictionaryControllerProvider, (previous, next) {
      if (previous?.word == next.word || next.word == null) return;
      if (_input.text != next.word) _input.text = next.word!;
    });
    final modelRef = ref.watch(dictionaryModelProvider);

    final Widget? leadingWidget;
    if (state.canGoBack) {
      leadingWidget = TopBarCluster.leading(
        children: [
          TopBarIconButton(
            icon: const Icon(AppIcons.back),
            tooltip: AppLocalizations.of(context).actionBack,
            onPressed: () =>
                ref.read(dictionaryControllerProvider.notifier).back(),
          ),
        ],
      );
    } else if (widget.initialWord != null) {
      // A phrase drill-down pushed from a Saved words card.
      leadingWidget = const TopBarBackButton();
    } else {
      leadingWidget = toolBackLeading(context);
    }
    final hasLeading = leadingWidget != null;

    return Scaffold(
      appBar: AppBar(
        leading: leadingWidget,
        leadingWidth: hasLeading ? topBarLeadingWidth(1) : null,
        toolbarHeight: toolModelToolbarHeight(
          ref.watch(uiTextSizeProvider),
          MediaQuery.textScalerOf(context),
        ),
        centerTitle: true,
        // Model picker as the centered title (matches the Scribe tool); no
        // separate "Dictionary" text.
        title: ToolModelTitle(
          textScaler: MediaQuery.textScalerOf(context),
          leadingWidth: hasLeading ? topBarLeadingWidth(1) : 0,
          // Saved words.
          trailingWidth: topBarLeadingWidth(1),
          label: modelRef == null || modelRef.isEmpty
              ? AppLocalizations.of(context).dictionaryOnly
              : _modelName(modelRef) ?? modelRef,
          // Dictionary only is Lookup's own words, drawn whole.
          whole: modelRef == null || modelRef.isEmpty,
          onTap: _pickModel,
        ),
        actions: [
          TopBarCluster.actions(
            children: [
              TopBarIconButton(
                icon: const Icon(AppIcons.savedWords),
                tooltip: AppLocalizations.of(context).dictionarySavedWordsTitle,
                onPressed: _openSaved,
              ),
            ],
          ),
        ],
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51).
      body: SafeArea(
        top: false,
        bottom: false,
        // Look up's 48 px target reaches into the gaps above and below its
        // row ([ReachingTarget]).
        child: ReachScope(
          child: LayoutBuilder(
            builder: (context, page) => Column(
              children: [
                // 8 px under the top bar; where an on-screen keyboard leaves
                // the page shorter than the search row, as on a phone on its
                // side, the row keeps its height, so the field you type in
                // shows whole if the room left can and its caret's line if
                // not, instead of overflowing; with room for it nothing
                // moves.
                FieldRowUnderBar(
                  maxHeight: page.maxHeight,
                  child: _searchRow(context),
                ),
                Expanded(child: _body(state)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The field and the Look up button beside it.
  Widget _searchRow(BuildContext context) => Padding(
    // Nothing under the field: Recent, the results and the notes below
    // start 16 px under it (the layer rule, DESIGN.md §4);
    // [FieldRowUnderBar] puts it 8 px under the top bar.
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
    // Same shape as the weather search bar: the field carries an inline
    // clear button, and the action button sits OUTSIDE it on the right, a
    // circle the field's height (36 px at the default text size, owner,
    // 2026-12-01, BD-SEARCH-HEIGHT C), its 48 px target, centred on it,
    // reaching past the row into the gaps around it, as Weather's Retry's
    // does (DESIGN.md §2: a 48 px hit target is not a 48 px painted
    // control).
    child: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            // The app's search box, its hint what it asks for, "Word or
            // phrase" (owner, 2026-11-04, TOOLS-30.2 A), which wraps between
            // words where one line can't hold it (XC-50.14).
            child: SearchBox(
              controller: _input,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _run(),
              hintText: AppLocalizations.of(context).dictionaryInputHint,
              // Clear resets the text AND returns to the Explore panel
              // (the controller listener clears the result state).
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, value, _) {
                  if (value.text.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(right: 10),
                    // Drawn 24 px in the 36 px box, its 48 px target, centred
                    // on it, reaching past the box (BD-SEARCH-HEIGHT C).
                    child: ReachingTarget(
                      child: IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        tooltip: AppLocalizations.of(context).actionClear,
                        visualDensity: VisualDensity.standard,
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 24,
                          height: 24,
                        ),
                        onPressed: _clear,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 12),
          // Look-up button, greyed until there's something to look up.
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _input,
            builder: (context, value, _) {
              final enabled = value.text.trim().isNotEmpty;
              return AspectRatio(
                aspectRatio: 1,
                child: ReachingTarget(
                  child: PrimaryActionButton(
                    sizedByRow: true,
                    onPressed: enabled ? _run : null,
                    tooltip: AppLocalizations.of(
                      context,
                    ).dictionaryActionLookup,
                    icon: AppIcons.lookup,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    ),
  );

  Widget _body(DictState state) {
    switch (state.phase) {
      case DictPhase.idle:
        // Recent lookups + a sentence of the day, instead of a bare hint line.
        return ExplorePanel(
          onPick: (w) {
            _input.text = w;
            ref.read(dictionaryControllerProvider.notifier).lookup(w);
          },
        );
      case DictPhase.working:
        return ScrollWhenShort(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: AppSpacing.md),
              // Centred lines once it wraps (owner, 2026-11-11, XC-49).
              Text(
                AppLocalizations.of(
                  context,
                ).dictionaryStatusLookingUp(state.word ?? ''),
                textAlign: TextAlign.center,
                style: AppTypography.body(
                  context,
                ).copyWith(color: context.appSecondaryText),
              ),
            ],
          ),
        );
      case DictPhase.aiFallback:
      case DictPhase.stopped:
      case DictPhase.done:
        return _ResultView(
          state: state,
          onPlayUrl: _clips.play,
          onPhrase: (w) => _lookup(w, pushHistory: true),
        );
      case DictPhase.error:
        return ToolErrorView(
          // Lookup's own advice, not Chat's (XC-66.2 A).
          message: state.llmError == null
              ? state.error ?? AppLocalizations.of(context).translateErrorFailed
              : describeError(
                  AppLocalizations.of(context),
                  state.llmError!,
                  context: ErrorContext.tool,
                ),
          onRetry: () => _lookup(state.word ?? ''),
        );
    }
  }
}

/// Renders either the structured fast-path card or the streamed-Markdown AI
/// fallback, with a source badge, search chips, and a save (star) toggle.
class _ResultView extends ConsumerWidget {
  const _ResultView({
    required this.state,
    required this.onPlayUrl,
    required this.onPhrase,
  });

  final DictState state;
  final Future<bool> Function(String url) onPlayUrl;
  final ValueChanged<String> onPhrase;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A hidden AI answer takes the searches and sources behind it along.
    final answerHidden = state.entry == null && state.hidden;
    return ScrollColumn(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        if (state.error != null)
          SharedErrorPanel(
            error: state.error!,
            onRetry: () => ref
                .read(dictionaryControllerProvider.notifier)
                .refreshEnrichment(),
            errorContext: ErrorContext.tool,
          ),
        // Same foldable panel chat uses, so the queries read identically --
        // including its size, two points under the content text, rather than a
        // literal that ignored the setting both of them follow.
        if (state.searches.isNotEmpty && !answerHidden) ...[
          SearchesBlock(
            searches: state.searches,
            fontSize: (ref.watch(uiTextSizeProvider) - 2).clamp(
              9.0,
              ref.watch(uiTextSizeProvider),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        // The AI answer: its card's refresh re-asks and becomes the Stop while
        // the answer is coming, with the book as progress until text arrives.
        if (state.entry == null)
          _MarkdownCard(
            word: state.word ?? '',
            markdown: state.markdown ?? '',
            direction: state.direction?.name ?? 'en2zh',
            canSave: state.phase == DictPhase.done,
            modelRef: state.modelRef,
            hidden: state.hidden,
            citations: state.citations,
            onWordTap: onPhrase,
            pending: state.phase == DictPhase.aiFallback,
            refresh: FoldCardRefresh(
              tooltip: AppLocalizations.of(context).actionRefresh,
              onRefresh: () => ref
                  .read(dictionaryControllerProvider.notifier)
                  .lookup(state.word ?? ''),
              onStop: () =>
                  ref.read(dictionaryControllerProvider.notifier).stop(),
            ),
          ),
        if (state.entry != null)
          YoudaoResultCard(
            entry: state.entry!,
            onPlayUrl: onPlayUrl,
            onPhrase: onPhrase,
            showEnrichment:
                ref.watch(dictionaryModelProvider)?.isNotEmpty ?? false,
            enrichPending: state.enrichPending,
            enrichStopped: state.enrichStopped,
            onEnrichStop: () =>
                ref.read(dictionaryControllerProvider.notifier).stop(),
            onEnrichRefresh:
                !(ref.watch(dictionaryModelProvider)?.isNotEmpty ?? false)
                ? null
                : () => ref
                      .read(dictionaryControllerProvider.notifier)
                      .refreshEnrichment(),
            onEnrichReport: () => _reportEnrichment(
              context,
              ref,
              state.entry!.enrichment?.modelRef,
            ),
            onEnrichShow: () => ref
                .read(dictionaryControllerProvider.notifier)
                .setEnrichmentHidden(false),
          ),
        if (state.phase == DictPhase.stopped)
          Text(AppLocalizations.of(context).toolsScribeStopped),
        // An AI answer cut at the output limit or by the safety filter says
        // so under it, in the cut-off line the other tools show (TR-51).
        if (state.entry == null && !answerHidden)
          if (cutOffReplyText(
                AppLocalizations.of(context),
                state.finishReason,
                thinkingUsedOutputLimit: state.thinkingUsedOutputLimit,
              )
              case final line?)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                line,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        // The word card's section gap, as in Saved words (owner,
        // 2026-12-01).
        const SizedBox(height: YoudaoResultCard.sectionGap),
        SourcesSection(
          sources: [
            if (state.entry != null) ...state.entry!.sources,
            if (!answerHidden)
              for (final citation in state.citations.entries)
                SourceAttribution(
                  // The site, not the page title: Sources lists short names.
                  title:
                      '[${citation.key}] ${(Uri.tryParse(citation.value.url)?.host ?? citation.value.url).replaceFirst(RegExp(r'^www\.'), '')}',
                  url: citation.value.url,
                  contribution: SourceContribution.citation,
                ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }

  /// Opens Report for the Forms & Synonyms block: who wrote it, where its
  /// provider takes reports, and Hide.
  static Future<void> _reportEnrichment(
    BuildContext context,
    WidgetRef ref,
    String? modelRef,
  ) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.result,
      modelRef: modelRef,
    );
    if (!hide || !context.mounted) return;
    await ref
        .read(dictionaryControllerProvider.notifier)
        .setEnrichmentHidden(true);
  }
}

class _MarkdownCard extends ConsumerWidget {
  const _MarkdownCard({
    required this.word,
    required this.markdown,
    required this.direction,
    required this.canSave,
    required this.pending,
    required this.refresh,
    this.modelRef,
    this.hidden = false,
    this.citations = const {},
    this.onWordTap,
  });
  final String word;
  final String markdown;
  final String direction;
  final bool canSave;

  /// The model that wrote the answer, and whether the user hid it.
  final String? modelRef;
  final bool hidden;

  /// True while the answer is being generated.
  final bool pending;
  final FoldCardRefresh refresh;

  /// Looks up a `[[word]]` suggestion (the "Do you mean" spellings).
  final ValueChanged<String>? onWordTap;

  /// Source number -> URL, so the reply's `[n]` badges open the page.
  final Map<int, Citation> citations;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visibleMarkdown = DictionaryController.normalizeAiMarkdown(
      markdown,
      headword: word,
      l10n: AppLocalizations.of(context),
    );
    return Container(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        markdown.isNotEmpty && !pending && !hidden ? 0 : AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HeadwordHeader(
            word,
            actions: [
              if (markdown.isNotEmpty)
                SaveWordStar(
                  word: word,
                  direction: direction,
                  markdown: visibleMarkdown,
                  modelRef: modelRef,
                  hidden: hidden,
                  // Its source numbers, so the saved answer reads as this
                  // one does (REG-321.1 B).
                  citationNumbers: citations.keys.toSet(),
                  canSave: canSave,
                ),
              RefreshStopSlot(refresh: refresh, pending: pending),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (markdown.isEmpty && pending)
            Center(
              child: BookFlipLoader(
                caption: AppLocalizations.of(
                  context,
                ).dictionaryStatusLookingUpFallback,
              ),
            )
          else if (markdown.isNotEmpty && hidden && !pending)
            HiddenContentLine(
              content: ReportedContent.result,
              onShow: () => ref
                  .read(dictionaryControllerProvider.notifier)
                  .setHidden(false),
              onCard: true,
            )
          else if (markdown.isNotEmpty) ...[
            AppMarkdown(
              data: visibleMarkdown,
              // The definition is content, like a chat reply, so it follows the
              // content font size rather than a literal of its own.
              fontSize: ref.watch(uiTextSizeProvider),
              citations: citations,
              onWordTap: onWordTap,
            ),
            // Once the answer is complete, like a chat reply's actions.
            if (!pending)
              LookupAnswerActions(
                markdown: visibleMarkdown,
                citationNumbers: citations.keys.toSet(),
                onReport: () => _report(context, ref),
              ),
          ],
        ],
      ),
    );
  }

  /// Opens Report for the answer: who wrote it, where its provider takes
  /// reports, and Hide.
  Future<void> _report(BuildContext context, WidgetRef ref) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.result,
      modelRef: modelRef,
    );
    if (!hide || !context.mounted) return;
    await ref.read(dictionaryControllerProvider.notifier).setHidden(true);
  }
}

/// The row under a complete AI answer, in Lookup and under an answer saved
/// with its word: Copy, Read in the answer's detected language, and Report.
class LookupAnswerActions extends StatelessWidget {
  const LookupAnswerActions({
    super.key,
    required this.markdown,
    required this.onReport,
    this.citationNumbers,
  });

  /// The answer as its card shows it.
  final String markdown;

  /// The numbers of the answer's sources, whose citation numbers Copy and Read
  /// drop; null drops every one, for a saved answer, which keeps no sources.
  final Set<int>? citationNumbers;
  final VoidCallback onReport;

  /// The answer as Copy and Read take it: `[[word]]` suggestions as the words
  /// they show, without the citation numbers.
  String get _text => chatClipboardText(
    markdown.replaceAllMapped(
      RegExp(r'\[\[([^\]]+)\]\]'),
      (match) => match[1]!,
    ),
    citationNumbers: citationNumbers,
  );

  @override
  Widget build(BuildContext context) {
    final text = _text;
    // The Copy box on the answer's edge, as under a Chat reply (owner,
    // 2026-11-11, TOOLS-38.6).
    return MessageActions(
      edge: MessageActionsEdge.start,
      children: [
        CopyButton(text: text),
        TranslateReadAloud(text: text),
        MessageActionButton(
          icon: AppIcons.report,
          label: AppLocalizations.of(context).actionReport,
          onPressed: onReport,
        ),
      ],
    );
  }
}
