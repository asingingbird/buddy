import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/llm_error.dart';
import '../../domain/llm/llm_stream_event.dart';
import '../../domain/llm/message.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/llm_service.dart';
import '../../services/llm/llm_service_provider.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/settings/title_model_provider.dart';
import '../../services/web/web_fetcher.dart';
import '../../ui/widgets/error_presenter.dart';
import 'scribe_result.dart';

/// Persisted model for Scribe. Any chat model works.
class ScribeModelNotifier extends Notifier<String?> {
  static const _key = 'summarize.model';

  @override
  String? build() {
    Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (v != null) state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final scribeModelProvider = NotifierProvider<ScribeModelNotifier, String?>(
  ScribeModelNotifier.new,
);

/// Scribe operating modes.
enum ScribeMode { summarize, format, rewrite }

/// Rewrite sub-actions (only used when mode == rewrite).
enum RewriteStyle { refine, elaborate, shorten }

enum ScribePhase { idle, working, done, stopped, error }

/// One Scribe card: an input + its transformed output, foldable with a title.
@immutable
class ScribeEntry {
  const ScribeEntry({
    required this.id,
    this.mode = ScribeMode.summarize,
    this.style = RewriteStyle.refine,
    this.input = '',
    this.instruction = '',
    this.output = '',
    this.summary,
    this.modelRef,
    this.hidden = false,
    this.title,
    this.titleEdited = false,
    this.phase = ScribePhase.idle,
    this.status,
    this.error,
    this.llmError,
    this.finishReason,
    this.expanded = true,
  });

  final String id;
  final ScribeMode mode;
  final RewriteStyle style;
  final String input;

  /// Optional extra user instruction appended to the transform (e.g. "shorten
  /// to one line, under 20 words").
  final String instruction;

  /// Markdown for Format/Rewrite. Structured summaries use JSON.
  final String output;
  final SummaryResult? summary;

  /// `providerId/modelId` of the model that wrote the result, named by
  /// Report; null before a run and for results saved before it was recorded.
  final String? modelRef;

  /// The user hid the result on this device (Report → Hide). It stays saved;
  /// Scribe shows a line with Show in its place, and no title is made from it.
  /// A run that produces a new result shows that one.
  final bool hidden;

  String renderedOutput(AppLocalizations l10n) =>
      summary?.toMarkdown(l10n) ?? output;

  /// A short title shown when the card is folded: one the model wrote after
  /// each run, or one the user typed.
  final String? title;

  /// Whether the user named this card. A typed title is a decision, so no
  /// later run writes a generated one over it.
  final bool titleEdited;

  final ScribePhase phase;
  final String? status;
  final String? error;
  final LlmError? llmError;
  final FinishReason? finishReason;
  final bool expanded;

  bool get hasOutput => summary != null || output.trim().isNotEmpty;

  ScribeEntry copyWith({
    ScribeMode? mode,
    RewriteStyle? style,
    String? input,
    String? instruction,
    String? output,
    SummaryResult? summary,
    bool clearSummary = false,
    String? modelRef,
    bool? hidden,
    String? title,
    bool? titleEdited,
    ScribePhase? phase,
    String? status,
    String? error,
    LlmError? llmError,
    FinishReason? finishReason,
    bool? expanded,
    bool clearError = false,
    bool clearStatus = false,
  }) => ScribeEntry(
    id: id,
    mode: mode ?? this.mode,
    style: style ?? this.style,
    input: input ?? this.input,
    instruction: instruction ?? this.instruction,
    output: output ?? this.output,
    summary: clearSummary ? null : (summary ?? this.summary),
    modelRef: modelRef ?? this.modelRef,
    hidden: hidden ?? this.hidden,
    title: title ?? this.title,
    titleEdited: titleEdited ?? this.titleEdited,
    phase: phase ?? this.phase,
    status: clearStatus ? null : (status ?? this.status),
    error: clearError ? null : (error ?? this.error),
    llmError: clearError ? null : (llmError ?? this.llmError),
    finishReason: clearError ? null : (finishReason ?? this.finishReason),
    expanded: expanded ?? this.expanded,
  );

  /// This card with [other]'s result: its output, the model that wrote it and
  /// its Hide. What a stopped or failed run puts back.
  ScribeEntry withResultOf(ScribeEntry other) => ScribeEntry(
    id: id,
    mode: mode,
    style: style,
    input: input,
    instruction: instruction,
    output: other.output,
    summary: other.summary,
    modelRef: other.modelRef,
    hidden: other.hidden,
    title: title,
    titleEdited: titleEdited,
    phase: phase,
    status: status,
    error: error,
    llmError: llmError,
    finishReason: finishReason,
    expanded: expanded,
  );

  /// Serialized form for persisted history (transient phase/status/error
  /// dropped — a restored entry is never mid-flight).
  Map<String, dynamic> toJson() => {
    'id': id,
    'mode': mode.name,
    'style': style.name,
    'input': input,
    if (instruction.isNotEmpty) 'instruction': instruction,
    'output': output,
    if (phase == ScribePhase.stopped) 'stopped': true,
    if (finishReason != null) 'finishReason': finishReason!.name,
    if (summary != null) 'summary': summary!.toJson(),
    if (modelRef != null) 'modelRef': modelRef,
    if (hidden) 'hidden': true,
    if (title != null) 'title': title,
    if (titleEdited) 'titleEdited': true,
    'expanded': expanded,
  };

  factory ScribeEntry.fromJson(Map<String, dynamic> j) => ScribeEntry(
    id:
        (j['id'] as String?) ??
        DateTime.now().microsecondsSinceEpoch.toString(),
    mode: ScribeMode.values.firstWhere(
      (m) => m.name == j['mode'],
      orElse: () => ScribeMode.summarize,
    ),
    style: RewriteStyle.values.firstWhere(
      (s) => s.name == j['style'],
      orElse: () => RewriteStyle.refine,
    ),
    input: (j['input'] as String?) ?? '',
    instruction: (j['instruction'] as String?) ?? '',
    output: (j['output'] as String?) ?? '',
    summary: j['summary'] is Map<String, dynamic>
        ? SummaryResult.fromJson(j['summary'] as Map<String, dynamic>)
        : null,
    modelRef: j['modelRef'] as String?,
    hidden: j['hidden'] == true,
    title: j['title'] as String?,
    titleEdited: j['titleEdited'] == true,
    expanded: (j['expanded'] as bool?) ?? true,
    finishReason: FinishReason.values
        .where((r) => r.name == j['finishReason'])
        .firstOrNull,
    phase: j['finishReason'] == 'length' || j['finishReason'] == 'contentFilter'
        ? ScribePhase.error
        : j['stopped'] == true
        ? ScribePhase.stopped
        : (j['summary'] != null ||
              ((j['output'] as String?) ?? '').trim().isNotEmpty)
        ? ScribePhase.done
        : ScribePhase.idle,
  );
}

@immutable
class ScribeState {
  const ScribeState({this.entries = const []});
  final List<ScribeEntry> entries;

  ScribeState copyWith({List<ScribeEntry>? entries}) =>
      ScribeState(entries: entries ?? this.entries);
}

final _urlRe = RegExp(r'^https?://', caseSensitive: false);

/// The title model always reads a summary's headings in English.
final _english = lookupAppLocalizations(const Locale('en'));

class _ScribeCancellation {
  final llm = LlmCancelToken();
  final fetch = WebFetchCancel();

  void cancel() {
    llm.cancel();
    fetch.cancel();
  }
}

class ScribeController extends Notifier<ScribeState> {
  static const _historyKey = 'scribe.history';

  final _operations = KeyedOperationOwner<(String, bool), _ScribeCancellation>(
    cancel: (handle) => handle.cancel(),
  );
  final _previous = <String, ScribeEntry>{};
  final _removals = PendingListRemovals<ScribeEntry>();
  Timer? _inputSaveTimer;
  List<ScribeEntry>? _pendingInputEntries;
  AppLifecycleListener? _inputLifecycle;
  // The unsaved burst blocks backup/restore until its final write starts;
  // quitting writes it rather than asking about it.
  final _inputActivity = ActivityOwner(Activity.scribe);

  /// Runs and titles, registered so no backup starts mid-write.
  final _activity = ActivityOwner(Activity.scribe);

  /// Completes once the startup restore [build] starts has read the saved
  /// notes and put them in the list ([_isRestored] from then on). No save is
  /// written before: the list holds only what this run made, and would be
  /// written over every saved note (TOOLS-53).
  Future<void> _restored = Future.value();
  bool _isRestored = true;

  /// Saved entries this build can't read (another build's fields, a
  /// hand-edited backup), written back as they were after the notes, so a
  /// save never drops them (TOOLS-54 line 2).
  List<Object?> _unreadable = const [];

  @override
  ScribeState build() {
    ref.onDispose(_operations.cancelAll);
    ref.onDispose(_activity.releaseAll);
    final restored = Completer<void>();
    _restored = restored.future;
    _isRestored = false;
    final repo = ref.read(settingsRepoProvider);
    Future.microtask(() => _restore(repo, restored));
    // Start with one empty, expanded card.
    return ScribeState(entries: [ScribeEntry(id: _newId())]);
  }

  static String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  bool isUrl(String input) => _urlRe.hasMatch(input.trim());

  /// Reads the saved notes into the list, keeping after them the notes this
  /// run made before the read returned; then the saves held back meanwhile
  /// are written, with both (TOOLS-53).
  Future<void> _restore(SettingsRepo repo, Completer<void> done) async {
    try {
      final raw = await repo.getString(_historyKey);
      final (saved, unreadable) = _parseHistory(raw);
      _unreadable = unreadable;
      if (ref.mounted) {
        if (saved.isNotEmpty) {
          state = ScribeState(entries: _withSaved(saved, state.entries));
        }
        if (_pendingInputEntries != null) _pendingInputEntries = state.entries;
      } else if (_pendingInputEntries case final live?) {
        // Closed before the read returned: its held save still keeps both.
        _pendingInputEntries = _withSaved(saved, live);
      }
    } finally {
      _isRestored = true;
      done.complete();
    }
  }

  /// The notes [raw] holds, and apart from them each entry this build can't
  /// read, which hides none of the others (TOOLS-54 line 2).
  static (List<ScribeEntry>, List<Object?>) _parseHistory(String? raw) {
    final saved = <ScribeEntry>[];
    final unreadable = <Object?>[];
    if (raw == null || raw.isEmpty) return (saved, unreadable);
    final Object? list;
    try {
      list = jsonDecode(raw);
    } on FormatException {
      return (saved, unreadable);
    }
    if (list is! List) return (saved, unreadable);
    for (final item in list) {
      try {
        saved.add(ScribeEntry.fromJson(item as Map<String, dynamic>));
      } catch (_) {
        unreadable.add(item);
      }
    }
    return (saved, unreadable);
  }

  /// [saved], then the notes in [live] this run wrote something in before
  /// they were read (text, instructions, a title or a result). An untouched
  /// new note goes, as the saved list takes its place.
  static List<ScribeEntry> _withSaved(
    List<ScribeEntry> saved,
    List<ScribeEntry> live,
  ) {
    if (saved.isEmpty) return live;
    final made = [
      for (final e in live)
        if (e.input.isNotEmpty ||
            e.instruction.isNotEmpty ||
            e.title != null ||
            e.titleEdited ||
            e.hasOutput)
          e,
    ];
    return [
      for (final e in saved)
        if (!made.any((m) => m.id == e.id)) e,
      ...made,
    ];
  }

  String _historyJson(List<ScribeEntry> entries) => jsonEncode([
    for (final e in _removals.including(entries, (e) => e.id))
      if (_previous[e.id] case final prior?)
        e.withResultOf(prior).toJson()
      else
        e.toJson(),
    ..._unreadable,
  ]);

  /// Saves the list. Before the startup restore has read the saved notes,
  /// the save is held as a typing burst's is (Back up waits for it, a quit
  /// writes it) and written once they are in the list (TOOLS-53).
  Future<void> _persist() async {
    _inputSaveTimer?.cancel();
    _inputSaveTimer = null;
    final repo = ref.read(settingsRepoProvider);
    if (!_isRestored) {
      _pendingInputEntries = state.entries;
      _inputActivity.track(true, flush: () => _flushHeld(repo));
      await _flushHeld(repo);
      return;
    }
    _pendingInputEntries = null;
    final save = repo.setString(_historyKey, _historyJson(state.entries));
    _inputActivity.track(false);
    await save;
  }

  /// Writes the list a save holds back: a typing burst's last edit, or a
  /// change made before the restore, which waits for it.
  Future<void> _flushHeld(SettingsRepo repo) async {
    _inputSaveTimer?.cancel();
    _inputSaveTimer = null;
    if (!_isRestored) await _restored;
    final entries = _pendingInputEntries;
    _pendingInputEntries = null;
    final save = entries == null
        ? Future<void>.value()
        : repo.setString(_historyKey, _historyJson(entries));
    // SettingsRepo registers its write synchronously before this releases.
    _inputActivity.track(false);
    await save;
  }

  void _update(
    String id,
    ScribeEntry Function(ScribeEntry) f, {
    bool persist = false,
  }) {
    state = state.copyWith(
      entries: [
        for (final e in state.entries)
          if (e.id == id) f(e) else e,
      ],
    );
    if (persist) unawaited(_persist());
  }

  void addEntry() {
    state = state.copyWith(
      entries: [
        ...state.entries,
        ScribeEntry(id: _newId()),
      ],
    );
    unawaited(_persist());
  }

  void removeEntry(String id) {
    if (_removals.contains(id)) return;
    if (!state.entries.any((e) => e.id == id)) return;
    // A running note comes back from Undo as its Stop leaves it: a Format
    // or Rewrite with its result so far, marked Stopped. A run with nothing
    // of its own yet (a summary shows only once whole) puts back the result
    // it had, as it was: an earlier, finished result is not marked Stopped
    // (owner, 2026-11-18, XC-68.3 A).
    final saved = state.entries.map((e) {
      if (e.id != id || e.phase != ScribePhase.working) return e;
      final prior = _previous[id];
      if (prior == null ||
          e.output != prior.output ||
          e.summary != prior.summary) {
        return e.copyWith(
          phase: ScribePhase.stopped,
          clearStatus: true,
          clearError: true,
        );
      }
      return e
          .withResultOf(prior)
          .copyWith(
            phase: prior.phase == ScribePhase.working
                ? ScribePhase.stopped
                : prior.phase,
            clearStatus: true,
            error: prior.error,
            llmError: prior.llmError,
            finishReason: prior.finishReason,
          );
    }).toList();
    final removal = _removals.detach(id, saved, (e) => e.id);
    _operations.cancel((id, false));
    _operations.cancel((id, true));
    _previous.remove(id);
    final next = state.entries.where((e) => e.id != id).toList();
    state = ScribeState(
      entries: next.isEmpty ? [ScribeEntry(id: _newId())] : next,
    );
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: ref.read(appLocalizationsProvider).historyItemDeleted,
        failureMessage: ref.read(appLocalizationsProvider).removalHistoryFailed,
        restore: () {
          state = state.copyWith(
            entries: _removals.restore(removal, state.entries, (e) => e.id),
          );
        },
        commit: () =>
            _removals.commit(removal, _persist, isActive: () => ref.mounted),
      ),
    );
  }

  /// Hides card [id]'s result on this device (Report → Hide), or shows it
  /// again. It stays saved, in backups too. While the card runs again, the
  /// result a failed run puts back takes the choice too.
  void setHidden(String id, bool hidden) {
    if (_previous[id] case final prior?) {
      _previous[id] = prior.copyWith(hidden: hidden);
    }
    _update(id, (e) => e.copyWith(hidden: hidden), persist: true);
  }

  bool _isHidden(String id) =>
      state.entries.where((e) => e.id == id).firstOrNull?.hidden ?? false;

  void stop(String id) {
    _operations.cancel((id, false));
    _operations.cancel((id, true));
    final previous = _previous.remove(id);
    _update(
      id,
      (entry) => entry.copyWith(
        output: entry.mode == ScribeMode.summarize ? previous?.output : null,
        summary: entry.mode == ScribeMode.summarize ? previous?.summary : null,
        phase: ScribePhase.stopped,
        clearStatus: true,
        clearError: true,
      ),
      persist: true,
    );
  }

  void setInput(String id, String input) {
    _update(id, (e) => e.copyWith(input: input));
    _saveTyping();
  }

  /// Typed like the note, so saved like it (IMP-52).
  void setInstruction(String id, String instruction) {
    _update(id, (e) => e.copyWith(instruction: instruction));
    _saveTyping();
  }

  /// Save the first edit immediately, then coalesce a typing burst. Flush the
  /// last edit on pause, disposal or a quit so an unrun note survives
  /// leaving Buddy.
  void _saveTyping() {
    final repo = ref.read(settingsRepoProvider);
    Future<void> flush() => _flushHeld(repo);

    if (_inputLifecycle == null) {
      _inputLifecycle = AppLifecycleListener(
        onStateChange: (state) {
          if (state != AppLifecycleState.resumed) unawaited(flush());
        },
      );
      ref.onDispose(() {
        _inputLifecycle?.dispose();
        unawaited(flush());
      });
    }
    if (_inputSaveTimer == null) {
      unawaited(_persist());
    } else {
      _inputSaveTimer!.cancel();
      _pendingInputEntries = state.entries;
      // Not work the quit question names: a quit writes it (REG-303 line 24).
      _inputActivity.track(true, flush: flush);
    }
    _inputSaveTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(flush()),
    );
  }

  void setMode(String id, ScribeMode mode) =>
      _update(id, (e) => e.copyWith(mode: mode), persist: true);

  void setStyle(String id, RewriteStyle style) =>
      _update(id, (e) => e.copyWith(style: style), persist: true);

  void toggleExpand(String id) =>
      _update(id, (e) => e.copyWith(expanded: !e.expanded), persist: true);

  /// Names card [id] with the title the user typed. Later runs keep it
  /// instead of writing a generated one over it.
  void rename(String id, String title) => _update(
    id,
    (e) => e.copyWith(title: title.trim(), titleEdited: true),
    persist: true,
  );

  /// Runs the transform for the card [id] using its current input + mode.
  Future<void> run(String id) => _activity.run(() => _run(id));

  Future<void> _run(String id) async {
    final l10n = ref.read(appLocalizationsProvider);

    final entry = state.entries.where((e) => e.id == id).firstOrNull;
    if (entry == null) return;
    final text = entry.input.trim();
    if (text.isEmpty) return;

    final modelRef = ref.read(scribeModelProvider);
    if (modelRef == null || modelRef.isEmpty) {
      _update(
        id,
        (e) =>
            e.copyWith(phase: ScribePhase.error, error: l10n.toolErrorNoModel),
      );
      return;
    }

    final key = (id, false);
    _operations.cancel((id, true));
    final op = _operations.begin(key);
    final handle = _ScribeCancellation();
    _operations.attach(key, op, handle);
    final cancel = handle.llm;
    final previous = _previous[id] ?? entry;
    _previous[id] = previous;
    _update(
      id,
      (e) => e.copyWith(phase: ScribePhase.working, clearError: true),
    );

    final mode = entry.mode;
    try {
      var content = text;
      // Only Summarize fetches a real page for a URL.
      if (mode == ScribeMode.summarize && isUrl(text)) {
        _update(id, (e) => e.copyWith(status: l10n.scribeStatusFetching));
        // Straight from the page's own site, as Markdown. There is no
        // third-party reader any more, so a page that needs JavaScript to show
        // its text may come back nearly empty: that is the error below, which
        // already tells the user to paste the text instead.
        WebPage? page;
        WebFetchException? failure;
        try {
          page = await ref
              .read(webFetcherProvider)
              .fetchPage(text, cancel: handle.fetch);
        } on WebFetchException catch (e) {
          logFetchFailure('scribe', e);
          failure = e;
        }
        if (op.isStale || !ref.mounted) return;
        if (page == null || page.markdown.trim().isEmpty) {
          // The user's proxy failed, not the page: named, with where to fix
          // it (owner, 2026-11-27, SET-51.7 A). Its address comes from the
          // fetcher apart from the message, which the model reads.
          final proxied = proxyFailureNotice(l10n, failure?.proxy);
          _update(
            id,
            (e) => e.copyWith(
              phase: ScribePhase.error,
              clearStatus: true,
              error: proxied?.message ?? l10n.scribeErrorFetchFailed,
            ),
          );
          _previous.remove(id);
          return;
        }
        content = 'URL: $text\nTitle: ${page.title}\n\n${page.markdown}';
        _update(id, (e) => e.copyWith(status: l10n.scribeStatusWorking));
      }

      final buf = StringBuffer();
      FinishReason? finishReason;
      final isUrlInput = mode == ScribeMode.summarize && isUrl(text);
      final basePrompt = _promptFor(mode, entry.style, isUrlInput);
      final extra = entry.instruction.trim();
      final systemPrompt = extra.isEmpty
          ? basePrompt
          : '$basePrompt\n\nAdditional user instructions (follow these): $extra';
      await for (final e
          in ref
              .read(llmServiceProvider)
              .chat(
                ChatTurnRequest(
                  modelRef: modelRef,
                  messages: [
                    Message(role: Role.system, parts: [TextPart(systemPrompt)]),
                    Message(role: Role.user, parts: [TextPart(content)]),
                  ],
                ),
                cancel: cancel,
              )) {
        if (op.isStale || !ref.mounted) return;
        switch (e) {
          case TextDelta(:final text):
            if (text.isEmpty) continue;
            buf.write(text);
            // Stream non-summarize output live (plain markdown).
            if (mode != ScribeMode.summarize) {
              _update(
                id,
                (x) => x.copyWith(
                  output: buf.toString(),
                  clearSummary: true,
                  modelRef: modelRef,
                  hidden: false,
                ),
              );
            }
          case StreamError(:final error):
            throw error;
          case StreamDone(:final reason):
            finishReason = reason;
          default:
            break;
        }
      }
      if (op.isStale || !ref.mounted) return;

      final output = buf.toString().trim();
      final summary = mode == ScribeMode.summarize
          ? _parseSummary(output)
          : null;
      final useful = mode == ScribeMode.summarize
          ? summary != null && !summary.isEmpty
          : output.isNotEmpty;
      if (!useful) {
        // The kept result, with any Show or Hide given while this ran.
        final prior = _previous.remove(id) ?? previous;
        _update(
          id,
          (e) => e
              .withResultOf(prior)
              .copyWith(
                phase: ScribePhase.error,
                clearStatus: true,
                // The warning describes this attempt, not the retained result.
                error: finishReason == FinishReason.length
                    ? l10n.chatReplyLimit
                    : finishReason == FinishReason.contentFilter
                    ? l10n.chatReplySafety
                    : mode == ScribeMode.summarize
                    ? l10n.scribeErrorNoSummary
                    : l10n.scribeErrorNoOutput,
                finishReason: prior.finishReason,
              ),
          persist: true,
        );
        return;
      }
      final incomplete =
          finishReason == FinishReason.length ||
          finishReason == FinishReason.contentFilter;

      _previous.remove(id);
      _update(
        id,
        (e) => e.copyWith(
          phase: incomplete ? ScribePhase.error : ScribePhase.done,
          finishReason: incomplete ? finishReason : null,
          output: mode == ScribeMode.summarize ? '' : output,
          summary: summary,
          clearSummary: summary == null,
          modelRef: modelRef,
          hidden: false,
          clearStatus: true,
        ),
        persist: true,
      );

      // Generate a short title for the folded state (best-effort, async),
      // unless the user has named the card. A summary goes under English
      // headings whatever the app's language, which the model isn't told
      // (owner, 2026-11-26; DATA-64 line 3); the card shows the app's.
      if (!entry.titleEdited) {
        unawaited(
          _generateTitle(
            id,
            modelRef,
            mode,
            text,
            summary?.toMarkdown(_english) ?? output,
          ),
        );
      }
    } catch (e, s) {
      if (op.isStale || !ref.mounted) return;
      // Cancelled outside its Stop (its model or provider removed): what
      // Stop leaves, not an empty error (XC-68 line 1).
      if (e is LlmError && e.kind == LlmErrorKind.cancelled) {
        stop(id);
        return;
      }
      AppLog.error('scribe', 'run failed (mode=$mode)', e, s);
      final prior = _previous.remove(id) ?? previous;
      _update(
        id,
        (x) => x
            .withResultOf(prior)
            .copyWith(
              phase: ScribePhase.error,
              clearStatus: true,
              llmError: e is LlmError ? e : null,
              error: describeError(l10n, e, context: ErrorContext.tool),
            ),
      );
    } finally {
      if (op.isCurrent && ref.mounted) {
        final prior = _previous.remove(id);
        if (prior != null) {
          _update(id, (e) => e.withResultOf(prior));
        }
      }
      _operations.release(key, op);
    }
  }

  /// Asks the model for a concise (≤6-word) title summarizing the card, used as
  /// the folded label. Failure is silent (the card keeps its previous title,
  /// or "New note"). Never written over a title the user typed, including
  /// one typed while this request was out.
  /// It starts by itself after a run, so it waits for a running backup.
  Future<void> _generateTitle(
    String id,
    String modelRef,
    ScribeMode mode,
    String input,
    String output,
  ) => _activity.run(
    () => _title(id, modelRef, mode, input, output),
    automatic: true,
  );

  Future<void> _title(
    String id,
    String modelRef,
    ScribeMode mode,
    String input,
    String output,
  ) async {
    final key = (id, true);
    final op = _operations.begin(key);
    final handle = _ScribeCancellation();
    _operations.attach(key, op, handle);
    try {
      final titleModel = await sessionTitleModel(
        ref.read(settingsRepoProvider),
        providers: ref.read(providerRepoProvider),
        fallback: modelRef,
      );
      if (op.isStale || !ref.mounted || titleModel == null) return;
      // A hidden result (Report → Hide) is never sent to name the card.
      if (_isHidden(id)) return;
      final buf = StringBuffer();
      await for (final e
          in ref
              .read(llmServiceProvider)
              .chat(
                ChatTurnRequest(
                  modelRef: titleModel,
                  messages: [
                    const Message(
                      role: Role.system,
                      parts: [
                        TextPart(
                          'Generate a concise title (3-6 words, no quotes, no '
                          'punctuation at the end) for the following content. '
                          'Reply with ONLY the title.',
                        ),
                      ],
                    ),
                    Message(
                      role: Role.user,
                      parts: [
                        TextPart(
                          output.length > 1200
                              ? output.substring(0, 1200)
                              : output,
                        ),
                      ],
                    ),
                  ],
                ),
                cancel: handle.llm,
              )) {
        if (op.isStale || !ref.mounted) return;
        if (e is StreamError) throw e.error;
        if (e is TextDelta) buf.write(e.text);
      }
      // Hidden while the title request was out: the card keeps its name.
      if (op.isStale || !ref.mounted || _isHidden(id)) return;
      final title = buf.toString().trim().replaceAll('"', '').split('\n').first;
      if (title.isNotEmpty) {
        _update(
          id,
          (x) => x.titleEdited ? x : x.copyWith(title: title),
          persist: true,
        );
      }
    } catch (_) {
      // ignore — folded label falls back to input preview
    } finally {
      _operations.release(key, op);
    }
  }

  static String _promptFor(ScribeMode mode, RewriteStyle style, bool url) {
    switch (mode) {
      case ScribeMode.summarize:
        return _summarizePrompt(url);
      case ScribeMode.format:
        return '''
You are a careful editor. Clean up and format the user's text into well-structured, readable Markdown.
- Fix grammar, spelling, punctuation, and spacing.
- Organize into headings, bullet lists, and short paragraphs where appropriate.
- Preserve the original meaning, facts, and language — do NOT add new information or change the intent.
- Do not summarize or shorten; keep all the content, just make it clean and well-formatted.
Return ONLY the formatted Markdown, no commentary, no code fence.''';
      case ScribeMode.rewrite:
        final instruction = switch (style) {
          RewriteStyle.refine =>
            'Rewrite the text to be clearer, smoother, and more polished, keeping the same meaning, length, and language.',
          RewriteStyle.elaborate =>
            'Expand and elaborate the text with more detail, explanation, and helpful context, keeping the same meaning and language.',
          RewriteStyle.shorten =>
            'Make the text significantly more concise while preserving the key meaning and the same language.',
        };
        return '''
You are a skilled writing assistant. $instruction
Do NOT invent facts. Keep the author's voice. Return ONLY the rewritten text as Markdown, no commentary, no code fence.''';
    }
  }

  static String _summarizePrompt(bool url) =>
      '''
You summarize content into a structured brief.
Write all values in the language of the content, preserving its language.
${url ? 'The user provides a web page (its URL, title, and extracted text). Summarize the page.' : 'The user provides text to summarize directly.'}
Return ONLY a JSON object, no prose:
{
  "title": "<short title of the content>",
  "tldr": "<2-3 sentence summary>",
  "key_points": ["point 1", "point 2", "..."],
  "action_items": ["actionable takeaway", "..."],
  "sources": [${url ? '{"title": "...", "url": "https://..."}' : ''}]
}
Include "action_items" only if the content implies concrete actions; otherwise use an empty array. ${url ? 'Set "sources" to the provided URL.' : 'Omit "sources".'} Be concise and faithful — do not invent facts.''';

  @visibleForTesting
  static SummaryResult? parseSummary(String raw) => _parseSummary(raw);

  static SummaryResult? _parseSummary(String raw) {
    final start = raw.indexOf('{');
    if (start < 0) return null;
    var depth = 0;
    var inStr = false;
    var escaped = false;
    for (var i = start; i < raw.length; i++) {
      final c = raw[i];
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          inStr = false;
        }
        continue;
      }
      if (c == '"') {
        inStr = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) {
          try {
            final decoded = jsonDecode(raw.substring(start, i + 1));
            if (decoded is! Map<String, dynamic>) return null;
            return SummaryResult.fromJson(decoded);
          } catch (_) {
            return null;
          }
        }
      }
    }
    return null;
  }
}

final scribeControllerProvider =
    NotifierProvider<ScribeController, ScribeState>(ScribeController.new);
