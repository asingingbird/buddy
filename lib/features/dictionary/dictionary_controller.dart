import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/saved_words_repo.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/llm_error.dart';
import '../../domain/llm/llm_stream_event.dart';
import '../../domain/llm/message.dart';
import '../../domain/search/search.dart';
import '../../l10n/app_localizations.dart';
import '../../services/dictionary/dictionary_cache.dart';
import '../../services/dictionary/youdao_dictionary_service.dart';
import '../../services/llm/llm_service.dart';
import '../../services/llm/llm_service_provider.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/weather/tool_service_failure.dart';
import '../../ui/widgets/error_presenter.dart';
import 'dictionary_entry.dart';
import 'dictionary_request_owner.dart';
import 'explore_panel_controller.dart';

/// Persisted Lookup model. Null means dictionary-only lookup, with no AI.
class DictionaryModelNotifier extends Notifier<String?> {
  static const _key = 'dictionary.model';
  bool _selected = false;

  @override
  String? build() {
    final settings = ref.read(settingsRepoProvider);
    Future.microtask(() async {
      final v = await settings.getString(_key);
      if (ref.mounted && !_selected && v != null && v.isNotEmpty) state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    _selected = true;
    state = value == null || value.isEmpty ? null : value;
    if (state == null) {
      if (ref.read(dictionaryControllerProvider.exists)) {
        ref.read(dictionaryControllerProvider.notifier).stop();
      }
      if (ref.read(dailySentenceProvider.exists)) {
        ref.read(dailySentenceProvider.notifier).stop();
      }
    }
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
      if (ref.mounted && ref.read(dailySentenceProvider.exists)) {
        ref.invalidate(dailySentenceProvider);
      }
    }
  }
}

final dictionaryModelProvider =
    NotifierProvider<DictionaryModelNotifier, String?>(
      DictionaryModelNotifier.new,
    );

enum DictPhase { idle, working, aiFallback, stopped, done, error }

/// Where the current result came from.
enum DictSource { youdao, ai }

/// A web-search query fired by the AI fallback, for the progress chips.
@immutable
class DictState {
  const DictState({
    this.phase = DictPhase.idle,
    this.word,
    this.direction,
    this.source,
    this.entry,
    this.markdown,
    this.searches = const [],
    this.citations = const {},
    this.canGoBack = false,
    this.error,
    this.llmError,
    this.enrichPending = false,
    this.enrichStopped = false,
    this.modelRef,
    this.hidden = false,
    this.finishReason,
    this.thinkingUsedOutputLimit = false,
  });

  final DictPhase phase;
  final String? word;
  final DictDirection? direction;
  final DictSource? source;

  /// Structured fast-path result (Youdao / Free Dictionary).
  final YoudaoEntry? entry;

  /// Streamed Markdown from the AI fallback.
  final String? markdown;

  /// `providerId/modelId` of the model that wrote [markdown], named by
  /// Report.
  final String? modelRef;

  /// The user hid the AI answer on this device (Report → Hide): Lookup shows
  /// a line with Show in its place, without the searches and sources behind
  /// it. A new lookup's answer shows.
  final bool hidden;

  /// How the AI answer ended when it was cut short: at the output limit
  /// (with [thinkingUsedOutputLimit] when thinking used it before any
  /// answer) or by the provider's safety filter. Lookup shows the cut-off
  /// line the other tools show (TR-51); null for an answer that ended as it
  /// should.
  final FinishReason? finishReason;
  final bool thinkingUsedOutputLimit;

  /// AI-fallback web-search progress chips.
  /// The web searches the AI fallback ran, in the same shape chat uses so the
  /// shared [SearchesBlock] renders them identically.
  final List<SearchEntry> searches;

  /// Source number -> citation, so the `[n]` badges in the streamed Markdown
  /// render as tappable links instead of inert text.
  final Map<int, Citation> citations;

  final bool canGoBack;
  final String? error;
  final LlmError? llmError;

  /// True while the background enrichment call for [entry] is in flight, so the
  /// Forms & Synonyms card shows its page-flip animation instead of content.
  final bool enrichPending;

  /// True when that call was stopped before it gave a block (Stop, or its
  /// model or provider removed), so the card says Stopped rather than that
  /// the word has none (owner, 2026-11-18, TOOLS-44.1 A).
  final bool enrichStopped;

  DictState copyWith({
    DictPhase? phase,
    String? word,
    DictDirection? direction,
    DictSource? source,
    YoudaoEntry? entry,
    String? markdown,
    List<SearchEntry>? searches,
    Map<int, Citation>? citations,
    bool? canGoBack,
    String? error,
    LlmError? llmError,
    bool? enrichPending,
    bool? enrichStopped,
    String? modelRef,
    bool? hidden,
    FinishReason? finishReason,
    bool? thinkingUsedOutputLimit,
    bool clearError = false,
  }) => DictState(
    phase: phase ?? this.phase,
    word: word ?? this.word,
    direction: direction ?? this.direction,
    source: source ?? this.source,
    entry: entry ?? this.entry,
    markdown: markdown ?? this.markdown,
    searches: searches ?? this.searches,
    citations: citations ?? this.citations,
    canGoBack: canGoBack ?? this.canGoBack,
    error: clearError ? null : (error ?? this.error),
    llmError: clearError ? null : (llmError ?? this.llmError),
    enrichPending: enrichPending ?? this.enrichPending,
    enrichStopped: enrichStopped ?? this.enrichStopped,
    modelRef: modelRef ?? this.modelRef,
    hidden: hidden ?? this.hidden,
    finishReason: finishReason ?? this.finishReason,
    thinkingUsedOutputLimit:
        thinkingUsedOutputLimit ?? this.thinkingUsedOutputLimit,
  );
}

/// Two-tier dictionary: a fast, free structured lookup (Youdao / Free
/// Dictionary) first, falling back to an LLM + web-search streamed Markdown
/// entry only when the fast path finds nothing. Supports phrase drill-down with
/// a back-stack.
class DictionaryController extends Notifier<DictState> {
  @override
  DictState build() {
    _operations = ref.read(dictionaryRequestOwnerProvider);
    ref.onDispose(() => _operations.cancel(_lookupKey));
    ref.onDispose(_activity.releaseAll);
    return const DictState();
  }

  static const _lookupKey = 'lookup';
  late DictionaryRequestOwner _operations;
  final List<DictState> _history = [];

  /// Lookups and their enrichment, registered so no backup starts mid-write.
  final _activity = ActivityOwner(Activity.dictionary);

  Future<void> lookup(String word, {bool pushHistory = false}) =>
      _activity.run(() => _lookup(word, pushHistory: pushHistory));

  /// A word typed and looked up (the field's Look up, Enter or the
  /// keyboard's done): it starts a new back-stack, as ✕ does, so the new
  /// word has no Back to an older page (TOOLS-47 line 3). A phrase tapped
  /// pushes the page shown; Retry and a refresh keep the stack.
  Future<void> lookupTyped(String word) async {
    if (word.trim().isEmpty) return;
    _history.clear();
    await lookup(word);
  }

  Future<void> _lookup(String word, {required bool pushHistory}) async {
    final term = word.trim();
    if (term.isEmpty) return;

    if (pushHistory && (state.word?.isNotEmpty ?? false)) {
      final previous = state;
      _history.add(
        previous.phase == DictPhase.working ||
                previous.phase == DictPhase.aiFallback
            ? previous.copyWith(phase: DictPhase.stopped, enrichPending: false)
            // The new lookup drops its Forms & synonyms call: Back shows it
            // Stopped, as Stop does, not that the word has none (TOOLS-46).
            : previous.copyWith(
                enrichPending: false,
                enrichStopped: previous.enrichPending ? true : null,
              ),
      );
    }

    final op = _operations.begin(_lookupKey);
    final cancel = LlmCancelToken();
    _operations.attach(_lookupKey, op, cancel);
    final dir = YoudaoDictionaryService.detectDirection(term);
    state = DictState(
      phase: DictPhase.working,
      word: term,
      direction: dir,
      canGoBack: _history.isNotEmpty,
    );
    var enriching = false;
    try {
      // Tier 1: cache, then Youdao / Free Dictionary.
      final cache = ref.read(dictionaryCacheProvider);
      var entry = await cache.get(term, dir);
      if (op.isStale || !ref.mounted) return;
      ToolServiceFailure? serviceFailure;
      if (entry == null) {
        try {
          entry = await ref
              .read(youdaoDictionaryServiceProvider)
              .lookup(term, cancel: cancel);
        } on ToolServiceFailure catch (error) {
          serviceFailure = error;
        }
      }
      if (op.isStale || !ref.mounted) return;
      if (entry != null && !entry.isEmpty) {
        // A starred word keeps its Forms & Synonyms block, with its Hide, on
        // its saved row, which backups carry and the cache isn't: the block
        // shows (or stays hidden) as saved instead of being asked for again
        // and written over the saved one.
        if (!entry.isPhrase && !entry.isEnriched) {
          final saved = await savedBlock(
            ref.read(savedWordsRepoProvider),
            entry,
          );
          if (op.isStale || !ref.mounted) return;
          if (saved != null) entry = entry.copyWith(enrichment: saved);
        }
        unawaited(cache.put(entry));
        // Remember it for the Explore panel's "Recent" shortcuts.
        unawaited(ref.read(recentLookupsProvider.notifier).add(term));
        // Decide up front whether the background pass will actually run, so the
        // Forms & Synonyms card only animates when something is genuinely coming.
        final willEnrich = _canEnrich(entry);
        state = state.copyWith(
          phase: DictPhase.done,
          source: DictSource.youdao,
          entry: entry,
          enrichPending: willEnrich,
        );
        // Non-blocking: the entry above is already on screen; this fills in word
        // forms/derivations + synonym comparisons a moment later.
        if (willEnrich) {
          enriching = true;
          unawaited(_enrich(entry, cancel, op));
        }
        return;
      }

      // Tier 2: LLM + web search (streamed Markdown).
      await _aiFallback(term, dir, cancel, op, serviceFailure: serviceFailure);
    } catch (error, stack) {
      if (op.isStale || !ref.mounted) return;
      AppLog.error('dictionary', 'lookup failed', error, stack);
      state = state.copyWith(
        phase: DictPhase.error,
        error: describeError(
          ref.read(appLocalizationsProvider),
          error,
          context: ErrorContext.tool,
        ),
      );
    } finally {
      if (!enriching) _operations.release(_lookupKey, op);
    }
  }

  /// Second, best-effort LLM pass over a TIER-1 hit: the fast dictionary APIs
  /// give no inflections, no derivations and no synonym comparisons, so ask the
  /// model for all of it as structured JSON, then patch it into the entry (and
  /// the cache, so the next lookup is already enriched).
  ///
  /// Fetches the Forms & Synonyms block for [entry] and persists it to BOTH the
  /// dictionary cache and, when the word is starred, the saved-word row — so it
  /// is fetched once and never re-paid for. A word starred with Lookup's AI
  /// answer keeps that answer on its row (TOOLS-52).
  ///
  /// Shared with the saved-words deck, which has no [DictionaryController] state
  /// of its own; returns the enriched entry, or null when no model is configured
  /// or the reply was unusable.
  static Future<YoudaoEntry?> fetchEnrichment({
    required String? modelRef,
    required LlmService llm,
    required DictionaryCache cache,
    required SavedWordsRepo savedWords,
    required YoudaoEntry entry,
    LlmCancelToken? cancel,
    void Function(Object error)? onError,
  }) async {
    if (modelRef == null || modelRef.isEmpty) return null;
    final token = cancel ?? LlmCancelToken();
    final buf = StringBuffer();
    try {
      await for (final e in llm.chat(
        ChatTurnRequest(
          modelRef: modelRef,
          temperature: 0.2,
          messages: [
            Message(
              role: Role.system,
              parts: [
                TextPart(
                  _enrichPrompt(
                    entry.word,
                    headwordLang: entry.direction == DictDirection.zh2en
                        ? 'Chinese'
                        : 'English',
                  ),
                ),
              ],
            ),
            Message(role: Role.user, parts: [TextPart(entry.word)]),
          ],
        ),
        cancel: token,
      )) {
        if (token.isCancelled) return null;
        if (e is TextDelta) buf.write(e.text);
        if (e is StreamError) throw e.error;
      }
      if (token.isCancelled) return null;
      final enriched = applyEnrichment(
        entry,
        buf.toString(),
        modelRef: modelRef,
      );
      if (enriched == null) return null;
      await cache.put(enriched);
      if (token.isCancelled) return null;
      await _persistIfSaved(savedWords, enriched);
      return enriched;
    } catch (e) {
      if (!token.isCancelled) onError?.call(e);
      AppLog.log('dictionary', 'enrichment skipped: $e');
      return null;
    }
  }

  /// Mirrors an enrichment onto the saved-word row, when the word is starred
  /// and its row holds no AI answer (the cache alone keeps the block then).
  static Future<void> _persistIfSaved(
    SavedWordsRepo repo,
    YoudaoEntry entry,
  ) async {
    final e = entry.enrichment;
    if (e == null) return;
    try {
      await repo.setBlock(
        entry.word,
        entry.direction.name,
        jsonEncode(e.toJson()),
      );
    } catch (err) {
      AppLog.log('dictionary', 'saved-word enrichment not stored: $err');
    }
  }

  /// The Forms & Synonyms block saved with [entry]'s word, with its Hide, or
  /// null when the word isn't starred or its row holds none (an AI answer,
  /// nothing, or something unreadable).
  static Future<WordEnrichment?> savedBlock(
    SavedWordsRepo repo,
    YoudaoEntry entry,
  ) async {
    try {
      final stored = await repo.enrichmentOf(entry.word, entry.direction.name);
      if (stored == null) return null;
      final block = WordEnrichment.fromJson(jsonDecode(stored));
      return block.isEmpty ? null : block;
    } catch (err) {
      AppLog.log('dictionary', 'saved-word enrichment not read: $err');
      return null;
    }
  }

  /// Automatic enrichment stays best-effort; explicit refresh retains its cause.
  Future<void> _enrich(
    YoudaoEntry entry,
    LlmCancelToken cancel,
    OperationTicket op, {
    bool reportError = false,
  }) => _activity.run(
    () => _enrichEntry(entry, cancel, op, reportError: reportError),
  );

  Future<void> _enrichEntry(
    YoudaoEntry entry,
    LlmCancelToken cancel,
    OperationTicket op, {
    required bool reportError,
  }) async {
    YoudaoEntry? enriched;
    Object? failure;
    try {
      // Resolving the dependencies can itself throw (a misconfigured provider),
      // which would otherwise leave the card's animation spinning forever.
      enriched = await fetchEnrichment(
        modelRef: ref.read(dictionaryModelProvider),
        llm: ref.read(llmServiceProvider),
        cache: ref.read(dictionaryCacheProvider),
        savedWords: ref.read(savedWordsRepoProvider),
        entry: entry,
        cancel: cancel,
        onError: reportError ? (error) => failure = error : null,
      );
    } catch (e) {
      failure = e;
      AppLog.log('dictionary', 'enrichment skipped: $e');
    }
    if (op.isStale || !ref.mounted) return;
    // Only touch the UI if this lookup is still the one on screen.
    if (_isCurrent(entry)) {
      state = state.copyWith(
        entry: enriched ?? entry,
        enrichPending: false,
        // Cancelled outside its Stop (its model or provider removed): what
        // Stop leaves (XC-68 line 1).
        enrichStopped: enriched == null && cancel.isCancelled,
        error: reportError && failure != null
            ? describeError(
                ref.read(appLocalizationsProvider),
                failure,
                context: ErrorContext.tool,
              )
            : null,
      );
    }
    _operations.release(_lookupKey, op);
  }

  /// Whether [entry] is still the lookup on screen (a later lookup may have
  /// replaced it while the enrichment call was in flight).
  bool _isCurrent(YoudaoEntry entry) =>
      state.entry?.word == entry.word && state.direction == entry.direction;

  /// Enrichment can run only for a non-phrase headword that hasn't been enriched
  /// yet, and only with a model configured.
  bool _canEnrich(YoudaoEntry entry) {
    if (entry.isPhrase || entry.isEnriched) return false;
    final modelRef = ref.read(dictionaryModelProvider);
    return modelRef != null && modelRef.isNotEmpty;
  }

  /// Re-asks the model for the Forms & Synonyms block on the entry currently on
  /// screen, discarding what was cached. Backs the card's refresh button, for
  /// retrying after a failure or after switching to a different model.
  ///
  /// Unlike the automatic pass this deliberately IGNORES the `isEnriched` gate —
  /// the whole point is to replace an existing (or failed) result.
  Future<void> refreshEnrichment() async {
    final entry = state.entry;
    if (entry == null || entry.isPhrase) return;
    final modelRef = ref.read(dictionaryModelProvider);
    if (modelRef == null || modelRef.isEmpty) return;

    // Drop the current block so the card animates again, and so a failed retry
    // lands on "unavailable" instead of leaving stale content on screen. The
    // cache is overwritten too, otherwise the next lookup would restore it.
    final bare = entry.withoutEnrichment();
    unawaited(ref.read(dictionaryCacheProvider).put(bare));
    state = state.copyWith(
      entry: bare,
      enrichPending: true,
      enrichStopped: false,
      clearError: true,
    );

    final op = _operations.begin(_lookupKey);
    final cancel = LlmCancelToken();
    _operations.attach(_lookupKey, op, cancel);
    await _enrich(bare, cancel, op, reportError: true);
  }

  /// Parses the model's JSON enrichment reply and hangs it off [entry], as
  /// written by [modelRef] and shown (the reply can't set either). Returns
  /// null when nothing usable came back, so the caller leaves the entry
  /// untouched and the card shows its "unavailable" note.
  /// Static + pure so it's unit-testable without an LLM.
  static YoudaoEntry? applyEnrichment(
    YoudaoEntry entry,
    String raw, {
    String? modelRef,
  }) {
    final json = _firstJsonObject(raw);
    if (json == null) return null;
    final parsed = WordEnrichment.fromJson(json);
    // Every row was malformed, or the model returned both groups empty.
    if (parsed.isEmpty) return null;
    return entry.copyWith(
      enrichment: WordEnrichment(
        forms: parsed.forms,
        synonyms: parsed.synonyms,
        modelRef: modelRef,
      ),
    );
  }

  /// Hides the Forms & Synonyms block on screen (Report → Hide), or shows it
  /// again, on this device. Kept with the block in the dictionary cache, so
  /// the next lookup of the word keeps it, and on the saved word when it is
  /// starred with this block, which backups carry.
  Future<void> setEnrichmentHidden(bool hidden) async {
    final entry = state.entry;
    final enrichment = entry?.enrichment;
    if (entry == null || enrichment == null || enrichment.hidden == hidden) {
      return;
    }
    final updated = entry.copyWith(
      enrichment: enrichment.copyWith(hidden: hidden),
    );
    state = state.copyWith(entry: updated);
    await storeEnrichmentHidden(
      cache: ref.read(dictionaryCacheProvider),
      savedWords: ref.read(savedWordsRepoProvider),
      entry: updated,
    );
  }

  /// Saved words showed the Forms & Synonyms block of [entry] again: Lookup's
  /// page follows when it shows that word and block, as [setEnrichmentHidden]
  /// takes the saved one along, and so does the same block on Lookup's
  /// back-stack, which its back arrow shows again.
  void savedEnrichmentHidden(YoudaoEntry entry) {
    final saved = entry.enrichment;
    if (saved == null) return;
    DictState? follow(DictState page) {
      final shown = page.entry?.enrichment;
      if (page.entry?.word != entry.word ||
          page.direction != entry.direction ||
          shown == null ||
          !sameEnrichment(shown, saved)) {
        return null;
      }
      return page.copyWith(
        entry: page.entry!.copyWith(
          enrichment: shown.copyWith(hidden: saved.hidden),
        ),
      );
    }

    _followSaved(follow);
  }

  /// Applies [follow] to the page on screen and to each page on the
  /// back-stack; it returns the page changed, or null to leave it as it is.
  void _followSaved(DictState? Function(DictState page) follow) {
    if (follow(state) case final page?) state = page;
    for (var i = 0; i < _history.length; i++) {
      if (follow(_history[i]) case final page?) _history[i] = page;
    }
  }

  /// Writes the Hide of [entry]'s Forms & Synonyms block to the dictionary
  /// cache and, when the word is starred with the same block, its saved row.
  /// Shared with the saved-words deck.
  static Future<void> storeEnrichmentHidden({
    required DictionaryCache cache,
    required SavedWordsRepo savedWords,
    required YoudaoEntry entry,
  }) async {
    final enrichment = entry.enrichment;
    if (enrichment == null) return;
    final cached = await cache.get(entry.word, entry.direction);
    final block = cached?.enrichment;
    if (block != null && sameEnrichment(block, enrichment)) {
      await cache.put(
        cached!.copyWith(enrichment: block.copyWith(hidden: enrichment.hidden)),
      );
    }
    await savedWords.setBlockHidden(
      entry.word,
      entry.direction.name,
      enrichment.hidden,
      matches: (stored) =>
          sameEnrichment(WordEnrichment.fromJson(stored), enrichment),
    );
  }

  /// Whether [a] and [b] are the same Forms & Synonyms block, Hide aside.
  static bool sameEnrichment(WordEnrichment a, WordEnrichment b) =>
      jsonEncode(a.copyWith(hidden: false).toJson()) ==
      jsonEncode(b.copyWith(hidden: false).toJson());

  /// Extracts the first JSON object from [raw], tolerating a ```json fence and
  /// surrounding prose (models drift even when told to emit bare JSON).
  static Map<String, dynamic>? _firstJsonObject(String raw) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final v = jsonDecode(raw.substring(start, end + 1));
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  static String _enrichPrompt(String word, {required String headwordLang}) {
    final isZh = headwordLang == 'Chinese';
    // ONE call returns everything the card shows: the word family and the
    // synonyms, each explained independently in English AND 简体中文.
    return '''
You are a bilingual lexicographer (English + 简体中文) writing for a learner who reads both. The user sends one $headwordLang headword. Reply with ONE JSON object and NOTHING else — no prose, no markdown, no code fence:

{"forms":[{"word":"assume","labelEn":"verb","labelZh":"动词","noteEn":"the verb this noun comes from","noteZh":"该名词对应的动词"}],"synonyms":[{"word":"premise","labelEn":"noun","labelZh":"名词","noteEn":"an idea an argument is built on","noteZh":"论证所依据的前提"}]}

Rules:
1. EVERY row MUST have all five string fields — "word", "labelEn", "labelZh", "noteEn", "noteZh". A row missing any of them is discarded, so never leave one blank.
2. "forms" covers TWO things together:
   a. INFLECTIONS — label them: past 过去式, past participle 过去分词, present participle 现在分词, 3rd person singular 第三人称单数, plural 复数, comparative 比较级, superlative 最高级. Use the REAL irregular forms (take → took/taken, good → better/best, child → children).
   b. WORD FAMILY / derivations a learner should know: the verb behind a noun and vice versa, plus adjective/adverb/noun forms. E.g. for "assumption" give assume (verb) and assumptive; for "decide" give decision, decisive, decisively. Label each with its part of speech.
   ${isZh ? 'A Chinese headword does not inflect, but it DOES have a word family — related 词语 sharing a 字 or 词根 (跑 → 奔跑, 跑步). Give those instead of inflections.' : 'Use an empty "forms" array ONLY when the word truly has neither inflections nor derivations.'}
3. "noteEn" and "noteZh" must be INDEPENDENT explanations written natively in each language — NOT translations of one another. Each should say what a learner needs in the way that language would naturally put it. Keep "noteEn" under 12 words and "noteZh" under 20 字.
4. "synonyms": start with THE HEADWORD ITSELF, so the reader has the baseline to compare against — its note should characterise the headword's own strength, register and typical context. Then EVERY near-synonym worth knowing, best first, each note explaining what separates it from "$word".${isZh ? ' Synonyms must be Chinese words.' : ''} There is no upper limit — a rich word may warrant a dozen or more, and cutting the list short to keep it tidy robs the learner of exactly the word they came for. Stop only when the remaining candidates are no longer genuine substitutes. Use an empty array only when the headword has no real synonyms at all.
5. Cover the FULL range, not just the everyday words. A learner opens this list to discover words they do not already know, so include the formal, literary and less common synonyms alongside the obvious ones — for "picky", captious, fastidious and finicky all belong, not just "fussy". Span the registers: colloquial, neutral, and formal/literary.
6. Never invent a form, derivation, or synonym you are not sure of, and never pad the list with a word that is merely related rather than substitutable. Length must come from the language actually having those words, never from stretching to make the list look full.''';
  }

  Future<void> _aiFallback(
    String term,
    DictDirection dir,
    LlmCancelToken cancel,
    OperationTicket op, {
    ToolServiceFailure? serviceFailure,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    final modelRef = ref.read(dictionaryModelProvider);
    if (modelRef == null || modelRef.isEmpty) {
      state = state.copyWith(
        phase: DictPhase.error,
        error: serviceFailure != null
            ? describeError(l10n, serviceFailure, context: ErrorContext.tool)
            : l10n.dictionaryErrorNoOutput,
      );
      return;
    }

    state = state.copyWith(
      phase: DictPhase.aiFallback,
      source: DictSource.ai,
      searches: const [],
      modelRef: modelRef,
    );

    final headwordLang = dir == DictDirection.zh2en ? 'Chinese' : 'English';
    final defLang = dir == DictDirection.zh2en ? 'English' : 'Chinese';
    final prompt = _aiPrompt(
      term,
      headwordLang: headwordLang,
      defLang: defLang,
    );

    final buf = StringBuffer();
    FinishReason? finish;
    var thinkingUsedOutputLimit = false;
    try {
      await for (final e
          in ref
              .read(llmServiceProvider)
              .chat(
                ChatTurnRequest(
                  modelRef: modelRef,
                  webSearch: true,
                  temperature: 0.3,
                  messages: [
                    Message(role: Role.system, parts: [TextPart(prompt)]),
                    Message(role: Role.user, parts: [TextPart(term)]),
                  ],
                ),
                cancel: cancel,
              )) {
        if (op.isStale || !ref.mounted) return;
        if (e is ToolRan && e.name == 'web_search') {
          state = state.copyWith(
            searches: [
              ...state.searches,
              SearchEntry(
                query: e.query,
                ok: e.ok,
                engine: e.engineId,
                turn: e.turn,
              ),
            ],
            citations: {...state.citations, ...e.citations},
          );
        } else if (e is TextDelta) {
          buf.write(e.text);
          state = state.copyWith(markdown: buf.toString());
        } else if (e is StreamError) {
          throw e.error;
        } else if (e is StreamDone) {
          finish = e.reason;
          thinkingUsedOutputLimit =
              e.reason == FinishReason.length && e.thinkingUsedOutputLimit;
        }
      }
      if (op.isStale || !ref.mounted) return;
      // An answer cut at the output limit or by the safety filter says so,
      // as the other tools do (TR-51); with no words, that is its error.
      final cutOff = cutOffReplyText(
        l10n,
        finish,
        thinkingUsedOutputLimit: thinkingUsedOutputLimit,
      );
      final md = buf.toString().trim();
      if (md.isEmpty) {
        state = state.copyWith(
          phase: DictPhase.error,
          error: cutOff ?? l10n.dictionaryErrorNoOutput,
        );
        return;
      }
      state = state.copyWith(
        phase: DictPhase.done,
        markdown: normalizeAiMarkdown(md, headword: term, l10n: l10n),
        finishReason: cutOff == null ? null : finish,
        thinkingUsedOutputLimit: cutOff != null && thinkingUsedOutputLimit,
      );
    } catch (e, s) {
      if (op.isStale || !ref.mounted) return;
      // Cancelled outside its Stop (its model or provider removed): what
      // Stop leaves, not an empty error (XC-68 line 1).
      if (e is LlmError && e.kind == LlmErrorKind.cancelled) {
        stop();
        return;
      }
      AppLog.error('dictionary', 'AI fallback failed', e, s);
      state = state.copyWith(
        phase: DictPhase.error,
        llmError: e is LlmError ? e : null,
        error: describeError(l10n, e, context: ErrorContext.tool),
      );
    }
  }

  /// Repairs the compact section output small local models sometimes emit.
  ///
  /// The prompt requests Markdown headings and `[[word]]` links, but Qwen3.5
  /// can omit every newline and the marker brackets while preserving the
  /// section labels. The renderer then receives one run-on paragraph and its
  /// suggestions are plain text. Normalize only those known labels, at the
  /// response boundary, so rendering and navigation receive the same shape
  /// regardless of model obedience. Each label is joined through the
  /// `dictionarySectionLabel` pattern, so Chinese ends it in ：; either colon is
  /// read, so an answer saved with ASCII colons is shown the same way.
  static String normalizeAiMarkdown(
    String raw, {
    required String headword,
    required AppLocalizations l10n,
  }) {
    var text = raw.replaceAll('\u200b', '').trim();
    final escapedHeadword = RegExp.escape(headword);
    final sourceLabels = <String, String>{
      'Do you mean': l10n.dictionaryDidYouMean,
      'Meaning': l10n.dictionaryMeaning,
      'Etymology': l10n.dictionaryEtymology,
      'Examples': l10n.dictionaryExamples,
    };
    final firstLabels = [
      'Do you mean',
      'Meaning',
      l10n.dictionaryDidYouMean,
      l10n.dictionaryMeaning,
    ].map(RegExp.escape).join('|');
    text = text.replaceFirst(
      RegExp('^$escapedHeadword(?=(?:$firstLabels)[:：])'),
      '**$headword**\n\n',
    );

    String heading(String label) => '**${l10n.dictionarySectionLabel(label)}**';
    for (final entry in sourceLabels.entries) {
      final aliases = {entry.key, entry.value}.map(RegExp.escape).join('|');
      text = text.replaceFirst(
        RegExp('\\s*\\*{0,2}(?:$aliases)[:：]\\*{0,2}\\s*'),
        '\n\n${heading(entry.value)}\n',
      );
    }

    final suggestion = RegExp(
      '(${RegExp.escape(heading(l10n.dictionaryDidYouMean))}\\n)'
      '(.*?)'
      '(?=\\n\\n${RegExp.escape(heading(l10n.dictionaryMeaning))})',
      dotAll: true,
    ).firstMatch(text);
    if (suggestion != null) {
      final words = suggestion
          .group(2)!
          .split('·')
          .map((word) => word.trim())
          .where((word) => word.isNotEmpty)
          .map((word) => word.startsWith('[[') ? word : '[[$word]]')
          .join(' · ');
      text = text.replaceRange(
        suggestion.start,
        suggestion.end,
        '${suggestion.group(1)}$words',
      );
    }
    // The card already names the headword. Only remove an exact, standalone
    // opening paragraph; a definition or an ordinary use must remain intact.
    final opening = RegExp(
      '^\\s*(?:\\*\\*|__)?$escapedHeadword(?:\\*\\*|__)?[ \\t]*(?:\\r?\\n[ \\t]*\\r?\\n|\$)',
      caseSensitive: false,
    );
    text = text.replaceFirst(opening, '');

    return text.trim();
  }

  /// Pops the phrase drill-down back-stack without re-running providers.
  void back() {
    if (_history.isEmpty) return;
    _operations.cancel(_lookupKey);
    final previous = _history.removeLast();
    state = previous.copyWith(canGoBack: _history.isNotEmpty);
  }

  void stop() {
    if (state.phase != DictPhase.aiFallback && !state.enrichPending) return;
    _operations.cancel(_lookupKey);
    if (!ref.mounted) return;
    final working = state.phase == DictPhase.aiFallback;
    if (!working && !state.enrichPending) return;
    state = state.copyWith(
      phase: working ? DictPhase.stopped : state.phase,
      enrichPending: false,
      enrichStopped: state.enrichPending ? true : null,
      clearError: true,
    );
  }

  /// Hides the AI answer on screen (Report → Hide), or shows it again, on
  /// this device. The same answer saved with the word in Saved words is
  /// hidden or shown with it.
  Future<void> setHidden(bool hidden) async {
    final word = state.word;
    final markdown = state.markdown;
    final direction = state.direction;
    if (word == null || markdown == null || direction == null) return;
    state = state.copyWith(hidden: hidden);
    await ref
        .read(savedWordsRepoProvider)
        .setAnswerHidden(
          word,
          direction.name,
          hidden,
          markdown: normalizeAiMarkdown(
            markdown,
            headword: word,
            l10n: ref.read(appLocalizationsProvider),
          ),
        );
  }

  /// Saved words hid or showed the answer saved with [word] ([markdown], as
  /// saved): the same answer on Lookup's page follows, as [setHidden] takes
  /// the saved one along, and so does the same answer on Lookup's
  /// back-stack, which its back arrow shows again.
  void savedAnswerHidden(
    String word,
    String direction,
    String markdown,
    bool hidden,
  ) {
    final l10n = ref.read(appLocalizationsProvider);
    _followSaved((page) {
      final shown = page.markdown;
      if (page.word != word ||
          page.direction?.name != direction ||
          shown == null ||
          normalizeAiMarkdown(shown, headword: word, l10n: l10n) != markdown) {
        return null;
      }
      return page.copyWith(hidden: hidden);
    });
  }

  void clear() {
    _operations.cancel(_lookupKey);
    _history.clear();
    state = const DictState();
  }

  /// The AI fallback's system prompt. Its section headings are always the
  /// English ones [normalizeAiMarkdown] maps to the app's language: the
  /// prompt carries only the word's own languages, never the app's (owner,
  /// 2026-11-26: no implicit user information goes to a model).
  static String _aiPrompt(
    String word, {
    required String headwordLang,
    required String defLang,
  }) =>
      '''
You are an expert lexicographer building a dictionary entry for the headword the user sends. Headword language: $headwordLang. Definition language: $defLang.

Make exactly ONE web_search call using its queries array to fire 4-6 parallel queries covering: definition/meaning, etymology/origin, pronunciation, example sentences, and (when the languages differ) a query in $defLang. Do NOT search again afterward — synthesize from what you get. Never fabricate IPA.

Output ONLY Markdown, in this order (no preamble). The card already displays the headword "$word", so do not repeat it as a standalone opening paragraph:

**Do you mean:** ONLY when the headword looks like a misspelling or a typo. Give up to 3 likely intended words, most likely first, as a single line of `[[word]]` markers separated by ` · ` — JUST THE WORDS, with no reason, no explanation and no commentary. OMIT THIS WHOLE SECTION when the headword is a correctly spelled real word.

**Meaning:**
- *pos.* definition written in $defLang.

CRITICAL — always define THE HEADWORD THE USER TYPED, exactly as typed. Even when you offer a "Do you mean" suggestion, never substitute a suggestion for the headword and never define a suggestion instead: the user may be looking up a genuinely rare, archaic, dialect, technical or foreign word that only looks like a typo. Do NOT add notes such as "this is probably a misspelling of X, so the entry below is for X". If after searching the headword truly has no meaning of its own, say so in one short line under **Meaning:** and leave the suggestions to stand on their own.

**Etymology:** brief origin in $defLang (omit if unknown).

**Examples:**
- A sentence in $headwordLang using the headword.${headwordLang == defLang ? '' : '\n  — translation in $defLang.'}

Cite your sources inline as `[n]` badges — the app turns those into links, so do NOT add a Sources section or a list of URLs at the end.''';
}

final dictionaryControllerProvider =
    NotifierProvider<DictionaryController, DictState>(DictionaryController.new);
