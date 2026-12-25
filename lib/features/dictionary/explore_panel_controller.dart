import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm.dart';
import '../../services/dictionary/recent_lookup_retention.dart';
import '../../services/llm/llm_service.dart';
import '../../services/llm/llm_service_provider.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/settings/app_localizations_provider.dart';
import 'dictionary_request_owner.dart';

/// Recent dictionary lookups, newest first — the Explore panel's shortcuts.
///
/// Persisted (so it survives a restart) and capped: this is a "jump back to what
/// I was just reading" list, not a full history.
///
/// A word can be pinned, reordered and removed in the shared pill editor
/// (owner, 2026-11-20), as Weather's Recently used places can: pinned words
/// come first, in their order, and never lose a slot to the cap; the others
/// fill the slots left, newest first, and the word just looked up always
/// shows ([retainRecentLookups]).
class RecentLookupsController extends Notifier<List<String>> {
  static const _key = 'dictionary.recentLookups';
  static const _pinnedKey = 'dictionary.recentLookups.pinned';

  /// The pinned words' keys ([recentLookupKey]), in their order.
  List<String> _pinned = const [];
  final _removals = PendingListRemovals<String>(newestFirst: true);
  final _pinRemovals = PendingListRemovals<String>();

  /// Completes once the persisted list has been read. [add] awaits it so a
  /// lookup recorded during startup isn't clobbered when the load lands (that
  /// race dropped entries).
  Future<void>? _loading;

  bool isPinned(String word) => _pinned.contains(recentLookupKey(word));

  @override
  List<String> build() {
    _loading = _load();
    return const [];
  }

  Future<void> _load() async {
    final settings = ref.read(settingsRepoProvider);
    final pinned = await settings.getString(_pinnedKey);
    final raw = await settings.getString(_key);
    if (!ref.mounted) return;
    if (pinned != null && pinned.isNotEmpty) {
      try {
        _pinned = (jsonDecode(pinned) as List).whereType<String>().toList();
      } catch (_) {
        _pinned = const [];
      }
    }
    var list = const <String>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        list = (jsonDecode(raw) as List).whereType<String>().toList();
      } catch (_) {
        // Corrupt value is not worth surfacing — start empty.
      }
    }
    // Don't overwrite words recorded while this read was in flight: merge,
    // keeping the newer (in-memory) ones first.
    final seen = <String>{for (final w in state) recentLookupKey(w)};
    state = _arrange([
      ...state,
      for (final w in list)
        if (seen.add(recentLookupKey(w))) w,
    ]);
  }

  /// Pinned words first, then the rest, trimmed to the cap; pins naming a
  /// word no longer listed are dropped.
  List<String> _arrange(List<String> words) {
    final (kept, pins) = retainRecentLookups(words, _pinned);
    _pinned = pins;
    return kept;
  }

  /// Records [word] as the most recent lookup (de-duplicated, case-insensitive).
  /// A pinned word keeps its place among the pins.
  Future<void> add(String word) async {
    final term = word.trim();
    if (term.isEmpty) return;
    await _loading; // ensure the persisted list is in state first
    if (!ref.mounted) return;
    final key = recentLookupKey(term);
    // Looking a removed word up again re-adds it without its old pin.
    if (_removals.contains(key)) {
      _removals.forget(key);
      _pinRemovals.forget(key);
    }
    state = _arrange([
      term,
      for (final w in state)
        if (recentLookupKey(w) != key) w,
    ]);
    await _persist();
  }

  /// Pins or unpins [word]. A new pin goes to the end of the pinned words; an
  /// unpinned word becomes the first of the others, and says Unpinned with
  /// Undo, as every unpin does (REG-156).
  Future<void> togglePin(String word) async {
    await _loading;
    if (!ref.mounted) return;
    final key = recentLookupKey(word);
    if (!state.any((w) => recentLookupKey(w) == key)) return;
    final wasPinned = _pinned.contains(key);
    final removal = wasPinned
        ? _pinRemovals.detach(key, _pinned, (k) => k)
        : null;
    _pinned = wasPinned
        ? [
            for (final k in _pinned)
              if (k != key) k,
          ]
        : [..._pinned, key];
    final current = state.firstWhere((w) => recentLookupKey(w) == key);
    final others = state.where((w) => recentLookupKey(w) != key).toList();
    state = _arrange(wasPinned ? [current, ...others] : state);
    if (removal == null) {
      _pinRemovals.forget(key);
      await _persist();
      return;
    }
    final l10n = ref.read(appLocalizationsProvider);
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: l10n.removalItemUnpinned,
        failureMessage: l10n.removalWordUnpinFailed,
        restore: () {
          _pinned = _pinRemovals.restore(removal, _pinned, (k) => k);
          state = _arrange(state);
        },
        commit: () =>
            _pinRemovals.commit(removal, _persist, isActive: () => ref.mounted),
      ),
    );
  }

  /// Removes [word], saying Removed with Undo for eight seconds.
  Future<void> remove(String word) async {
    await _loading;
    if (!ref.mounted) return;
    final key = recentLookupKey(word);
    if (_removals.contains(key) ||
        !state.any((w) => recentLookupKey(w) == key)) {
      return;
    }
    final removal = _removals.detach(key, state, recentLookupKey);
    final pinRemoval = _pinned.contains(key)
        ? _pinRemovals.detach(key, _pinned, (k) => k)
        : null;
    _pinned = [
      for (final k in _pinned)
        if (k != key) k,
    ];
    state = state.where((w) => recentLookupKey(w) != key).toList();
    final l10n = ref.read(appLocalizationsProvider);
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: l10n.removalItemRemoved,
        failureMessage: l10n.removalWordFailed,
        restore: () {
          if (pinRemoval != null) {
            _pinned = _pinRemovals.restore(pinRemoval, _pinned, (k) => k);
          }
          state = _arrange(_removals.restore(removal, state, recentLookupKey));
        },
        commit: () => _removals.commit(removal, () async {
          if (pinRemoval != null && pinRemoval.isPending) {
            await _pinRemovals.commit(
              pinRemoval,
              _persist,
              isActive: () => ref.mounted,
            );
          } else {
            await _persist();
          }
        }, isActive: () => ref.mounted),
      ),
    );
  }

  /// Puts the words in [order] (word keys, the pinned first), as the editor
  /// reports a drag or a move.
  Future<void> reorder(List<String> order) async {
    await _loading;
    if (!ref.mounted) return;
    final byKey = {for (final w in state) recentLookupKey(w): w};
    final next = [
      for (final key in order) ?byKey[key],
      for (final w in state)
        if (!order.contains(recentLookupKey(w))) w,
    ];
    _pinned = [
      for (final w in next)
        if (_pinned.contains(recentLookupKey(w))) recentLookupKey(w),
    ];
    state = _arrange(next);
    await _persist();
  }

  Future<void> clear() async {
    await _loading;
    state = const [];
    _pinned = const [];
    await _persist();
  }

  Future<void> _persist() async {
    final settings = ref.read(settingsRepoProvider);
    await settings.setString(
      _key,
      jsonEncode(_removals.including(state, recentLookupKey)),
    );
    await settings.setString(
      _pinnedKey,
      jsonEncode(_pinRemovals.including(_pinned, (k) => k)),
    );
  }
}

final recentLookupsProvider =
    NotifierProvider<RecentLookupsController, List<String>>(
      RecentLookupsController.new,
    );

/// A bilingual example sentence for the Explore panel, generated once per local
/// day by the LOOKUP tool's model — the same one that answers a word lookup,
/// since this is the same job. Null while loading or when that model is unset.
/// A quotation for the day: the English line, its Chinese translation, and
/// who said or wrote it and where.
class DailySentence {
  const DailySentence({
    required this.en,
    required this.zh,
    this.author = '',
    this.source = '',
    this.modelRef,
    this.hidden = false,
  });
  final String en;
  final String zh;

  /// The person the line is by ("Marcus Aurelius", "Nora Ephron").
  final String author;

  /// The work it comes from ("Meditations", "When Harry Met Sally"), with its
  /// kind if that helps ("film, 1989").
  final String source;

  /// `providerId/modelId` of the model that wrote it, named by Report; null
  /// for a sentence stored before it was recorded.
  final String? modelRef;

  /// The user hid it on this device (Report → Hide): the card shows a line
  /// with Show in its place. A new sentence shows.
  final bool hidden;

  DailySentence copyWith({bool? hidden}) => DailySentence(
    en: en,
    zh: zh,
    author: author,
    source: source,
    modelRef: modelRef,
    hidden: hidden ?? this.hidden,
  );

  Map<String, dynamic> toJson() => {
    'en': en,
    'zh': zh,
    'author': author,
    'source': source,
    if (modelRef != null) 'modelRef': modelRef,
    if (hidden) 'hidden': true,
  };

  static DailySentence? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final en = raw['en'], zh = raw['zh'];
    if (en is! String || zh is! String || en.trim().isEmpty) return null;
    final author = raw['author'], source = raw['source'];
    final modelRef = raw['modelRef'];
    return DailySentence(
      en: en.trim(),
      zh: zh.trim(),
      author: author is String ? author.trim() : '',
      source: source is String ? source.trim() : '',
      modelRef: modelRef is String ? modelRef : null,
      hidden: raw['hidden'] == true,
    );
  }

  /// Folds case, quotes and punctuation, so the same line is recognised
  /// however the model types it.
  String get dedupeKey =>
      en.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
}

/// Why there's no sentence, so the card can say something accurate instead of
/// blaming configuration for what was actually a failed call.
enum DailySentenceMiss { noModel, failed, disabled, stopped }

/// Generates + caches the sentence of the day.
///
/// Uses the LOOKUP tool's model: the quote is a piece of language learning,
/// the same job that model was chosen for.
///
/// Cached per LOCAL day so opening the tool repeatedly doesn't re-bill it.
/// Best-effort throughout: any failure leaves the panel without a sentence
/// rather than showing an error, since this is decoration, not function.
class DailySentenceController extends AsyncNotifier<DailySentence?> {
  static const _key = 'dictionary.dailySentence';
  static const _kLookupModel = 'dictionary.model';
  static const _kEnabled = 'dictionary.dailySentence.enabled';

  /// Whether the card may generate at all. On by default; off means no
  /// model call is made, not even from a cached day rolling over.
  bool enabled = true;

  /// Generations, registered so no backup starts mid-write.
  final _activity = ActivityOwner(Activity.dictionary);

  /// Turns the sentence of the day on or off. Turning it off stops any
  /// generation in flight; turning it on fetches one as on first open.
  Future<void> setEnabled(bool value) async {
    enabled = value;
    if (!value) {
      // Synchronously, before the write below: a build or refresh waiting
      // on its own reads must find itself superseded when it resumes.
      _operations.cancel(_runKey);
      _cachedDay = null;
    }
    await ref.read(settingsRepoProvider).setBool(_kEnabled, value);
    if (!ref.mounted || enabled != value) return;
    if (value) {
      ref.invalidateSelf();
      return;
    }
    // Off at once: no error or Retry left from a failed fetch, and the card
    // built again even when the state already was no sentence (after a
    // failure, or a Stop with none shown), since it reads the switch, the
    // miss and the error only as it builds (owner, 2026-11-28, TOOLS-51.3
    // A).
    miss = DailySentenceMiss.disabled;
    error = null;
    state = const AsyncValue.data(null);
    ref.notifyListeners();
  }

  /// Set when [build]/[refresh] produced nothing, so the UI can tell "you have
  /// no model for this" apart from "the call failed".
  DailySentenceMiss? miss;

  /// The LOCAL wall-clock day the cached sentence belongs to, so a rollover is
  /// detected without re-reading settings.
  String? _cachedDay;
  static const _runKey = 'dailySentence';
  late DictionaryRequestOwner _operations;
  Object? error;
  DailySentence? _lastSentence;

  /// The clock the day is read from; a test moves it past midnight.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static String _today() {
    final d = now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// Regenerates if the LOCAL day has rolled over since the cached sentence.
  ///
  /// [build] only runs once per provider lifetime, so an app left open past
  /// local midnight would otherwise keep yesterday's sentence forever. The panel
  /// calls this when it appears.
  Future<void> ensureFresh() async {
    if (!enabled || _cachedDay == null || _cachedDay == _today()) return;
    // Once per rollover: the card calls this on every build, and the
    // rebuild below sets the day again only if it produces a sentence.
    _cachedDay = null;
    ref.invalidateSelf(); // re-runs build(), which sees the new day
  }

  @override
  Future<DailySentence?> build() async {
    _operations = ref.read(dictionaryRequestOwnerProvider);
    ref.onDispose(() => _operations.cancel(_runKey));
    ref.onDispose(_activity.releaseAll);
    final op = _operations.begin(_runKey);
    error = null;
    try {
      final settings = ref.read(settingsRepoProvider);
      final today = _today();
      final stored = await settings.getBool(_kEnabled) ?? true;
      // Superseded (switched off, refreshed, reloaded): whoever did that owns
      // the switch and the outcome now.
      if (op.isStale || !ref.mounted) return null;
      enabled = stored;
      if (!enabled) {
        miss = DailySentenceMiss.disabled;
        return null;
      }

      // Same local day → reuse; the sentence is meant to be stable all day.
      final raw = await settings.getString(_key);
      if (op.isStale || !ref.mounted) return null;
      if (raw != null && raw.isNotEmpty) {
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          if (map['day'] == today) {
            final cached = DailySentence.fromJson(map['sentence']);
            if (cached != null) {
              _cachedDay = today;
              _lastSentence = cached;
              return cached;
            }
          }
        } catch (_) {
          /* fall through and regenerate */
        }
      }

      final modelRef = await settings.getString(_kLookupModel);
      if (op.isStale || !ref.mounted) return null;
      if (modelRef == null || modelRef.isEmpty) {
        miss = DailySentenceMiss.noModel;
        return null;
      }

      final sentence = await _generate(modelRef, op);
      if (op.isStale || !ref.mounted) return null;
      if (sentence == null) {
        miss = DailySentenceMiss.failed;
        return null;
      }
      miss = null;
      _cachedDay = today;
      await settings.setString(
        _key,
        jsonEncode({'day': today, 'sentence': sentence.toJson()}),
      );
      if (op.isStale || !ref.mounted) return null;
      await _remember(sentence, op);
      if (op.isStale || !ref.mounted) return null;
      _lastSentence = sentence;
      return sentence;
    } catch (failure, stack) {
      if (op.isStale || !ref.mounted) return null;
      AppLog.error('dictionary', 'daily sentence failed', failure, stack);
      error = failure;
      miss = DailySentenceMiss.failed;
      return null;
    } finally {
      _operations.release(_runKey, op);
    }
  }

  /// Kinds of work the quotation comes from. One is picked at random per call
  /// and named in the prompt, with one [_moods] and one [_themes] entry:
  /// naming a single kind, mood and theme pushes the model off the handful of
  /// lines it would otherwise return every time, and the combinations give
  /// thousands of starting points.
  ///
  /// Only kinds that are written to be kept. Film and TV dialogue, cookbooks
  /// and travel writing mostly gave plain lines that only made sense in their
  /// scene ("Be curious, not judgmental.").
  static const _kinds = <String>[
    'a poem',
    'a novel',
    'a classic of world literature in translation',
    'an essay',
    'a memoir or autobiography',
    'a collection of letters or a diary',
    'a work of philosophy',
    'a classic of Chinese philosophy or poetry, such as the Analects, the Tao '
        'Te Ching, Zhuangzi or a Tang or Song poem',
    'a book of popular science',
    'a scientist\'s or inventor\'s writing or lecture',
    'an artist\'s, musician\'s or architect\'s writing',
    'a children\'s classic',
    'a speech about science, learning or the arts',
    'a proverb or old saying from any culture',
  ];

  /// What the line should do for the reader.
  static const _moods = <String>[
    'beautiful and lyrical, a pleasure to read aloud',
    'inspiring, the kind of line that makes someone stand up straighter',
    'eye-opening, showing something familiar in a new light',
    'healing and comforting, for someone having a hard day',
    'wise, an old truth about how to live',
  ];

  static const _themes = <String>[
    'curiosity and learning',
    'friendship',
    'love and family',
    'courage',
    'patience and persistence',
    'failure and starting again',
    'kindness',
    'paying attention to small things',
    'nature and the seasons',
    'the sea, the sky and the stars',
    'work and craft',
    'creativity and imagination',
    'memory',
    'change and growing up',
    'solitude and quiet',
    'uncertainty and taking chances',
    'reading and words',
    'music and art',
    'science and wonder',
    'simple happiness',
    'hope',
    'journeys',
    'habits and discipline',
    'time and how to spend it',
    'gratitude',
    'loss and healing',
    'accepting yourself',
    'simplicity',
  ];

  /// The shortest English line accepted. The prompt asks for 12 or more; a
  /// little slack covers a model that counts differently, while a slogan or
  /// a fragment is still sent back for another try.
  static const _minWords = 10;

  /// The last 365 lines shown, newest last. Their texts are also given to the
  /// model as lines to avoid; manual refreshes count towards the same limit.
  static const _kHistory = 'dictionary.dailySentence.history';
  static const _historyMax = 365;

  /// How many recent lines are named in the prompt; the rest are still
  /// refused after the fact by [_isRepeat].
  static const _promptAvoidMax = 40;

  Future<List<String>> _history() async {
    final raw = await ref.read(settingsRepoProvider).getString(_kHistory);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          if (e is String) e,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _remember(DailySentence s, OperationTicket op) async {
    final settings = ref.read(settingsRepoProvider);
    final history = [...await _history(), s.en];
    if (op.isStale || !ref.mounted) return;
    final kept = history.length > _historyMax
        ? history.sublist(history.length - _historyMax)
        : history;
    await settings.setString(_kHistory, jsonEncode(kept));
  }

  static bool _isRepeat(DailySentence s, List<String> history) {
    final key = s.dedupeKey;
    return history.any(
      (shown) =>
          DailySentence(en: shown, zh: '').dedupeKey == key ||
          shown.trim().toLowerCase() == s.en.trim().toLowerCase(),
    );
  }

  /// Asks the lookup tool's model for one real quotation, with its source and
  /// Chinese translation. Strict JSON keeps parsing trivial; anything
  /// unparseable, unsourced or already shown is dropped and tried once more.
  /// Opening the panel starts it by itself, so it waits for a running backup.
  Future<DailySentence?> _generate(String modelRef, OperationTicket op) =>
      _activity.run(() => _ask(modelRef, op), automatic: true);

  Future<DailySentence?> _ask(String modelRef, OperationTicket op) async {
    final attemptTimeout = ref.read(dailySentenceAttemptTimeoutProvider);
    final llm = ref.read(llmServiceProvider);
    final random = Random();
    final history = await _history();
    if (op.isStale || !ref.mounted) return null;
    final avoid = history.length > _promptAvoidMax
        ? history.sublist(history.length - _promptAvoidMax)
        : history;
    // A varying seed as well: the same prompt otherwise tends to return the
    // same handful of famous lines.
    final seed = DateTime.now().microsecondsSinceEpoch % 100000;
    final kind = _kinds[random.nextInt(_kinds.length)];
    final mood = _moods[random.nextInt(_moods.length)];
    final theme = _themes[random.nextInt(_themes.length)];
    Future<({DailySentence? sentence, bool retryable})> attempt(
      ReasoningEffort? reasoning,
    ) async {
      if (op.isStale || !ref.mounted) return (sentence: null, retryable: false);
      final stopwatch = Stopwatch()..start();
      final cancel = LlmCancelToken();
      _operations.attach(_runKey, op, cancel);
      var timedOut = false;
      AppLog.log(
        'dictionary',
        'daily sentence attempt start model=$modelRef '
            'reasoning=${reasoning?.name ?? 'provider-default'} '
            'timeoutSec=${attemptTimeout.inSeconds}',
      );
      Future<
        ({String out, LlmError? failure, int events, FinishReason? finish})
      >
      consume() async {
        var out = '';
        LlmError? failure;
        var eventCount = 0;
        var firstEventLogged = false;
        FinishReason? finishReason;
        await for (final e in llm.chat(
          ChatTurnRequest(
            modelRef: modelRef,
            // Anthropic extended thinking requires at least 1,024
            // budget tokens below max_tokens; 1,536 leaves room for
            // both that budget and the short JSON response.
            maxOutputTokens: 1536,
            reasoning: reasoning,
            messages: [
              Message(
                role: Role.user,
                parts: [
                  TextPart(
                    dailySentencePrompt(
                      kind: kind,
                      mood: mood,
                      theme: theme,
                      avoid: avoid,
                      seed: seed,
                    ),
                  ),
                ],
              ),
            ],
          ),
          cancel: cancel,
        )) {
          if (op.isStale || cancel.isCancelled || !ref.mounted) {
            return (out: '', failure: null, events: 0, finish: null);
          }
          eventCount++;
          if (!firstEventLogged) {
            firstEventLogged = true;
            AppLog.log(
              'dictionary',
              'daily sentence first event type=${e.runtimeType} '
                  'elapsedMs=${stopwatch.elapsedMilliseconds}',
            );
          }
          if (e is TextDelta) out += e.text;
          if (e is StreamError) {
            failure = e.error;
            break;
          }
          if (e is StreamDone) {
            finishReason = e.reason;
            break;
          }
        }
        return (
          out: out,
          failure: failure,
          events: eventCount,
          finish: finishReason,
        );
      }

      late ({String out, LlmError? failure, int events, FinishReason? finish})
      result;
      try {
        result = await consume().timeout(
          attemptTimeout,
          onTimeout: () {
            timedOut = true;
            cancel.cancel();
            return (out: '', failure: null, events: 0, finish: null);
          },
        );
      } finally {
        cancel.cancel();
      }
      if (op.isStale || !ref.mounted) {
        return (sentence: null, retryable: false);
      }
      AppLog.log(
        'dictionary',
        'daily sentence stream closed events=${result.events} '
            'chars=${result.out.length} '
            'finish=${result.finish?.name ?? 'none'} '
            'elapsedMs=${stopwatch.elapsedMilliseconds} '
            'cancelled=${cancel.isCancelled}',
      );
      if (timedOut) {
        error = TimeoutException('daily sentence', attemptTimeout);
        AppLog.log(
          'dictionary',
          'daily sentence attempt timed out after '
              '${attemptTimeout.inSeconds}s',
        );
        return (sentence: null, retryable: false);
      }
      if (result.failure != null) {
        error = result.failure;
        AppLog.log(
          'dictionary',
          'daily sentence stream failed: ${result.failure}',
        );
        return (sentence: null, retryable: false);
      }
      var parsed = _parse(result.out, modelRef: modelRef);
      if (parsed != null && _isRepeat(parsed, history)) {
        AppLog.log('dictionary', 'daily sentence was shown before; retrying');
        parsed = null;
      }
      if (parsed == null) {
        // Lazy: this dumps the model's full raw output, which is only worth
        // trimming and formatting when a debug build is actually logging.
        AppLog.logLazy(
          'dictionary',
          () =>
              'daily sentence unparseable (${result.out.length} chars): '
              '${result.out.trim()}',
        );
      }
      AppLog.log(
        'dictionary',
        'daily sentence attempt complete parsed=${parsed != null} '
            'retryable=${parsed == null} elapsedMs=${stopwatch.elapsedMilliseconds}',
      );
      return (sentence: parsed, retryable: parsed == null);
    }

    try {
      final first = await attempt(ReasoningEffort.minimal);
      if (first.sentence != null || !first.retryable) return first.sentence;
      // A reasoning model may consume the whole output allowance internally and
      // emit no answer text. Retry once with the provider's default reasoning
      // instead of repeating the identical empty request.
      AppLog.log(
        'dictionary',
        'daily sentence retrying with provider-default reasoning',
      );
      final second = await attempt(null);
      AppLog.log(
        'dictionary',
        'daily sentence generation finished success=${second.sentence != null}',
      );
      return second.sentence;
    } catch (e, st) {
      if (op.isStale || !ref.mounted) return null;
      error = e;
      // Log it: silently swallowing made a failed call look like "no model
      // configured", which sent the user to Settings for nothing.
      AppLog.error('dictionary', 'daily sentence call failed', e, st);
      return null;
    }
  }

  /// Extracts the JSON object even if the model wrapped it in prose/fences.
  /// A quotation without both an author and a source is refused: the line has
  /// to be attributable, and a model asked to cite is told to answer
  /// `{"none":true}` rather than invent one. So is one shorter than
  /// [_minWords]: a slogan or fragment is what the prompt rules out, and a
  /// second attempt usually returns a whole thought. The sentence records
  /// [modelRef] as its writer, and is shown; the reply can't set either.
  static DailySentence? _parse(String raw, {required String modelRef}) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final s = DailySentence.fromJson(
        jsonDecode(raw.substring(start, end + 1)) as Map<String, dynamic>,
      );
      if (s == null || s.author.isEmpty || s.source.isEmpty) return null;
      final words = s.en.split(RegExp(r'\s+')).length;
      if (words < _minWords) {
        AppLog.log('dictionary', 'daily sentence too short ($words words)');
        return null;
      }
      return DailySentence(
        en: s.en,
        zh: s.zh,
        author: s.author,
        source: s.source,
        modelRef: modelRef,
      );
    } catch (_) {
      return null;
    }
  }

  /// Forces a new sentence now (ignores today's cache).
  Future<void> refresh() async {
    if (!enabled) return;
    final op = _operations.begin(_runKey);
    error = null;
    try {
      state = const AsyncValue.loading();
      final settings = ref.read(settingsRepoProvider);
      final modelRef = await settings.getString(_kLookupModel);
      if (op.isStale || !ref.mounted) return;
      if (modelRef == null || modelRef.isEmpty) {
        miss = DailySentenceMiss.noModel;
        state = const AsyncValue.data(null);
        return;
      }
      final s = await _generate(modelRef, op);
      if (op.isStale || !ref.mounted) return;
      miss = s == null ? DailySentenceMiss.failed : null;
      if (s != null) {
        final today = _today();
        _cachedDay = today;
        await settings.setString(
          _key,
          jsonEncode({'day': today, 'sentence': s.toJson()}),
        );
        if (op.isStale || !ref.mounted) return;
        await _remember(s, op);
        if (op.isStale || !ref.mounted) return;
        _lastSentence = s;
      }
      state = AsyncValue.data(s);
    } catch (failure, stack) {
      if (op.isStale || !ref.mounted) return;
      AppLog.error(
        'dictionary',
        'daily sentence refresh failed',
        failure,
        stack,
      );
      error = failure;
      miss = DailySentenceMiss.failed;
      state = const AsyncValue.data(null);
    } finally {
      _operations.release(_runKey, op);
    }
  }

  void stop() {
    final active = _operations.keys.contains(_runKey);
    _operations.cancel(_runKey);
    if (!ref.mounted || !active) return;
    error = null;
    miss = DailySentenceMiss.stopped;
    state = AsyncValue.data(_lastSentence);
  }

  /// Hides the sentence on the card (Report → Hide), or shows it again, on
  /// this device. Stored with it, so it stays hidden for the rest of the day
  /// and after a restart; a new sentence shows.
  Future<void> setHidden(bool hidden) async {
    final shown = state.asData?.value;
    if (shown == null || shown.hidden == hidden) return;
    final sentence = shown.copyWith(hidden: hidden);
    _lastSentence = sentence;
    state = AsyncValue.data(sentence);
    final settings = ref.read(settingsRepoProvider);
    final raw = await settings.getString(_key);
    Object? day;
    DailySentence? stored;
    try {
      final map = jsonDecode(raw ?? '') as Map<String, dynamic>;
      day = map['day'];
      stored = DailySentence.fromJson(map['sentence']);
    } catch (_) {
      return; // Nothing readable is stored to hide.
    }
    // Only the stored sentence the card shows: a refresh may have replaced it
    // meanwhile.
    if (stored == null || stored.dedupeKey != sentence.dedupeKey) return;
    await settings.setString(
      _key,
      jsonEncode({
        'day': day,
        'sentence': stored.copyWith(hidden: hidden).toJson(),
      }),
    );
  }
}

/// The request for the sentence of the day: one real, attributable line from
/// a work of [kind] on [theme] that reads as [mood], none of the [avoid]
/// lines, and nothing on sensitive subjects. Public so a test can check what
/// is asked.
String dailySentencePrompt({
  required String kind,
  required String mood,
  required String theme,
  required List<String> avoid,
  required int seed,
}) {
  final buffer = StringBuffer()
    ..writeln(
      'Give me ONE real quotation in English from $kind, about $theme, '
      'with its Simplified Chinese translation. It should be $mood.',
    )
    ..writeln(
      'It must really exist and be quoted exactly: a line from a published '
      'book, poem, play, letter, diary, speech or work of philosophy, or a '
      'proverb or old saying in its established English wording. Name its '
      'author and the work; for a proverb, "author" is where it comes from '
      '("Chinese proverb", "Old English saying") and "source" is the classic '
      'it is recorded in, or "traditional saying" when there is none. If you '
      'are not sure the exact wording and its source are real, answer '
      '{"none":true} instead of inventing or paraphrasing one.',
    )
    ..writeln(
      'Choose a line with real meaning, one someone would copy into a '
      'notebook and come back to: beautiful words, wisdom about how to live, '
      'encouragement, comfort, or a new way of seeing something. Never a '
      'plain statement, small talk, an instruction, a fact, or a line of '
      'dialogue that only makes sense in its scene.',
    )
    ..writeln(
      'It must be 12 to 60 words: a complete thought, never a short slogan or '
      'fragment. Prefer a less familiar line over the most famous one.',
    )
    ..writeln(
      'If the line was first written in Chinese, "zh" is the original Chinese '
      'wording rather than a translation back from the English.',
    )
    ..writeln(
      'Do NOT choose anything about politics, governments, elections, '
      'religion or faith, race, ethnicity or nationality, war or the '
      'military, crime, violence, sex, or any other sensitive or divisive '
      'subject, and nothing by a political or religious figure.',
    );
  if (avoid.isNotEmpty) {
    buffer.writeln('Do not use any of these, which were shown recently:');
    for (final line in avoid) {
      buffer.writeln('- $line');
    }
  }
  buffer
    ..writeln('Seed: $seed.')
    ..write(
      'Reply with ONLY JSON: {"en":"…","zh":"…","author":"…","source":"…"} '
      '— "source" is the work\'s title. No markdown, no commentary.',
    );
  return buffer.toString();
}

final dailySentenceProvider =
    AsyncNotifierProvider<DailySentenceController, DailySentence?>(
      DailySentenceController.new,
    );

final dailySentenceAttemptTimeoutProvider = Provider<Duration>(
  (_) => const Duration(seconds: 15),
);
