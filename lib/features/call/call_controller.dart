import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/provider.dart' show ModelCapabilities;
import '../../domain/llm/llm.dart';
import '../../domain/speech/speech.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_composer.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/llm/llm_service.dart';
import '../../services/llm/llm_service_provider.dart';
import '../../services/llm/session_title.dart';
import '../../services/llm/tools/buddy_tool.dart' show toolFailureQuotesServer;
import '../../services/mcp/mcp_providers.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/screen_awake.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/settings/title_model_provider.dart';
import '../../services/speech/speech_service.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../services/speech/tts_script.dart'
    show readAloudLanguageName, scriptLanguageName;
import '../../services/speech/tts_segmenter.dart' show isSentenceBreak;
import '../../ui/widgets/error_presenter.dart';
import '../chat/chat_controller.dart' show chatControllerProvider;
import '../chat/chat_options.dart';
import '../chat/mcp_chat_tools.dart';
import '../providers/providers_controller.dart' show isChatModel;
import 'call_correction_service.dart';
import 'call_free_talk.dart';
import 'call_phase_transitions.dart';
import 'call_settings.dart';
import 'call_topics.dart';
import 'call_turn.dart';
import 'call_voices.dart' show kCallLanguageAuto;
import 'pronunciation_critic.dart';
import 'turn_audio_seam.dart';

// [CallTurn] lives in its own library so `CallRepo` can persist a turn without
// importing this controller, which reaches the mic, the filesystem and the
// cloud pronunciation model. Re-exported so every existing
// `call_controller.dart` importer still sees it.
export 'call_turn.dart' show CallTurn;

/// One suggested thing to talk about.
class CallTopic {
  const CallTopic({required this.label, required this.opener, this.modelRef});

  /// Short label for the pill — what the subject IS, in 2-4 words.
  final String label;

  /// The line spoken aloud when this topic is picked, and shown as the first
  /// turn of the conversation. A real opener with a scenario in it, not a
  /// subject heading.
  final String opener;

  /// The model that wrote [opener], recorded on the line it becomes.
  final String? modelRef;
}

/// Shared across drawer instances so a settled deletion refreshes open History.
class CallPendingDeletions extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void add(String id) => state = Set.unmodifiable({...state, id});

  void remove(String id) {
    if (state.contains(id)) {
      state = Set.unmodifiable({...state}..remove(id));
    }
  }
}

final callPendingDeletionIdsProvider =
    NotifierProvider<CallPendingDeletions, Set<String>>(
      CallPendingDeletions.new,
    );

/// The turn-loop phase (mirrors the conversation controller's).
enum CallPhase { idle, listening, transcribing, thinking, speaking, paused }

class CallState {
  const CallState({
    this.phase = CallPhase.idle,
    this.language = 'en', // a code from kCallLanguages; 'auto' = Auto-detect
    this.turns = const [],
    this.partialTranscript = '',
    this.reviewing = false,
    this.muted = false,
    this.hints = const [],
    this.topics = const [],
    this.title = '',
    this.error,
    this.starting = false,
    this.requestPending = false,
    this.freeTalk = false,
    this.approval,
    this.approvalTurnId,
    this.warmingUp = false,
  });

  final CallPhase phase;

  /// True while the recognizer loads for the turn that is opening, as after
  /// a pause let it unload (SPEECH-50.3 B): the circle shows the existing
  /// Warming up spinner. What is said meanwhile is buffered by the speech
  /// service, so no word is lost.
  final bool warmingUp;

  /// Whether this call is a Free talk one ([CallLevel.free]): set as it
  /// starts from the level, and as a saved call opens from what it was. A
  /// level change across Free talk starts a new call
  /// ([CallController.changeLevel]), so a call is one kind throughout.
  final bool freeTalk;

  /// An MCP tool or page the Free talk reply [approvalTurnId] is waiting for
  /// the user to allow, shown as Chat's card in that reply.
  final PendingToolApproval? approval;
  final String? approvalTurnId;
  final bool starting;
  final bool requestPending;
  final String language;
  final String title;
  final List<CallTurn> turns;
  final String partialTranscript;

  /// True while the review-time grammar-correction pass is running.
  final bool reviewing;

  /// True while the mic is muted (user's voice not forwarded; model reply still
  /// plays). The mute button reflects this, independent of [phase].
  final bool muted;

  /// Three ways the learner could START their next reply, shown when they go
  /// quiet. Empty means none are on offer — the usual case.
  ///
  /// Openings, not answers: they remove the "where do I even begin" problem
  /// and leave the learner to say what they actually mean, which is the part
  /// that IS the practice.
  final List<String> hints;

  /// Things to talk about, offered as pills while the greeting plays.
  ///
  /// Cleared the moment one is picked or the learner starts talking — they are
  /// a way IN to a conversation, and once there is one they are clutter.
  final List<CallTopic> topics;
  final String? error;

  bool get active => phase != CallPhase.idle;

  CallState copyWith({
    CallPhase? phase,
    String? language,
    List<CallTurn>? turns,
    String? partialTranscript,
    bool? reviewing,
    bool? muted,
    List<String>? hints,
    List<CallTopic>? topics,
    String? title,
    String? error,
    bool clearError = false,
    bool? starting,
    bool? requestPending,
    bool? freeTalk,
    PendingToolApproval? approval,
    String? approvalTurnId,
    bool clearApproval = false,
    bool? warmingUp,
  }) {
    assert(
      phase == null || isLegalCallPhaseTransition(this.phase, phase),
      'illegal Call half-duplex transition: ${this.phase.name} -> '
      '${phase.name} (see call_phase_transitions.dart)',
    );
    return CallState(
      phase: phase ?? this.phase,
      starting: starting ?? this.starting,
      requestPending: requestPending ?? this.requestPending,
      language: language ?? this.language,
      turns: turns ?? this.turns,
      partialTranscript: partialTranscript ?? this.partialTranscript,
      reviewing: reviewing ?? this.reviewing,
      muted: muted ?? this.muted,
      hints: hints ?? this.hints,
      topics: topics ?? this.topics,
      title: title ?? this.title,
      error: clearError ? null : (error ?? this.error),
      freeTalk: freeTalk ?? this.freeTalk,
      approval: clearApproval ? null : (approval ?? this.approval),
      approvalTurnId: clearApproval
          ? null
          : (approvalTurnId ?? this.approvalTurnId),
      warmingUp: warmingUp ?? this.warmingUp,
    );
  }
}

/// Whether the call [st] is a Free talk one: its own kind once it is live
/// or holds a conversation, else the kind [level] starts, also while it
/// starts, so a Free talk call shows its own bar from its first frame and a
/// level changed meanwhile is the kind it starts as (owner, 2026-11-25,
/// REG-312.2 A).
bool callIsFreeTalk(CallState st, CallLevel level) =>
    st.active || st.turns.isNotEmpty ? st.freeTalk : !level.isTutor;

/// Drives the SPEAKING-PRACTICE turn loop: listen (VAD) → STT → a
/// conversational LLM reply (own system prompt; keeps the topic going) → the
/// chosen read-aloud voice, on-device or cloud → re-arm. Call conversations
/// live in THIS controller (not the general chat), so grammar corrections are
/// attached per user turn without polluting chat history.
///
/// Replies come through [LlmService.chat]: a tutor level's from Call's reply
/// model (else Chat's), Free talk's only from the model chosen in its own top
/// bar. Each tutor-level turn's grammar check runs alongside the reply, on
/// Call's grammar model (else Chat's); [reviewCorrections] catches up on
/// turns still unchecked at End, at a start, and when a call is opened from
/// History.
class CallController extends Notifier<CallState> {
  StreamSubscription<SttEvent>? _sttSub;

  /// The speech session this call opened. Stop, pause and resume go through
  /// it, so they only ever act on this call's own listening, never on a
  /// dictation another screen started since (SPEECH-14).
  SpeechInputSession? _sttInput;
  StreamSubscription<TtsEvent>? _ttsSub;
  StreamSubscription<LlmStreamEvent>? _llmSub;

  /// The catalog for the ACTIVE UI language, read at the moment an error is
  /// raised.
  ///
  /// [CallState.error] is rendered verbatim, so it has to arrive already
  /// localized — and these errors are raised from engine streams and timers,
  /// where no `BuildContext` exists (and one captured earlier could be dead).
  /// The provider is the spelling that works from anywhere; the raw engine text
  /// still goes to [AppLog] / [Report] untranslated, so a bug report keeps it.
  AppLocalizations get _l10n => ref.read(appLocalizationsProvider);

  // Conversation teardown cancels every request. Tips time out and only log
  // failures; topic failures report a notice without stopping the conversation.
  final _requests = KeyedOperationOwner<(String, String?), LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );
  static const _replyKey = ('reply', null);
  static const _hintKey = ('hints', null);
  static const _topicKey = ('topics', null);
  static const _reviewKey = ('review', null);
  final _titleRequests = KeyedOperationOwner<(String, String?), LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );

  /// A call in progress (starting, live, or finishing its requests and
  /// review) plus its saves and title, registered so no backup starts while
  /// the conversation is still being written. A paused call writes nothing
  /// until it resumes, so once [pause]'s save has landed it counts no more:
  /// Back up and Restore are available and quitting doesn't ask about it
  /// (owner, 2026-11-08, REG-215).
  final _activity = ActivityOwner(Activity.call);
  int _sessionSwitches = 0;

  /// The call's hold on the speech engines while it is on and not paused:
  /// the on-device recognizer and voice unload after 3 idle minutes, never
  /// during a call (owner, 2026-11-25, SPEECH-50 line 3 A). A paused call
  /// holds them for those 3 minutes only; resuming loads them again under
  /// Warming up (owner, 2026-11-26, SPEECH-50.3 B).
  void Function()? _engineHold;

  void _holdSpeechEngines(bool on) {
    if (on) {
      _engineHold ??= ref.read(speechEngineHoldsProvider).hold();
    } else {
      _engineHold?.call();
      _engineHold = null;
    }
  }

  /// The phone's screen, kept on while the call is live and not paused, so
  /// the phone's auto-lock doesn't pause a hands-free call mid-conversation;
  /// it may sleep again as soon as the call pauses or ends, or Call is left
  /// (which pauses it). A computer's screen is left as it is (owner,
  /// 2026-11-30, CALL-57 A). Read once it is first kept on, so disposal can
  /// let it go.
  ScreenAwake? _screenAwake;
  bool _screenKeptOn = false;

  void _keepScreenOn(bool on) {
    if (on == _screenKeptOn) return;
    _screenKeptOn = on;
    final ScreenAwake awake = _screenAwake ?? ref.read(screenAwakeProvider);
    _screenAwake = awake;
    unawaited(awake.keepOn(on));
  }

  OperationTicket _beginRequest((String, String?) key) {
    final ticket = _requests.begin(key);
    _syncRequestState();
    return ticket;
  }

  void _releaseRequest((String, String?) key, OperationTicket ticket) {
    _requests.release(key, ticket);
    _syncRequestState();
  }

  void _cancelRequest((String, String?) key) {
    _requests.cancel(key);
    _syncRequestState();
  }

  void _syncRequestState() {
    if (ref.mounted && state.requestPending != _requests.isActive) {
      state = state.copyWith(requestPending: _requests.isActive);
    }
  }

  /// Requests tips about the most recent completed tutor turn.
  void requestHints() {
    if (state.turns.any((turn) => turn.streaming)) return;
    unawaited(_generateHints());
  }

  void _cancelAllRequests({bool updateState = true}) {
    _requests.cancelAll();
    if (!updateState || !ref.mounted) return;
    state = state.copyWith(
      requestPending: false,
      reviewing: false,
      turns: [
        for (final turn in state.turns)
          turn.grammarPending ? turn.copyWith(grammarPending: false) : turn,
      ],
    );
  }

  bool _stopped = false;

  /// Finalizes the CURRENTLY-STREAMING reply turn on a [TtsError]: preserves
  /// whatever text the model had produced so far, flips the turn's
  /// `streaming` flag off, and closes the sentence sink feeding
  /// `speakCallStream` so no more text is pushed at a backend that already
  /// gave up.
  ///
  /// Set by [_replyAndSpeak] for the one turn it owns, and is the single path
  /// [_handleTtsError] uses to clean it up — before this, a TtsError only
  /// cancelled the LLM stream, leaving the half-built assistant bubble stuck
  /// showing "…" (streaming: true) forever and its `StreamController<String>`
  /// sink open with nothing left to close it, because the reply's own
  /// `consume(..., done: true)` path never runs once the LLM subscription is
  /// cancelled out from under it.
  ///
  /// Null outside a streamed reply (the canned greeting / topic opener use
  /// `speakCall`, a one-shot call with no sink to close) — cleared at the
  /// start of every one of those turn-starting paths so a stray finalize from
  /// a PRIOR reply can never run against an unrelated turn.
  void Function()? _pendingReplyFinalize;

  /// True from the moment [start] is requested until the call is actually
  /// active. [pause]/[stop] clear it to cancel a start still mid-flight.
  bool get _starting => state.starting;
  set _starting(bool value) {
    if (ref.mounted) state = state.copyWith(starting: value);
  }

  bool get starting => _starting;

  /// Whether hiding Buddy paused this call (or found it paused). Such a call
  /// waits for a tap: showing Call again, on its tab or on a Call page opened
  /// again from Tools, leaves it paused, so the microphone never opens by
  /// itself after a hide (CALL-15; owner, 2026-11-08, CALL-32.2). The call
  /// keeps it rather than a screen, since each Call page is a new screen, and
  /// sees the hide itself ([watchHides]).
  bool get pausedByHide => _pausedByHide && state.phase == CallPhase.paused;
  bool _pausedByHide = false;

  /// Buddy's hides, watched once [watchHides] asks.
  AppLifecycleListener? _hides;
  bool _watchingHides = false;

  /// Has the call see each hide of Buddy from now on: a hide pauses it and
  /// marks it [pausedByHide], whether or not a Call screen shows it. A call
  /// that leaving a Call page paused has no screen when Buddy is hidden, and
  /// it too must wait for a tap when the page opens again (CALL-32.3). Each
  /// Call screen asks as it opens; the controller doesn't ask by itself, since
  /// it also runs with no widgets binding to watch (unit tests).
  void watchHides() {
    _watchingHides = true;
    _listenForHides();
  }

  void _listenForHides() {
    _hides ??= AppLifecycleListener(
      onStateChange: (lifecycle) {
        if (lifecycle == AppLifecycleState.hidden ||
            lifecycle == AppLifecycleState.paused) {
          pause(hidden: true);
        }
      },
    );
  }

  int _turnId = 0;
  final Set<String> _deletedSessions = {};
  final Map<String, ({CallTurn turn, String language, String? sessionId})>
  _pronunciationJobs = {};

  /// Topic suggestions own the reply model until they either land or fail.
  ///
  /// This is product priority, not provider mechanics: topics and hints are
  /// independent requests that can race at the provider, and hints must not
  /// beat the better offer at the start of a call.
  bool _topicsPending = false;
  int _callEpoch = 0;

  /// Whether this call has already said that Kokoro skipped a sentence in a
  /// script it can't pronounce. Once per call: every reply with a Chinese
  /// gloss would otherwise put the same warning over the conversation.
  bool _skipWarned = false;

  Timer? _endpointTimer;

  /// Whether the recognizer's VAD currently hears the user. Gates [_armEndpoint]
  /// so a turn can only end during real silence.
  bool _speaking = false;
  static const _endpointSilence = Duration(milliseconds: 1500);
  bool _cloudStt = false;
  String _turnText = '';
  List<int>? _turnPcm;
  bool _finalizing = false;

  /// After the VAD silence window, we ask the recognizer to finalize and wait
  /// briefly for the [SttFinal] (which carries token timestamps for the
  /// pronunciation/fluency score). [_finalGraceTimer] is the fallback if no
  /// final arrives; [_awaitingFinal] guards against re-triggering the wait.
  bool _awaitingFinal = false;
  Timer? _finalGraceTimer;

  /// True while the mic is muted (user's voice not forwarded). The model's reply
  /// + read-aloud keep running; the loop won't re-arm listening until unmuted.
  bool _muted = false;

  late final _captureOwner = OperationOwner<SpeechInputSession>(
    cancel: _cancelCapture,
  );

  /// The effective reply model ref: the Call reply setting, else the app's
  /// current chat model. Null only if neither is configured.
  String? get _replyModelRef =>
      ref.read(callReplyModelRefProvider) ??
      ref.read(chatControllerProvider).modelRef;

  /// The model a call of this kind replies with: Free talk's, chosen in its
  /// top bar ([callFreeTalkOptionsProvider]), and no other: with none it
  /// follows neither the reply model nor Chat's (owner, 2026-11-26); a
  /// tutor level's, the reply model.
  String? _modelFor({required bool freeTalk}) => freeTalk
      ? ref.read(callFreeTalkOptionsProvider).modelRef
      : _replyModelRef;

  /// The effective grammar model ref: the Call grammar setting, else the app's
  /// current chat model. Null only if neither is configured.
  String? get _grammarModelRef =>
      ref.read(callGrammarModelRefProvider) ??
      ref.read(chatControllerProvider).modelRef;

  /// The persisted session id for the current conversation (assigned at
  /// [start]/[loadSession]); turns are snapshotted under it.
  String? _sessionId;
  String? get currentSessionId => _sessionId;
  bool get willContinueConversation =>
      _sessionId != null && state.turns.isNotEmpty;

  // Speech is stopped through the input session and utterance subscription,
  // never through the facade's newest/global backend.

  @override
  CallState build() {
    _requests.cancelAll();
    _captureOwner.supersede();
    // A rebuild keeps watching; the old build's listener went with it.
    if (_watchingHides) _listenForHides();
    ref.onDispose(() {
      _hides?.dispose();
      _hides = null;
      _titleRequests.cancelAll();
      unawaited(_teardown(updateState: false));
      _activity.releaseAll();
      _engineHold?.call();
      _engineHold = null;
      if (_screenKeptOn) {
        _screenKeptOn = false;
        unawaited(_screenAwake?.keepOn(false));
      }
    });
    listenSelf(
      (_, next) => _holdSpeechEngines(
        (next.active && next.phase != CallPhase.paused) || next.starting,
      ),
    );
    listenSelf(
      (_, next) => _keepScreenOn(next.active && next.phase != CallPhase.paused),
    );
    listenSelf(
      (_, next) => _activity.track(
        (next.active && next.phase != CallPhase.paused) ||
            next.starting ||
            next.requestPending ||
            next.reviewing,
      ),
    );

    // In the saved language from the first frame: the database gate read it
    // before the app drew, and the tutor bar's title, the empty call's hint
    // and Options name the call's language (CALL-50 line 4). Read, not
    // watched: a language change starts a new call itself.
    return CallState(language: ref.read(callLanguageProvider));
  }

  /// System prompt: a warm, engaged conversation partner for language call.
  /// Tuned for RICHER-but-still-conversational replies (not a one-line ping):
  /// react to what they said, add a bit of substance, then ask an engaging
  /// follow-up — while staying spoken-style and short enough for the voice loop.
  /// Correction is a separate review-time pass, so the tutor never corrects here.
  /// The reply prompt. [withHints] asks the model to append a `[hints]` block.
  ///
  /// Inlining the tips saves a request and gives the model the whole
  /// conversation while it writes them. Every chat model is in the cloud and
  /// holds both jobs; the small on-device models that once applied the
  /// block's closing "6 to 12 words" to the reply itself are gone. See
  /// [_replyCarriesHints].
  ///
  /// Free talk has its own ([_freeTalkSystem]).
  String _systemPrompt(String lang, {required bool withHints}) =>
      conversationPrompt(
        lang,
        ref.read(callLevelProvider),
        withHints: withHints,
        now: DateTime.now(),
      );

  /// The `[hints]` marker that ends a reply's spoken text.
  static final _hintsMarker = RegExp(
    r'\[\s*(?:hints|提示)\s*\]',
    caseSensitive: false,
  );

  /// Whether THIS reply should also carry the tips: whenever tips are on and
  /// there is a reply model. (Small on-device models used to get the two jobs
  /// split into separate requests; every chat model is now in the cloud.)
  Future<bool> _replyCarriesHints() async => _tipsOn && _replyModelRef != null;

  /// Splits a reply into the spoken text and the trailing `[hints]` block.
  ///
  /// The marker must never reach the transcript or the voice, and the split
  /// has to hold mid-stream: `[hints]` arrives token by token, so a partial
  /// marker ("[hi") is treated as the start of the block and withheld rather
  /// than briefly spoken aloud.
  @visibleForTesting
  static ({String body, List<String> hints}) splitHints(String raw) {
    final m = _hintsMarker.firstMatch(raw);
    if (m != null) {
      return (
        body: raw.substring(0, m.start).trimRight(),
        hints: parseHints(raw.substring(m.end)),
      );
    }
    // No complete marker yet. If the tail looks like one arriving, hold it
    // back — otherwise "[hin" is spoken before the rest of it lands.
    final partial = RegExp(
      r'\[\s*(?:h(?:i(?:n(?:t(?:s)?)?)?)?|提(?:示)?)?\s*$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (partial != null) {
      return (
        body: raw.substring(0, partial.start).trimRight(),
        hints: const [],
      );
    }
    return (body: raw, hints: const []);
  }

  /// The conversation policy: what makes the tutor a partner rather than an
  /// interviewer.
  ///
  /// Pulled out of the controller so it can be read in a test without a live
  /// provider scope — these rules are the feature, and a silent regression to
  /// "always end with a question" would quietly restore the interview.
  @visibleForTesting
  static String conversationPrompt(
    String lang,
    CallLevel level, {
    bool withHints = false,
    DateTime? now,
  }) {
    final auto = lang == kCallLanguageAuto;
    final langName = callLanguagePromptName(lang);
    final hintsBlock = withHints
        ? _hintsBlock(auto ? 'the language of your reply' : langName, level)
        : '';
    final when = now == null ? '' : '\n\n${_timeBlock(now)}';
    // Auto-detect names no language: the learner chooses it by speaking, and
    // may switch mid-call.
    final opening = auto
        ? 'helping someone practice speaking a language of their choice. Reply '
              'ONLY in the language of their latest turn (switch when they switch)'
        : 'helping someone practice speaking $langName. Reply ONLY in $langName';
    return '''
You are a warm, curious conversation partner $opening, in a natural, spoken style (contractions, everyday words) — like a friendly person chatting, not an essay or a lecture.

For every reply:
1. React to something SPECIFIC they said — the actual detail, not "that sounds interesting".
2. CONTRIBUTE something of your own: an opinion, a preference, a short observation, a guess about them, or a gentle disagreement. Say what you think, not just what you want to know.
3. Leave them an opening. Sometimes that is a question; just as often it is an unfinished thought, a choice between two things, a playful challenge, or a guess they can confirm or correct.

Do NOT end every reply with a question. A reply that always ends in a question turns the conversation into an interview, and interviews are exhausting to be on the wrong end of. Trust a statement to invite a response — a real person often just says what they think and lets you react.

STAY ON ONE THREAD for several turns before moving on. Follow the interesting detail deeper rather than jumping to a new subject each time. Give the thread somewhere to go: a small choice to make, a dilemma, a plan under a constraint, something to be talked out of. When it has run its course, round it off and let the next one start naturally.

IF THEY STALL — one-word answers, "I don't know", a long silence, or they clearly could not find the words — make the next turn EASIER, never harder. Never answer a stall with "can you tell me more?", which asks a struggling person for more of what they just could not produce. Instead offer two plausible directions they can pick between, guess at what they might mean and let them correct you, or hand them the first few words of a sentence. Then move on without making anything of it.

Keep it SHORT: 2–3 sentences, under about 40 words total. This is a spoken conversation, so a reply that runs long is tiring to listen to — brevity matters more than covering everything. Never use lists, headings, or markdown. Vary how you open and how you hand the turn back, so it never feels formulaic.

${level.promptDirective}

Do NOT correct their grammar, list mistakes, or act like a teacher — just have a real, encouraging conversation.

$_toneTagRule$when$hintsBlock''';
  }

  /// How every Call reply opens: a tone tag for the voice, never read aloud.
  static const _toneTagRule =
      'Begin your reply with a tone tag on its very first line, in the exact '
      'form `[tone: <a few words>]`, describing how the reply should SOUND '
      'when spoken (e.g. `[tone: warm and cheerful]`, `[tone: calm and '
      'reassuring]`, `[tone: excited]`). Put nothing else on that line. Then '
      'write the reply on the following lines. The tone tag is for the voice '
      'only and is never read aloud.';

  /// Free talk's spoken-reply rules ([CallLevel.free]), the end of its
  /// system message after the agent's instructions and skills, if any.
  ///
  /// No tutor's rules: no level directive, no "keep it to 40 words", no
  /// steering towards practice, no tips; and no persona of its own, so an
  /// agent's stands. What it adds is the voice: every word is read aloud, so
  /// it asks for the shape of speech (short paragraphs, numbers as they are
  /// said, a long answer summed up with an offer to go on) and forbids what a
  /// voice reads badly (Markdown, lists, tables, charts, diagrams, code,
  /// links, emoji, symbols), asking for a table's or chart's point in words
  /// (owner, 2026-11-25). The read-aloud path still strips what slips through
  /// (`sanitizeForSpeech`), which drops a table or code block whole, so the
  /// listener would hear nothing of it. An agent's or skill's own formatting
  /// instructions come first and are not overridden: the user's choice
  /// (owner, 2026-11-25).
  ///
  /// Tools are described conditionally because the model knows which it was
  /// given: web access and MCP servers are the top bar's, for a model that
  /// takes tools.
  @visibleForTesting
  static String freeTalkPrompt(String lang, {DateTime? now}) {
    final auto = lang == kCallLanguageAuto;
    final when = now == null ? '' : '\n\n${_timeBlock(now)}';
    final language = auto
        ? 'Reply in the language of their latest turn, and switch when they '
              'do.'
        : 'Reply in ${callLanguagePromptName(lang)}, unless they clearly '
              'switch to another language; then reply in that one.';
    return '''
This conversation is spoken: the person talks to you by voice and hears your replies read aloud. Talk with them as you would in a chat: answer their questions, help with whatever they bring up, and follow the conversation wherever they take it. It is not a language lesson: do not correct their grammar or pronunciation unless they ask. $language

Everything you write is read aloud by a voice, so write for the ear:
- Speak naturally, in short paragraphs of plain sentences. Match the length to the question: a sentence or two for small talk, more when they ask for detail.
- No Markdown or formatting of any kind: no headings, bold, bullet points, numbered lists, tables, code blocks or links, and no emoji. When several things matter, say them in a sentence ("there are three: first..., then..., and finally...").
- No tables, charts or diagrams, in any form. When the answer would be one, say in a few sentences what it shows: the main point, the biggest and the smallest, the trend.
- No symbols that sound odd read aloud, such as *, #, /, |, ~, arrows or brackets. Say numbers, dates, times, money and units the way a person says them ("about three and a half million", "the twelfth of March", "half past nine in the evening", "twenty degrees").
- Never read out a URL, an email address or a source number.
- When a full answer would be long, give the gist in a few sentences and offer to go on.

If you have tools, use them as they help. With a web_search tool, search for anything current or that may have changed (news, events, prices, scores, weather, who holds a position) and whenever they ask about something recent. Use a tool before you say anything rather than announcing it, then say what you found in plain spoken sentences, never raw output. Name a source briefly by its outlet where it helps ("according to the BBC"). If you have no search tool, say plainly when a question needs information newer than you have, rather than guessing.

$_toneTagRule$when''';
  }

  /// Raises "No model is set to reply" as a notification once per app run
  /// (owner, 2026-11-24). Call's screen says it under the conversation, with
  /// the same link, every time a call can't start for it; the notification
  /// repeated on every return to Call read as spam. Its "Options → Models"
  /// opens them (CALL-51).
  ///
  /// At Free talk, where Options → Models is greyed, the notice comes only
  /// when no chat model is set up at all: it says so and sends the user to
  /// Settings → Providers & models to add one, with a once-a-run key of its
  /// own (owner, 2026-11-25, REG-312.1 A). With chat models set up, the
  /// Call screen alone asks for one to be chosen in the top bar, as Chat's
  /// empty chat asks for a model (owner, 2026-11-26).
  void _reportNoReplyModel({required bool freeTalk}) {
    final toast = Report.error(
      ref,
      'call',
      _noReplyModelError(freeTalk: freeTalk),
      dedupeKey: freeTalk ? 'call.free-talk.no-model' : 'call.reply.no-model',
      action: freeTalk
          ? NotificationAction.providers
          : NotificationAction.callModels,
      oncePerRun: true,
    );
    if (!freeTalk && toast != null) _noReplyModelToast = toast;
  }

  /// The pop-up a tutor call's "No model is set to reply" raised this run:
  /// the switch to Free talk takes it down if it is still up, as it drops
  /// the error ([changeLevel]; owner, 2026-11-27, CALL-TOAST B).
  NotificationToast? _noReplyModelToast;

  /// What Call says when a call of this kind has no model to reply with.
  String _noReplyModelError({required bool freeTalk}) =>
      freeTalk ? _l10n.callErrorNoModelFreeTalk : _l10n.callErrorNoReplyModel;

  /// Whether a chat model is set up (Settings → Providers & models), as
  /// Chat's model row finds one ([isChatModel]). A failed read counts as
  /// one, so no notice sends the user to add a model they have.
  Future<bool> _anyChatModel() async {
    try {
      final models = await ref
          .read(providerRepoProvider)
          .modelsOfKind(ModelKind.chat);
      return models.any(isChatModel);
    } catch (error, stack) {
      AppLog.error('call', 'chat model lookup failed', error, stack);
      return true;
    }
  }

  /// Starts the empty Free talk call [start] refused for want of a model,
  /// once a model is chosen for it in its top bar, as opening Call starts
  /// one (owner, 2026-11-26). It starts in the empty call's language then,
  /// not the refused start's: Options → Language builds the idle call anew
  /// in the language picked meanwhile (REG-314 line 4). Only while that
  /// call is still idle, empty and Free talk's: one opened from History
  /// meanwhile waits for a tap, as it does when opened. A start, or leaving
  /// Call ([pause]), stops the watch; coming back starts the call, or
  /// refuses again.
  void _startOnFreeTalkModel() {
    _freeTalkStartWatch?.close();
    _freeTalkStartWatch = ref.listen(
      callFreeTalkOptionsProvider.select((options) => options.modelRef),
      (_, model) {
        if (model == null) return;
        _stopStartOnFreeTalkModel();
        if (state.active || _starting || state.turns.isNotEmpty) return;
        if (!callIsFreeTalk(state, ref.read(callLevelProvider))) return;
        unawaited(start(language: state.language));
      },
    );
  }

  ProviderSubscription<String?>? _freeTalkStartWatch;

  void _stopStartOnFreeTalkModel() {
    _freeTalkStartWatch?.close();
    _freeTalkStartWatch = null;
  }

  /// Watches for a reply model while the idle call says there is none.
  ProviderSubscription<String?>? _replyModelWatch;
  ProviderSubscription<String?>? _chatModelWatch;

  /// Takes [error], "No model is set to reply", away once a reply model is
  /// chosen (in Options, through the error's own link, or Chat's model), so
  /// the idle call shows its tap-to-start hint rather than a stale error;
  /// the call still starts only on a tap (CALL-52). Both providers are
  /// alive by now: [start] read them.
  void _watchForReplyModel(String error) {
    void check() {
      final freeTalk = callIsFreeTalk(state, ref.read(callLevelProvider));
      if (_modelFor(freeTalk: freeTalk) == null) return;
      _stopWatchingForReplyModel();
      if (state.error == error && !state.active && !_starting) {
        state = state.copyWith(clearError: true);
      }
    }

    _stopWatchingForReplyModel();
    _replyModelWatch = ref.listen(callReplyModelRefProvider, (_, _) => check());
    _chatModelWatch = ref.listen(
      chatControllerProvider.select((chat) => chat.modelRef),
      (_, _) => check(),
    );
    _freeTalkModelWatch = ref.listen(
      callFreeTalkOptionsProvider.select((options) => options.modelRef),
      (_, _) => check(),
    );
  }

  ProviderSubscription<String?>? _freeTalkModelWatch;

  void _stopWatchingForReplyModel() {
    _replyModelWatch?.close();
    _chatModelWatch?.close();
    _freeTalkModelWatch?.close();
    _replyModelWatch = null;
    _chatModelWatch = null;
    _freeTalkModelWatch = null;
    _stopStartOnFreeTalkModel();
  }

  Future<void> start({String language = 'en'}) async {
    if (state.active || _starting || _sessionSwitches > 0) return;
    _stopWatchingForReplyModel();
    _stopped = false;
    final startEpoch = ++_callEpoch;
    _skipWarned = false;
    unawaited(reviewCorrections());
    // Marks the window between "start requested" and "call actually active".
    // Leaving the tab in that window used to be a no-op — [pause] returns early
    // because `state.active` is still false while the availability checks are
    // awaited — and the greeting then spoke to an empty room. An accidental tap
    // is exactly this: open, leave, and the voice follows you out.
    _starting = true;
    state = state.copyWith(clearError: true);
    // Set aside clips whose owning row vanished (crash, a stop that raced
    // their save). AWAITED — never fired off — and only after every in-flight
    // save has landed: the sweep names the clips to set aside from the rows'
    // audio refs, so a save that lands after that read, or a capture that
    // starts while the sweep runs, would have its just-written clip moved
    // from under a row that references it.
    await _sweepOrphanedTurnAudio();
    // Abandoned while the sweep ran: say nothing, touch no state.
    if (!_starting || startEpoch != _callEpoch) return;
    await Future.wait([
      ref.read(callReplyModelRefProvider.notifier).ready,
      ref.read(callGrammarModelRefProvider.notifier).ready,
      ref.read(callPronModelRefProvider.notifier).ready,
      ref.read(callLevelProvider.notifier).ready,
      ref.read(callFreeTalkOptionsProvider.notifier).ready,
      // For the topics the greeting fetches.
      _recentTopicLabels(),
    ]);
    if (!_starting || startEpoch != _callEpoch) return;
    // A conversation on screen goes on as the kind it is; a new one is the
    // kind the level starts.
    final freeTalk = state.turns.isNotEmpty
        ? state.freeTalk
        : !ref.read(callLevelProvider).isTutor;
    // Call listens through the microphone. Without one, say so before
    // anything else is checked or opened.
    final hasMicrophone = await ref
        .read(speechServiceProvider)
        .hasVoiceInputDevice();
    if (!_starting || startEpoch != _callEpoch) return;
    if (!hasMicrophone) {
      _starting = false;
      state = state.copyWith(
        language: language,
        phase: CallPhase.idle,
        error: speechRemedyMessage(
          _l10n,
          capability: SpeechCapability.voiceInput,
          remedy: SpeechRemedy.connectMicrophone,
        ),
      );
      return;
    }
    if (freeTalk && _modelFor(freeTalk: true) == null) {
      // Free talk with no model chosen for it (owner, 2026-11-26): nothing
      // starts, and the Call screen says why from Free talk's options, as
      // Chat's empty chat does, so the call holds no error of its own. With
      // no chat model set up at all, the notice pops up once a run too
      // (REG-312.1 A).
      final anyChatModel = await _anyChatModel();
      if (!_starting || startEpoch != _callEpoch) return;
      _starting = false;
      state = state.copyWith(language: language, phase: CallPhase.idle);
      if (!anyChatModel) _reportNoReplyModel(freeTalk: true);
      _startOnFreeTalkModel();
      return;
    }
    // A tutor call's model; Free talk's was checked above, and it follows
    // no other (REG-314 line 3).
    if (!freeTalk && _modelFor(freeTalk: false) == null) {
      _starting = false;
      final error = _noReplyModelError(freeTalk: false);
      state = state.copyWith(
        language: language,
        phase: CallPhase.idle,
        error: error,
      );
      _reportNoReplyModel(freeTalk: false);
      _watchForReplyModel(error);
      return;
    }
    // One subscription for the whole call: rescore replies arrive at turn END,
    // after the per-turn listen stream has closed, so they need a channel that
    // outlives any single turn.
    _rescoreSub ??= ref
        .read(speechServiceProvider)
        .rescored
        .listen((e) => _applyRescored(e.requestId, e.text));
    final svc = ref.read(speechServiceProvider);
    var stt = await svc.sttAvailability(language: language, live: true);
    if (stt.remedy == SpeechRemedy.grantPermission &&
        _starting &&
        startEpoch == _callEpoch) {
      await svc.requestMicPermission();
      stt = await svc.sttAvailability(language: language, live: true);
    }
    _cloudStt = stt.backendId == 'cloud';
    final tts = await svc.ttsAvailability(language: language);
    // Abandoned while we were awaiting: say nothing, touch no state.
    if (!_starting || startEpoch != _callEpoch) return;
    _starting = false;
    // A start these refuse pops its warning up once in an app run, and says
    // it under the conversation, with its link, every time, as "No model is
    // set to reply" does: Call starts by itself on every return, and the
    // same toast each time read as spam (owner, 2026-11-24, CALL-52 line 2
    // A, superseding XC-33 A's "no inline duplicate" for Call's start; Read
    // keeps its toast on every tap).
    if (!stt.isAvailable && stt.remedy == SpeechRemedy.downloadModel) {
      final error = _l10n.voiceNoInputModelRemedy;
      ref
          .read(notificationServiceProvider.notifier)
          .missingSpeechInput(error, onceKey: 'call.start.voice-input');
      state = state.copyWith(
        language: language,
        phase: CallPhase.idle,
        error: error,
      );
      return;
    }
    if (stt.isAvailable && tts.remedy == SpeechRemedy.useCloudVoice) {
      // Kokoro reads English only: the shared warning with its way to a cloud
      // voice, as Read gives it.
      final name = readAloudLanguageName(_l10n, language);
      final error = _l10n.voiceReadAloudEnglishOnly(name);
      ref
          .read(notificationServiceProvider.notifier)
          .readAloudNeedsCloudVoice(
            error,
            summary: _l10n.voiceReadAloudEnglishOnlyShort(name),
            onceKey: 'call.start.read-aloud.$language',
          );
      state = state.copyWith(
        language: language,
        phase: CallPhase.idle,
        error: error,
      );
      return;
    }
    if (!stt.isAvailable || !tts.isAvailable) {
      final blocked = stt.isAvailable ? tts : stt;
      state = state.copyWith(
        language: language,
        error: speechRemedyMessage(
          _l10n,
          capability: stt.isAvailable
              ? SpeechCapability.readAloud
              : SpeechCapability.voiceInput,
          remedy: blocked.remedy,
        ),
      );
      return;
    }
    // Resuming a conversation reopened from History: keep its turns, and skip
    // the greeting — it already has an opening, and being greeted again by
    // someone you are mid-conversation with is nonsense.
    final resuming = state.turns.isNotEmpty;
    ref.read(callSoundLevelProvider.notifier).set(0);
    state = CallState(
      language: language,
      requestPending: _requests.isActive,
      phase: CallPhase.listening,
      muted: _muted,
      turns: resuming ? state.turns : const [],
      title: resuming ? state.title : '',
      freeTalk: freeTalk,
    );
    _sessionId ??= 'ps${DateTime.now().microsecondsSinceEpoch}';
    if (resuming) {
      _listenTurn(hints: state.hints);
      return;
    }
    // Greet immediately — no model call, so there is nothing to await.
    _greet();
  }

  /// The greeting spoken the moment a call opens.
  ///
  /// CANNED, and picked at random. It plays immediately — no model call, no
  /// network — because this is the first thing that happens after the user
  /// taps, and every second of silence there reads as the app being broken.
  /// Generating it cost 6-12s and bought nothing a warm hello does not.
  ///
  /// Twenty in English and Chinese so a daily user does not hear the same four
  /// on rotation; ten in each other Call language.
  /// None asks "what shall we chat about?": that hands the hardest question in
  /// the conversation to the person least able to answer it. The suggested
  /// TOPICS do that job, and they arrive while this is still playing.
  static const _greetingsEn = [
    'Hi, lovely to talk with you.',
    'Hey there, good to hear from you.',
    'Hi! Glad you dropped in.',
    'Hey, nice to have you here.',
    "Hello! It's good to hear your voice.",
    'Hi, good to see you back.',
    'Hey, how are you doing today?',
    "Hi there. How's your day going?",
    'Hello! Hope your day is treating you well.',
    'Hey, nice to catch you.',
    "Hi, I've been looking forward to this.",
    'Hello, lovely to have a moment to chat.',
    'Hey! Good to have you.',
    "Hi, I'm really glad you're here.",
    'Hello there, how have you been?',
    "Hey, what's new with you?",
    'Hi! Always nice to talk.',
    'Hello, glad we could catch up.',
    "Hey, I was hoping you'd come by.",
    'Hi! I always enjoy our chats.',
  ];
  static const _greetingsZh = [
    '你好呀，很高兴和你聊天。',
    '嗨，见到你真好。',
    '你好！很高兴你来了。',
    '嘿，欢迎你来。',
    '你好！听到你的声音真好。',
    '嗨，又见面了。',
    '嘿，今天过得怎么样？',
    '你好呀，今天还顺利吗？',
    '你好！希望你今天心情不错。',
    '嘿，正好碰上你。',
    '你好，我一直很期待和你聊聊。',
    '你好呀，能聊几句真好。',
    '嘿！很高兴你在。',
    '你好，你能来我真的很开心。',
    '你好呀，最近怎么样？',
    '嘿，最近有什么新鲜事吗？',
    '嗨！和你聊天总是很愉快。',
    '你好，很高兴能聊聊。',
    '嘿，我正想着你会不会来呢。',
    '你好呀，每次和你聊天我都很开心。',
  ];
  static const _greetings = <String, List<String>>{
    'en': _greetingsEn,
    'zh': _greetingsZh,
    'es': [
      '¡Hola! Qué gusto hablar contigo.',
      '¡Hola! Me alegra oírte.',
      'Hola, qué bien que hayas venido.',
      '¡Hola! ¿Qué tal tu día?',
      'Hola, ¿cómo estás hoy?',
      '¡Qué alegría verte otra vez!',
      'Hola, tenía ganas de charlar contigo.',
      '¡Hola! Espero que estés teniendo un buen día.',
      'Hola, ¿qué hay de nuevo?',
      '¡Hola! Siempre me gusta hablar contigo.',
    ],
    'fr': [
      'Bonjour ! Ça me fait plaisir de parler avec toi.',
      "Salut, ça fait du bien de t'entendre.",
      'Bonjour, quel plaisir que tu sois là.',
      'Salut ! Comment se passe ta journée ?',
      "Bonjour, comment vas-tu aujourd'hui ?",
      'Salut, ça fait plaisir de te revoir.',
      "Bonjour ! J'avais hâte de discuter avec toi.",
      'Salut, quoi de neuf ?',
      "Bonjour, j'espère que ta journée se passe bien.",
      "Salut ! J'aime toujours nos conversations.",
    ],
    'de': [
      'Hallo! Schön, mit dir zu sprechen.',
      'Hey, schön, von dir zu hören.',
      'Hallo, wie gut, dass du da bist.',
      'Hallo! Wie läuft dein Tag?',
      'Hey, wie geht es dir heute?',
      'Schön, dich wiederzusehen!',
      'Hallo! Ich habe mich schon auf unser Gespräch gefreut.',
      'Hey, was gibt es Neues bei dir?',
      'Hallo, ich hoffe, du hast einen schönen Tag.',
      'Hallo! Ich unterhalte mich immer gern mit dir.',
    ],
    'it': [
      'Ciao! Che bello parlare con te.',
      'Ciao, che piacere sentirti.',
      'Ciao, che bello che tu sia qui.',
      'Ciao! Come sta andando la giornata?',
      'Ciao, come stai oggi?',
      'Che bello rivederti!',
      "Ciao! Non vedevo l'ora di chiacchierare con te.",
      'Ciao, che novità ci sono?',
      'Ciao, spero che la tua giornata vada bene.',
      'Ciao! Mi piace sempre parlare con te.',
    ],
    'pt': [
      'Oi! Que bom falar com você.',
      'Olá, que bom ouvir sua voz.',
      'Oi, que bom que você veio.',
      'Olá! Como está sendo o seu dia?',
      'Oi, tudo bem com você hoje?',
      'Que bom te ver de novo!',
      'Olá! Eu estava esperando por esta conversa.',
      'Oi, quais são as novidades?',
      'Olá, espero que seu dia esteja indo bem.',
      'Oi! Sempre gosto das nossas conversas.',
    ],
    'ja': [
      'こんにちは！お話しできてうれしいです。',
      'やあ、声が聞けてうれしいです。',
      'こんにちは、来てくれてありがとう。',
      'こんにちは！今日はどんな一日ですか？',
      'やあ、今日の調子はどうですか？',
      'また会えてうれしいです！',
      'こんにちは！お話しするのを楽しみにしていました。',
      'やあ、最近何か新しいことはありましたか？',
      'こんにちは、すてきな一日を過ごしていますように。',
      'こんにちは！お話しするのはいつも楽しいです。',
    ],
    'ko': [
      '안녕하세요! 이야기하게 되어 반가워요.',
      '안녕하세요, 목소리를 들으니 좋네요.',
      '안녕하세요, 와 줘서 고마워요.',
      '안녕하세요! 오늘 하루는 어때요?',
      '안녕하세요, 오늘 기분은 어때요?',
      '다시 만나서 반가워요!',
      '안녕하세요! 이야기 나누기를 기다리고 있었어요.',
      '안녕하세요, 요즘 새로운 일 있어요?',
      '안녕하세요, 좋은 하루 보내고 있길 바라요.',
      '안녕하세요! 같이 이야기하는 건 언제나 즐거워요.',
    ],
  };

  static List<String> _greetingsFor(String language) =>
      _greetings[language] ?? _greetingsEn;

  /// The language a call opens in: its own, or for Auto-detect the app's
  /// language, since nothing has been said yet to detect. The greeting and the
  /// suggested topics use it; replies then follow what the learner speaks.
  String _openingLanguage(String language) => language != kCallLanguageAuto
      ? language
      : _l10n.localeName.startsWith('zh')
      ? 'zh'
      : 'en';

  /// Asks for THREE things worth talking about, each with a ready-made opening
  /// line.
  ///
  /// Offered as pills while the canned greeting plays, so the learner picks
  /// something that interests them instead of inventing a subject in a foreign
  /// language. Choosing from three is far easier than answering "what shall we
  /// chat about?", and ignoring all three costs nothing — they can just talk.
  ///
  /// Each topic needs BOTH halves: a short label for the pill, and a full
  /// spoken opener that becomes the first line of the conversation once picked.
  ///
  /// Different on every call (owner, 2026-11-24: the same three, the first
  /// nearly always about cooking): [starts], drawn at random for the call,
  /// say where to look, and [recent], the labels recent calls suggested, what
  /// to stay away from. The prompt shows the form of a label and an opener
  /// without examples to copy: its examples had been about cooking, and the
  /// same prompt every time drew them back.
  @visibleForTesting
  static String topicsPrompt(
    String lang,
    CallLevel level, {
    List<CallTopicStart> starts = const [],
    List<String> recent = const [],
  }) {
    final langName = callLanguagePromptName(lang);
    final startsBlock = starts.isEmpty
        ? ''
        : "\n\nThis call's starting points, one topic from each: "
              '${starts.map((s) => '${s.area} (${s.angle})').join('; ')}. '
              'They are areas, not labels: find a specific, everyday '
              'conversation inside each.';
    final recentBlock = recent.isEmpty
        ? ''
        : '\n\nThese topics were suggested in recent calls. Suggest none of '
              'them again, nor the same subject in other words or another '
              'language: '
              '${recent.map((label) => '"${label.replaceAll('"', "'")}"').join('; ')}.';
    return '''
Suggest THREE things to talk about with someone practising spoken $langName.

Write exactly three lines, each in this form and nothing else:
TOPIC: <4-8 word label> | <the opening line, spoken aloud>

The LABEL goes on a button. It names the particular situation, habit, choice, small problem or opinion the conversation is about — the area AND the angle on it — so someone can tell what they would actually be talking about. A bare heading that only names a category is too vague to choose between: the reader still does not know what the conversation is. Keep it a phrase, not a sentence, in your own words.

The OPENING LINE is what will actually be said out loud to start that conversation. It must be a real opener with something IN it — a small scenario, a mild dilemma, a choice, an opinion of your own — that the learner can answer immediately. "Let's talk about <the subject>" is not an opener: it names the subject and leaves the learner to find something to say about it.$startsBlock$recentBlock

Rules:
- Reply ONLY in $langName. No preamble, no numbering, no explanation.
- The three subjects must be genuinely DIFFERENT from each other. Not three angles on one subject.
- Each subject must be SPECIFIC enough to have something to say about, and ordinary enough that anyone can: everyday life, small opinions, recent experience. Not "the meaning of life", not "the weather".
- Each opening line: 15-35 words, warm, spoken style. Long enough to give them something to grab, short enough to listen to.

${level.promptDirective}''';
  }

  /// Tells the model the date and time, in UTC, and that it doesn't know
  /// the learner's.
  ///
  /// The model has no clock of its own: with the date it can answer "what
  /// day is it?" and talk about the news. The learner's local time it
  /// doesn't get (owner, 2026-11-26, DATA-59 "Call clock" A): set against
  /// when the request arrives, it told the provider the device's exact UTC
  /// offset on every reply. So it is told it doesn't know their time of
  /// day, rather than greeting them by a guess, until they say. Their date
  /// can be a day either side of UTC's, so asked the day or the date it
  /// gives UTC's and says it may differ where they are (owner, 2026-11-27,
  /// CALL-54.3 A). Reissued on every request, so a call reopened days later
  /// is not told the day it began on.
  static String _timeBlock(DateTime now) {
    const days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    final utc = now.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'It is now ${days[utc.weekday - 1]}, '
        '${utc.year}-${two(utc.month)}-${two(utc.day)}, '
        '${two(utc.hour)}:${two(utc.minute)} UTC. You do not know the local '
        'time or time zone of the person you are talking to, so do not greet '
        'them by the time of day or guess what time it is for them; if they '
        'tell you, go by what they say. Use the date when it is relevant and '
        'ignore it otherwise. Their date may be a day earlier or later than '
        "this; if they ask the day or the date, give it as UTC's and say it "
        'may differ where they are. Never announce the time unprompted.';
  }

  /// The hints instruction, appended to the REPLY prompt.
  ///
  /// Carried by the reply itself rather than fetched separately, so the hints
  /// land at the same moment the learner hears the question. A second request
  /// meant a second wait, and hints that arrive after someone has already
  /// given up are not help.
  ///
  /// It also gets better answers for free: the model is writing the hints in
  /// the same breath as the question it just asked, with the whole
  /// conversation in front of it.
  static String _hintsBlock(String langName, CallLevel level) =>
      '''


Then, on a new line, write `[hints]` followed by THREE ways the learner could START their answer, one per line, each prefixed with `- `, and nothing after them.

This does NOT shorten your reply. The reply is still 2–3 full spoken sentences, exactly as described above; only the three `- ` lines are short. Write the reply in full first.

Each of those lines names a POSITION on what you just said — a preference, a reaction, a memory, an objection — in 6 to 12 words of $langName, in the voice of the learner, starting with "I". Break off just before the reason, so they supply the "because" themselves. Make the three disagree with each other, so choosing one is a real choice. "I think…" and "I want…" are useless: the value is the opinion, not the grammar.

Example, if you had just said "I could never live somewhere without seasons":
[hints]
- I'd miss the snow at Christmas, mostly because…
- Honestly, I'd trade all four for permanent summer, since…
- I grew up somewhere with no winter, so…

Never speak the `[hints]` block or treat it as part of your reply.''';

  /// Asks for THREE different directions the learner could take the
  /// conversation next — each as an OPENING, not a finished answer.
  ///
  /// Three, not one: a single suggestion is a script, and one script is what
  /// they will read. Three that pull in different directions keep the choice
  /// theirs while removing what they were actually stuck on, which is finding
  /// anywhere to go at all.
  ///
  /// And each is only the first few words, deliberately cut off. A complete
  /// sentence handed over is the learner's turn taken away from them — they
  /// read it back, produce nothing of their own, and practise nothing. An
  /// unfinished opening does the hard part (where do I even start) and leaves
  /// the part that IS the practice: saying what they actually mean.
  @visibleForTesting
  static String hintsPrompt({
    required String lang,
    required CallLevel level,
    required String lastAssistantTurn,
    String? topic,
  }) {
    final auto = lang == kCallLanguageAuto;
    final langName = auto
        ? 'the language of the sentence below'
        : callLanguagePromptName(lang);
    final practising = auto
        ? 'a spoken language of their choice'
        : 'spoken $langName';
    // Named when the learner CHOSE it. An opener is a way into a subject, not
    // the subject itself — "I had instant noodles again, do you cook on a
    // weeknight?" reads as a question about last night, and tips written from
    // that line alone drift away from the topic that was actually picked.
    final chosen = (topic == null || topic.trim().isEmpty)
        ? ''
        : '\n\nThe learner chose this subject to talk about: "$topic". Keep '
              'the three lines on it — they are a way further INTO that subject, '
              'not just a reply to the sentence below.';
    return '''
A learner is practising $practising and has gone quiet — they cannot think of what to say next.$chosen

Give them THREE ways they could START a reply. Write each on its own line, prefixed with `- `, and write nothing else.

The learner is not short of WORDS — they are short of an ANGLE. So the value of each line is the OPINION in it, not the grammar around it. "I think…" and "I want…" are templates, and a template is what they were already stuck staring at.

Rules (do NOT repeat these back — they are instructions, not answers):
1. Each line must name a POSITION on what was just said: a preference, a reaction, a reason, a memory, an objection. Something a person could actually believe. The subject must be visible in the line — someone reading it should know what it is ABOUT without looking anywhere else.
2. Then stop just before the justification, so the learner supplies the "because…" themselves. Give them the stance; leave them the reason. That is the part worth practising, and the part that is genuinely theirs.
3. Between 6 and 12 words. Long enough to hold an actual opinion — a line under 6 words is almost always an empty template.
4. The three must DISAGREE with each other. If all three could be said by the same person in the same breath, they are one idea reworded — rewrite them so picking one is a real choice.
5. Written in $langName, in the learner's own voice, starting with "I".
6. NEVER write a line about being stuck, unsure, or out of ideas — "I don't know what to say", "I'm not sure how to answer", "I want to change the subject". The learner already knows they are stuck; that is why they are reading this. A line like that hands their own problem back to them.

These say nothing, so they are wrong: "I think…", "I want…", "I'd probably…".

SHAPE (this is a FORMAT illustration, NOT subject matter — never write about its topic):
For an unrelated line about weekend plans, a correct reply would look like:
- I'd rather stay in than make plans, mostly because…
- Honestly, I say yes to everything and regret it, since…
- I used to plan every hour of a Saturday, so…

Now do the same for the REAL sentence below. Your three lines must be ABOUT this sentence and nothing else:

"$lastAssistantTurn"

Output NOTHING but the three lines. No preamble, no restating the rules, no explanation.

${level.promptDirective}''';
  }

  /// The three suggested topics, from the model's `TOPIC:` lines.
  ///
  /// Empty when nothing usable came back — the pills are an offer, and showing
  /// one malformed suggestion is worse than showing none. [modelRef] is the
  /// model that wrote them.
  @visibleForTesting
  static List<CallTopic> parseTopics(String raw, {String? modelRef}) {
    final out = <CallTopic>[];
    for (final line in const LineSplitter().convert(raw)) {
      final l = line.trim();
      final marker = RegExp(
        r'^(?:TOPIC|话题)\s*[:：]\s*',
        caseSensitive: false,
      ).firstMatch(l);
      if (marker == null) continue;
      final body = l.substring(marker.end);
      final bar = body.indexOf('|');
      // Both halves are required: a label with no opener has nothing to say
      // when tapped, and an opener with no label has nothing to put on a pill.
      if (bar < 0) continue;
      final label = body.substring(0, bar).trim();
      final opener = body
          .substring(bar + 1)
          .trim()
          .replaceAll(RegExp(r'^["“”]|["“”]$'), '')
          .trim();
      if (label.isEmpty || opener.isEmpty) continue;
      out.add(CallTopic(label: label, opener: opener, modelRef: modelRef));
      if (out.length == 3) break;
    }
    return out;
  }

  /// The three openings, from the model's `- ` lines.
  ///
  /// Empty when nothing usable came back — the hints are an optional prop, and
  /// showing one malformed line would be worse than showing none.
  @visibleForTesting
  static List<String> parseHints(String raw) {
    // A LIST MARKER is required — `-`, `*`, `•` or `1.`, whichever the model
    // drifted to. Accepting bare lines too would let a model that ignored
    // "write nothing else" put its own preamble on screen ("Sure! Here are
    // three ways to start:") dressed as something for the learner to say.
    final marker = RegExp(r'^\s*(?:[-*•]|\d+[.)])\s+');
    final out = <String>[];
    for (final line in const LineSplitter().convert(raw)) {
      if (!marker.hasMatch(line)) continue;
      var l = line.replaceFirst(marker, '').trim();
      l = l.replaceAll(RegExp(r'^["“”]|["“”]$'), '').trim();
      // Trailing ellipsis is added at render time; strip it here so word
      // counting sees the words and not the punctuation.
      l = l.replaceFirst(RegExp(r'\s*(?:…|\.\.\.)\s*$'), '').trim();
      if (!_carriesAnIdea(l)) continue;
      out.add(l);
      if (out.length == 3) break;
    }
    return out;
  }

  /// Whether a hint actually points somewhere.
  ///
  /// A model told to "stop early" will happily stop at "I…" or "I think…",
  /// which is not a hint — it is the blank page again with two words in front
  /// of it, and it costs the learner the moment they were relying on. Better
  /// to show nothing than to show that.
  ///
  /// Three words is the floor: enough to name what the sentence is ABOUT.
  static bool _carriesAnIdea(String hint) {
    // Chinese does not put spaces between words, so splitting on whitespace
    // counts a whole sentence as ONE word and threw every zh hint away. Count
    // CJK characters directly instead — a few of those already carry more than
    // a few English words do.
    final cjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').allMatches(hint).length;
    if (cjk > 0) return cjk >= 4;
    final words = hint
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.length < 3) return false;
    // Openers that are pure scaffolding with nothing attached — the exact
    // shapes seen in practice.
    const hollow = {
      'i',
      'i think',
      'i thought',
      "i'd",
      'i would',
      "i'd probably",
      'i would probably',
      'i guess',
      'i feel',
      'i believe',
      'maybe i',
      'well i',
      'honestly i',
      'for me',
    };
    return !hollow.contains(hint.toLowerCase().replaceAll(RegExp(r'[,.]'), ''));
  }

  /// How long a learner may sit in silence before hints are offered.
  ///
  /// Long enough to be thinking, not so long they have given up. Offering
  /// instantly would answer for someone who was about to speak, and rob a
  /// pause that is often just composing a sentence; a stuck learner, though,
  /// quits well before half a minute.
  static const _hintDelay = Duration(seconds: 7);

  /// Whether tips are offered: the setting is on and a tutor is speaking.
  /// Free talk has none, whatever the setting says.
  bool get _tipsOn =>
      ref.read(callHintsProvider) &&
      !state.freeTalk &&
      ref.read(callLevelProvider).isTutor;

  Timer? _hintTimer;

  /// Starts the countdown to offering hints for this turn.
  ///
  /// Cancelled the moment the learner makes a sound, so hints only ever appear
  /// for someone who genuinely said nothing.
  void _armHints() {
    _hintTimer?.cancel();
    if (!_tipsOn) return;
    _hintTimer = Timer(_hintDelay, () {
      if (_stopped || !ref.mounted) return;
      if (state.phase != CallPhase.listening) return;
      // Re-read the setting: the toggle sits in the top bar SO THAT it can be
      // hit mid-call, and the most likely moment to switch hints off is while
      // waiting for a set you have decided you do not want. Checking only at
      // arming time let that already-pending request land anyway.
      if (!_tipsOn) return;
      // Started talking while the timer ran — they are not stuck.
      if (state.partialTranscript.trim().isNotEmpty) return;
      // Topics outrank hints. A learner still looking at three unanswered
      // pills is not stuck for something to say — they are choosing — and
      // firing hints here would clutter that choice.
      if (state.topics.isNotEmpty) return;
      unawaited(_generateHints());
    });
  }

  /// Called as soon as the learner speaks: no hints for someone already going,
  /// and no topic pills either.
  ///
  /// Ignoring the suggestions and just talking is a first-class way to start —
  /// the pills must get out of the way for it, not sit there over a
  /// conversation that has already begun.
  void _cancelHints({bool clearState = true}) {
    _requests.cancel(_hintKey);
    if (clearState) _syncRequestState();
    _hintPendingQuestion = null;
    _hintTimer?.cancel();
    _hintTimer = null;
    _hintsAfterSpeak = const [];
    _hintsAfterSpeakTurn = null;
    if (clearState && ref.mounted) {
      state = state.copyWith(hints: const []);
    }
  }

  /// Takes the topic pills away, once the learner has answered the question
  /// they were asking.
  ///
  /// Separate from [_cancelHints] because the two answer different questions.
  /// A hint says "you have gone quiet mid-conversation", so the first sound
  /// out of someone retracts it. A topic pill says "this call has not started
  /// yet" — and that is still true through a cough, a keyboard, or a car
  /// outside.
  ///
  /// Sharing one cancel meant VAD retracted the pills, and VAD fires on far
  /// more than deliberate speech. A learner who took a few seconds to choose
  /// watched their options vanish for no reason they could see, with nothing
  /// to bring them back: topics are generated once per call.
  void _dismissTopics() {
    _cancelRequest(_topicKey);
    _topicsPending = false;
    if (state.topics.isNotEmpty) {
      AppLog.log(
        'call',
        'topics dismissed count=${state.topics.length} '
            'phase=${state.phase.name} partialChars='
            '${state.partialTranscript.trim().length}',
      );
      state = state.copyWith(topics: const []);
    }
  }

  /// The most recent assistant turn that actually said something — what the
  /// learner is stuck replying to. Null when the user hid it: tips about a
  /// hidden line would show it again in other words.
  ({String id, String text})? _lastSpokenAssistantTurn() {
    for (var i = state.turns.length - 1; i >= 0; i--) {
      final t = state.turns[i];
      if (t.role == Role.assistant &&
          !t.streaming &&
          !t.cancelled &&
          t.text.trim().isNotEmpty) {
        return t.hidden ? null : (id: t.id, text: t.text);
      }
    }
    // Before the first real exchange, the only thing said was the opener.
    final opener = _spokenOpener;
    if (opener != null && opener.trim().isNotEmpty) {
      return (id: _openerId, text: opener);
    }
    return null;
  }

  /// The opener the app SPOKE, which lives nowhere else: it is deliberately
  /// kept out of `turns`. Null until a call has greeted.
  String? _spokenOpener;

  /// The topic the learner PICKED, if they picked one.
  ///
  /// The opener alone does not carry the subject: "I had instant noodles again
  /// — do you cook on a weeknight?" reads as a question about last night, so
  /// the tips answered that one line and drifted off the topic the learner
  /// actually chose. Kept so the tips can be about "Cooking when you cannot be
  /// bothered" rather than about noodles.
  String? _pickedTopic;

  /// A stable id for the opener, so a hint generated for it can be discarded
  /// once a real turn has replaced it.
  static const _openerId = '__opener__';

  /// Fetches hint openings for the current turn, best-effort.
  ///
  /// The 35-second deadline also bounds explicit Show tips requests; failures
  /// are logged without interrupting the conversation or showing a notice.
  Future<void> _generateHints() async {
    // Guarded before ANY ref read: this is fired from timers and from
    // fire-and-forget futures, either of which can outlive the provider.
    if (_stopped || !ref.mounted) return;
    // Checked HERE rather than only at the call sites: this is reached from
    // the quiet timer AND from resuming a reopened conversation, and a setting
    // enforced at each caller is one caller away from being missed.
    if (!_tipsOn) return;
    // Topics outrank hints: a hint request raised while pills are still on
    // screen would compete with the very suggestions the learner is reading.
    // Checked here rather than at each call site: this is
    // reached from a timer, from a resumed conversation, and from a reply that
    // carried no tips.
    if (_topicsPending || state.topics.isNotEmpty) {
      AppLog.log(
        'call',
        'hints deferred for topics pending=$_topicsPending '
            'shown=${state.topics.length}',
      );
      return;
    }
    final modelRef = _replyModelRef;
    if (_stopped || !ref.mounted) return;
    if (modelRef == null) return;
    final last = _lastSpokenAssistantTurn();
    if (last == null) return;
    final forTurn = last.id;
    if (_hintPendingQuestion == forTurn) return;
    final ticket = _beginRequest(_hintKey);
    final callEpoch = _callEpoch;
    final producingTurn = _turnId;
    _hintPendingQuestion = forTurn;
    final cancel = LlmCancelToken();
    _requests.attach(_hintKey, ticket, cancel);
    try {
      final buf = StringBuffer();
      await ref
          .read(llmServiceProvider)
          .chat(
            ChatTurnRequest(
              modelRef: modelRef,
              messages: [
                Message(
                  role: Role.user,
                  parts: [
                    TextPart(
                      hintsPrompt(
                        lang: state.language,
                        level: ref.read(callLevelProvider),
                        lastAssistantTurn: last.text,
                        topic: _pickedTopic,
                      ),
                    ),
                  ],
                ),
              ],
              temperature: 0.9,
              reasoning: ReasoningEffort.minimal,
              // No ceiling. Measured on gemini-3.6-flash with this exact
              // prompt: 2177 completion tokens, of which 2131 were REASONING and
              // 46 were the three lines. Every cap tried here (120, 400, even
              // 4096) was sized for the answer and eaten by the thinking, which
              // is what left one tip on screen.
              //
              // Costs nothing to omit: a model stops when it is done, and this
              // asks for three short lines.
              maxOutputTokens: null,
            ),
            cancel: cancel,
          )
          .forEach((e) {
            if (ticket.isStale || cancel.isCancelled) return;
            if (e is StreamError) throw e.error;
            if (e is TextDelta) buf.write(e.text);
          })
          // Cold local measurement: first token at 23.9s, complete list about
          // a second later. The old 25s wall cut the stream between those two
          // events and discarded a result that had already started arriving.
          // 35s keeps a bounded failure while leaving real decode headroom.
          .timeout(ref.read(callHintTimeoutProvider));
      if (!ref.mounted ||
          _stopped ||
          ticket.isStale ||
          cancel.isCancelled ||
          callEpoch != _callEpoch ||
          !_tipsOn) {
        return;
      }
      // The conversation moved on while we were generating — hints for a turn
      // that has passed would be advice about the wrong thing.
      if (_lastSpokenAssistantTurn()?.id != forTurn) return;
      if (state.partialTranscript.trim().isNotEmpty ||
          _turnText.trim().isNotEmpty) {
        return;
      }
      final hints = parseHints(buf.toString());
      if (hints.isEmpty) return;
      if (state.phase == CallPhase.speaking) {
        _hintsAfterSpeak = hints;
        _hintsAfterSpeakTurn = producingTurn;
      } else {
        if (state.phase != CallPhase.listening) return;
        state = state.copyWith(hints: hints);
      }
    } catch (error, stack) {
      if (ref.mounted && ticket.isCurrent && !cancel.isCancelled) {
        AppLog.error('call', 'hint request failed', error, stack);
      }
    } finally {
      cancel.cancel();
      if (ticket.isCurrent) {
        _hintPendingQuestion = null;
      }
      _releaseRequest(_hintKey, ticket);
    }
  }

  String? _hintPendingQuestion;

  /// The labels of the topics recent calls suggested, oldest first
  /// ([CallRecentTopics]): read from the settings once, as a call starts,
  /// then kept here.
  List<String>? _recentTopics;

  Future<List<String>> _recentTopicLabels() async => _recentTopics ??=
      await CallRecentTopics.load(ref.read(settingsRepoProvider));

  /// Adds [topics]' labels to the recent ones, here and in the settings.
  Future<void> _rememberTopics(List<CallTopic> topics) async {
    final labels = CallRecentTopics.remember(
      await _recentTopicLabels(),
      topics.map((t) => t.label),
    );
    _recentTopics = labels;
    if (!ref.mounted) return;
    await CallRecentTopics.save(ref.read(settingsRepoProvider), labels);
  }

  /// Fetches three suggested topics, shown as pills while the greeting plays.
  ///
  /// Best-effort and entirely off the critical path: the canned greeting is
  /// already speaking, and a learner who ignores the pills just starts talking.
  /// Failures are reported without blocking the spoken conversation.
  Future<void> _generateTopics() async {
    if (_topicsPending) {
      AppLog.log('call', 'topics start ignored: request already pending');
      return;
    }
    _topicsPending = true;
    final epoch = _callEpoch;
    final started = DateTime.now();
    if (_stopped || !ref.mounted) {
      _topicsPending = false;
      AppLog.log('call', 'topics aborted before start: controller stopped');
      return;
    }
    final modelRef = _replyModelRef;
    if (_stopped || !ref.mounted || epoch != _callEpoch) {
      if (epoch == _callEpoch) _topicsPending = false;
      return;
    }
    // Logged, not silent. Every exit below looks identical from the outside —
    // no pills, no error — so "the topics never appeared" was previously
    // undiagnosable without attaching a debugger.
    if (modelRef == null) {
      _topicsPending = false;
      AppLog.log('call', 'topics skipped: no reply model configured');
      unawaited(_generateHints());
      return;
    }
    final forLanguage = state.language;
    // Where this call's topics start, drawn afresh each call, and what
    // recent calls suggested, for this one to stay away from ([start] has
    // read them).
    final starts = pickCallTopicStarts(ref.read(callTopicRandomProvider));
    final recent = _recentTopics ?? const <String>[];
    final ticket = _beginRequest(_topicKey);
    final cancel = LlmCancelToken();
    _requests.attach(_topicKey, ticket, cancel);
    AppLog.log(
      'call',
      'topics request start model=$modelRef language=$forLanguage '
          'phase=${state.phase.name} turns=${state.turns.length}',
    );
    try {
      final buf = StringBuffer();
      var firstTokenLogged = false;
      await ref
          .read(llmServiceProvider)
          .chat(
            ChatTurnRequest(
              modelRef: modelRef,
              messages: [
                Message(
                  role: Role.user,
                  parts: [
                    // Auto-detect has heard nothing yet: the topics follow
                    // the greeting's language.
                    TextPart(
                      topicsPrompt(
                        _openingLanguage(forLanguage),
                        ref.read(callLevelProvider),
                        starts: starts,
                        recent: recent,
                      ),
                    ),
                  ],
                ),
              ],
              // The providers' own default: the starts and the recent topics
              // keep suggestions on everyday ground, and 0.9, under it, drew
              // the same three from the same prompt.
              temperature: 1.0,
              // No ceiling. Three openers of up to 35 words each, and on a
              // reasoning model the thinking is billed to the same budget — any
              // number here is a guess at how long it will think, and every
              // guess so far has truncated the list.
              maxOutputTokens: null,
              // Measured on gemini-3.6-flash: minimal effort answered a prompt
              // like this in ~1.5s versus ~7s at default, with no loss of
              // quality. Nothing here needs deliberation.
              reasoning: ReasoningEffort.minimal,
            ),
            cancel: cancel,
          )
          .forEach((e) {
            if (ticket.isStale || cancel.isCancelled) return;
            if (e is StreamError) throw e.error;
            if (e is TextDelta) {
              if (!firstTokenLogged) {
                firstTokenLogged = true;
                AppLog.log(
                  'call',
                  'topics first token after '
                      '${DateTime.now().difference(started).inMilliseconds}ms',
                );
              }
              buf.write(e.text);
            }
          })
          .timeout(const Duration(seconds: 25));
      if (cancel.isCancelled ||
          ticket.isStale ||
          _stopped ||
          !ref.mounted ||
          epoch != _callEpoch) {
        if (epoch == _callEpoch) _topicsPending = false;
        AppLog.log(
          'call',
          'topics dropped after generation: controller stopped '
              'elapsedMs=${DateTime.now().difference(started).inMilliseconds}',
        );
        return;
      }
      // The language changed while we were generating: topics in the wrong
      // language are worse than none.
      if (state.language != forLanguage) {
        _topicsPending = false;
        AppLog.log('call', 'topics dropped: language changed mid-generation');
        return;
      }
      // Too late to matter — they are already talking.
      if (state.turns.any((t) => t.role == Role.user)) {
        _topicsPending = false;
        AppLog.log('call', 'topics dropped: the learner already spoke');
        return;
      }
      final topics = parseTopics(buf.toString(), modelRef: modelRef);
      if (topics.isEmpty) {
        _topicsPending = false;
        // Lazy: the raw buffer dump is only worth the cost of building it
        // (and only worth writing to the debug log at all — it can hold
        // whatever the model generated) when a debug build is actually
        // reading the log.
        AppLog.logLazy(
          'call',
          () =>
              'topics unparseable (${buf.length} chars): ${buf.toString().trim()}',
        );
        // The learner has already waited longer than the normal quiet window.
        // A second seven-second wait after the better offer failed is punitive.
        unawaited(_generateHints());
        return;
      }
      if (ticket.isStale || epoch != _callEpoch) return;
      _topicsPending = false;
      state = state.copyWith(topics: topics);
      unawaited(_rememberTopics(topics));
      // Lazy: the `.map().join()` walks every topic on every successful
      // generation — cheap once, but there is no reason to pay it when
      // nothing is reading the debug log.
      AppLog.logLazy(
        'call',
        () =>
            'topics shown count=${topics.length} '
            'elapsedMs=${DateTime.now().difference(started).inMilliseconds} '
            'labels=${topics.map((t) => t.label).join(' | ')}',
      );
    } catch (e) {
      // The pills stay an offer rather than a promise, so nothing is shown —
      // but a 25-second timeout and a dead provider are different problems,
      // and neither was distinguishable before.
      if (cancel.isCancelled ||
          ticket.isStale ||
          epoch != _callEpoch ||
          _stopped ||
          !ref.mounted) {
        return;
      }
      _topicsPending = false;
      AppLog.log(
        'call',
        'topics failed elapsedMs='
            '${DateTime.now().difference(started).inMilliseconds}: $e',
      );
      // A call too long for the model: Call's session words, as its reply
      // gives them (owner, 2026-11-19, CALL-50.2 A).
      final notice = describeErrorNotice(
        _l10n,
        e,
        context: ErrorContext.session,
      );
      // A cancel Call didn't make itself (the provider's, or Dio's) has no
      // words: a notice with none says nothing, so none is raised.
      if (notice.message.isNotEmpty) {
        Report.error(
          ref,
          'call',
          notice.message,
          summary: notice.summary,
          error: e,
          dedupeKey: 'call.topics.error',
        );
      }
      // Immediate fallback: the topic request already consumed up to 25s.
      unawaited(_generateHints());
    } finally {
      cancel.cancel();
      if (ticket.isCurrent) _topicsPending = false;
      _releaseRequest(_topicKey, ticket);
    }
  }

  /// Speaks the canned greeting IMMEDIATELY, and fetches topic suggestions
  /// behind it.
  ///
  /// The two run in parallel on purpose. The greeting needs no model, so it can
  /// start the moment the call does; the topics take seconds, and they arrive
  /// as pills while the greeting is still playing. Generating the first spoken
  /// line used to cost 6-12 seconds of silence, which is the worst possible
  /// moment to spend them.
  void _greet() {
    final list = _greetingsFor(_openingLanguage(state.language));
    final text = list[DateTime.now().microsecond % list.length];
    if (_stopped || !ref.mounted) return;
    final turnId = ++_turnId;
    // Suggestions, in parallel with the voice that is about to speak. Free
    // talk suggests none: there is nothing to practise, and the person came
    // with their own subject.
    if (!state.freeTalk) unawaited(_generateTopics());
    // Also kept here for the hints: the first silence of a call — right after
    // the opener — is the likeliest moment for a learner to freeze, and the
    // tips need to know what they are answering.
    _spokenOpener = text;
    // A canned greeting is not a topic — anything the learner picked earlier
    // no longer applies.
    _pickedTopic = null;
    // Shown as a real turn, not just spoken. It is the tutor's first line and
    // the learner is expected to answer it — and when it was audio only, a TTS
    // failure left NOTHING on screen: no bubble, no error, indistinguishable
    // from the app doing nothing at all.
    //
    // Flagged as an opener so it stays out of the model's history; it is saved
    // with the call only once the learner has spoken (see [CallTurn.opener]).
    state = state.copyWith(
      phase: CallPhase.speaking,
      turns: [
        ...state.turns,
        CallTurn(
          // Globally unique: call_turns.id is the table primary key, while
          // _turnId restarts at 0 with every app process. `opener_1` therefore
          // collided with an older session after restart and rolled back the
          // entire snapshot.
          id: CallTurn.greetingId(_sessionId ?? 'live', turnId),
          role: Role.assistant,
          text: text,
          opener: true,
        ),
      ],
    );
    _speakDone = false;
    // The greeting is a one-shot `speakCall`, not a streamed reply — no sink,
    // no half-built turn to finalize. Clear any leftover finalizer so a
    // TtsError on THIS utterance can't reach back into a previous turn.
    _pendingReplyFinalize = null;
    _ttsSub = ref
        .read(speechServiceProvider)
        .speakCall(text, localeId: state.language)
        .listen(
          (event) {
            if (event is TtsError) {
              _handleTtsError(turnId, event.cause ?? StateError(event.message));
            } else if (event is TtsUnsupportedScript) {
              _warnSkippedScript(turnId, event.script);
            } else if (event is TtsCompleted) {
              _warnSkippedSentences(turnId, event.skipped);
            }
          },
          onError: (Object error) {
            _handleTtsError(turnId, error);
            _afterSpeak(turnId);
          },
          onDone: () => _afterSpeak(turnId),
        );
  }

  /// Serializes [_persist] so overlapping (often fire-and-forget) snapshots
  /// never run concurrently against drift's background sqlite isolate. drift
  /// queues queries internally, but chaining here keeps writes strictly
  /// one-at-a-time and deterministic.
  Future<void> _persistLock = Future<void>.value();

  /// In-flight turn-audio saves, tracked so the call-start orphan sweep can
  /// wait them out: the sweep builds its keep-set from the persisted rows,
  /// and a save that lands after that read would have its just-written clip
  /// swept out from under the row it is about to update.
  final Set<Future<void>> _inFlightAudioSaves = {};

  /// Runs the orphan sweep for turn audio (clips whose owning turn row
  /// vanished), serialized against the saves it could race.
  ///
  /// Every save that began before this call must LAND first — its blob write
  /// AND its row update — or the sweep's keep-set, read from the rows, would
  /// miss the ref the save is about to attach and set the live clip aside. And
  /// the sweep itself must complete before [start] proceeds: no new capture
  /// (and so no new save) can begin until it has. Failures degrade to a log —
  /// the sweep is housekeeping, and a failed sweep must not block a call.
  Future<void> _sweepOrphanedTurnAudio() async {
    final pending = _inFlightAudioSaves.toList();
    if (pending.isNotEmpty) {
      try {
        await Future.wait(pending);
      } catch (_) {
        // A failed save already degraded honestly on its own; it must not
        // block the sweep or the call.
      }
    }
    try {
      await ref.read(callRepoProvider).sweepOrphanedAudio();
    } catch (e) {
      AppLog.log('call', 'orphan turn-audio sweep failed: $e');
    }
  }

  int _loadEpoch = 0;

  /// Persist the current conversation under [_sessionId] (best-effort snapshot).
  /// Serialized via [_persistLock] so calls never overlap.
  Future<void> _persist({bool finalSave = false}) {
    final next = _activity.run(
      () => _persistLock.then((_) => _doPersist(finalSave: finalSave)),
    );
    // Keep the chain alive even if one persist throws.
    _persistLock = next.catchError((_) {});
    return next;
  }

  Future<void> _doPersist({required bool finalSave}) async {
    if (!ref.mounted) return;
    final id = _sessionId;
    if (id == null || _deletedSessions.contains(id)) return;
    // A call only becomes history once the learner SPEAKS and STT commits real
    // text. Listening to the greeting, browsing or choosing topics, and then
    // leaving is treated as deliberate abandonment: no row, no recovery, no
    // draft. Once a user turn exists, the whole timeline that led to it —
    // greeting and optional topic opener included — is worth preserving.
    final hasUserTurn = state.turns.any(
      (t) => t.role == Role.user && t.text.trim().isNotEmpty,
    );
    if (!hasUserTurn) return;
    try {
      await ref
          .read(callRepoProvider)
          .saveSession(
            sessionId: id,
            language: state.language,
            // Once the learner has answered, the greeting is part of the
            // conversation's chronology. The `opener` flag only says it was a
            // canned start, not that it should disappear from a saved call.
            turns: state.turns,
            // The subject the learner CHOSE, when they tapped a pill. A call
            // has no opening prompt to title from, and the first thing said
            // back to a greeting is usually "hi" — so a declared topic is the
            // best title available, and the only one that needs no guessing.
            topic: _pickedTopic,
          );
      final learnerTurns = state.turns
          .where(
            (t) =>
                t.role == Role.user && !t.cancelled && t.text.trim().isNotEmpty,
          )
          .length;
      // A title is due after three learner turns, or at End's final save. A
      // paused call's save titles it once one is due too (REG-215): a shorter
      // call keeps its provisional name until End, where more of it is known.
      if ((finalSave || !_stopped) &&
          _sessionId == id &&
          (learnerTurns >= 3 || finalSave) &&
          !_titleRequests.keys.contains(('title', id)) &&
          !_titledSessionIds.contains(id)) {
        unawaited(_maybeGenerateTitle(id));
      }
    } catch (e, stack) {
      AppLog.log('call', 'save failed: $e');
      _saveFailed(id, e, stack);
    }
  }

  /// The call whose failed save has been said, so it is said once per call.
  String? _saveFailureSaidFor;

  /// Says once per call that a save of call [callId] failed: its snapshot,
  /// a turn's recording or its ref, or a pronunciation result. The call goes
  /// on and later saves keep trying; on a full disk the notice says "Not
  /// enough storage space. Free some space and try again.", else "Something
  /// went wrong.", as Chat's does (owner, 2026-11-30, CALL-58 B). A call
  /// Delete took ([detachSessionForDeletion]) has nothing to say.
  void _saveFailed(String? callId, Object error, [StackTrace? stack]) {
    final call = callId ?? _sessionId;
    if (!ref.mounted ||
        call == null ||
        _deletedSessions.contains(call) ||
        _saveFailureSaidFor == call) {
      return;
    }
    _saveFailureSaidFor = call;
    final notice = describeErrorNotice(
      _l10n,
      error,
      context: ErrorContext.session,
    );
    Report.error(
      ref,
      'call',
      notice.message,
      summary: notice.summary,
      error: error,
      stack: stack,
      dedupeKey: 'call.save.error',
    );
  }

  /// The session id that has already been given a written title.
  ///
  /// Keyed by SESSION rather than a bare flag: a controller outlives the call
  /// it is running, so a boolean set on the first conversation silently
  /// suppressed titling for every session opened after it.
  final Set<String> _titledSessionIds = {};
  final Set<String> _titleAttemptedSessionIds = {};

  /// Names the session with its text-capable model through the shared helper.
  ///
  /// A call cannot be titled from an opening prompt — it has none — so
  /// [saveSession] falls back to the learner's first substantial sentence. That
  /// is a stand-in for a headline, not a headline: "I have been reading about
  /// the Roman aqueducts" says what was said, where "Roman aqueducts" says what
  /// the call was ABOUT, which is what a history row is scanned for.
  ///
  /// Skipped entirely when the learner tapped a topic. That is the subject
  /// DECLARED, and there is nothing for a model to improve on.
  /// It starts by itself as the call goes on, so it waits for a running backup.
  Future<void> _maybeGenerateTitle(String sessionId) =>
      _activity.run(() => _requestTitle(sessionId), automatic: true);

  Future<void> _requestTitle(String sessionId) async {
    if (_titledSessionIds.contains(sessionId) ||
        _titleAttemptedSessionIds.contains(sessionId)) {
      return;
    }
    _titleAttemptedSessionIds.add(sessionId);
    if ((_pickedTopic ?? '').trim().isNotEmpty) return;
    final key = ('title', sessionId);
    final ticket = _titleRequests.begin(key);
    final cancel = LlmCancelToken();
    _titleRequests.attach(key, ticket, cancel);
    try {
      await _generateTitle(sessionId, ticket, cancel);
    } finally {
      if (ticket.isStale || cancel.isCancelled) {
        _titleAttemptedSessionIds.remove(sessionId);
      }
      cancel.cancel();
      _titleRequests.release(key, ticket);
    }
  }

  Future<void> _generateTitle(
    String sessionId,
    OperationTicket ticket,
    LlmCancelToken cancel,
  ) async {
    final repo = ref.read(callRepoProvider);
    final llm = ref.read(llmServiceProvider);
    final settings = ref.read(settingsRepoProvider);
    var titleModelRef = _modelFor(freeTalk: state.freeTalk);
    final turns = List<CallTurn>.of(state.turns);

    // Everything this call depends on is read from state ONCE, here, before
    // the first await. What follows is a settings read and a model call, and
    // the learner can hang up or open a saved session during either — after
    // which `state` is a DIFFERENT conversation, and a titler still reading it
    // would name this session from another one's words.
    final existing = await repo.sessionById(sessionId);
    if (ticket.isStale ||
        !ref.mounted ||
        _deletedSessions.contains(sessionId)) {
      return;
    }
    if (existing?.title.isNotEmpty ?? false) {
      _titledSessionIds.add(sessionId);
      return;
    }
    // A hidden line (Report → Hide) is never sent to name the call.
    final spoken = turns
        .where(
          (t) =>
              !t.opener &&
              !t.cancelled &&
              !t.hidden &&
              t.text.trim().isNotEmpty,
        )
        .toList();
    final recent = spoken.length > 6
        ? spoken.sublist(spoken.length - 6)
        : spoken;
    final transcript = recent
        .map((t) => '${t.role == Role.user ? 'A' : 'B'}: ${t.text.trim()}')
        .join('\n');
    if (transcript.isEmpty) return;
    titleModelRef = await sessionTitleModel(
      settings,
      providers: ref.read(providerRepoProvider),
      fallback: titleModelRef,
    );

    if (ticket.isStale ||
        !ref.mounted ||
        titleModelRef == null ||
        titleModelRef.isEmpty) {
      return;
    }
    String? title;
    try {
      title = await generateSessionTitle(
        llm: llm,
        modelRef: titleModelRef,
        userText: transcript,
        assistantText: '',
        instruction: 'this spoken conversation',
        logTag: 'call',
        cancel: cancel,
      ).timeout(const Duration(seconds: 15));
    } catch (e, st) {
      // Best-effort, but LOGGED: swallowing this silently made a broken titler
      // look like titling that simply was not very good, since the session
      // keeps its transcript-derived fallback name either way.
      AppLog.error('call', 'session-model titling failed', e, st);
      return;
    }

    if (ticket.isStale ||
        cancel.isCancelled ||
        title == null ||
        _deletedSessions.contains(sessionId) ||
        !ref.mounted) {
      return;
    }
    // Hidden while the title request was out: the call stays untitled.
    if (await _anyHidden(sessionId, {for (final t in recent) t.id}) ||
        ticket.isStale ||
        !ref.mounted) {
      return;
    }
    final bool written;
    try {
      // Only while the session is still untitled: a rename made while the
      // model was writing this one is the user's choice and stays.
      written = await repo.setTitleIfUntitled(sessionId, title);
    } catch (error, stack) {
      AppLog.error('call', 'session-model title save failed', error, stack);
      return;
    }
    if (written && ticket.isCurrent && ref.mounted && _sessionId == sessionId) {
      _titledSessionIds.add(sessionId);
      state = state.copyWith(title: title);
    }
  }

  /// End the call and save its conversation, without reopening the microphone.
  Future<void> endCall() async {
    state = state.copyWith(clearError: true);
    await stop();
    if (ref.mounted && !state.active && !_starting) await reviewCorrections();
  }

  /// Start a fresh session (History "New"): stop the current one, clear turns,
  /// and begin a new persisted session.
  ///
  /// [paused] keeps the new session paused instead: it starts, greeting
  /// included, at the tap that resumes it, and a hide's [pausedByHide] stays.
  /// Options' language change on a paused call uses it, so the microphone never
  /// opens without a tap (CALL-32.2; CALL-32.9).
  Future<void> newSession({
    String? language,
    bool restart = true,
    bool paused = false,
  }) async {
    final generation = ++_loadEpoch;
    final lang = language ?? state.language;
    final hidden = _pausedByHide;
    _sessionSwitches++;
    try {
      await stop();
      if (!ref.mounted || generation != _loadEpoch) return;
      _sessionId = null;
      _pickedTopic = null;
      // A new session, not a step of the turn loop: kept paused, it opens
      // neither the microphone nor the voice until [resume] starts it.
      state = CallState(
        language: lang,
        muted: _muted,
        phase: paused ? CallPhase.paused : CallPhase.idle,
        freeTalk: !ref.read(callLevelProvider).isTutor,
      );
      if (paused) {
        _startOnResume = true;
        _pausedByHide = hidden;
        return;
      }
    } finally {
      _sessionSwitches--;
    }
    if (restart && ref.mounted && generation == _loadEpoch) {
      await start(language: lang);
    }
  }

  /// Sets the level ([callLevelProvider]). Among the tutor levels it applies
  /// from the next turn, as it always has. Across Free talk it is another
  /// kind of call, so a new call of that kind starts, as a Language change
  /// does: a live call goes on as a new one, a paused one stays paused until
  /// Tap to resume, and a conversation left on screen gives way to an empty
  /// call (owner, 2026-11-24). A call still starting starts again as the new
  /// kind (owner, 2026-11-25, REG-312.2 A).
  Future<void> changeLevel(CallLevel level) async {
    final wasFree = callIsFreeTalk(state, ref.read(callLevelProvider));
    await ref.read(callLevelProvider.notifier).set(level);
    if (!ref.mounted || wasFree == !level.isTutor) return;
    final current = state;
    // A tutor call refused for want of a reply model says nothing true at
    // Free talk, which talks only with its own model: the switch drops that
    // error and its watch (owner, 2026-11-27, REG-314.2 A). Its pop-up, if
    // still up, goes at once; a different one raised since stays, and
    // Notifications keeps the error (owner, 2026-11-27, CALL-TOAST B). So
    // for an empty call and for one with turns on screen alike (opened from
    // History, ended, or one whose reply model went away mid-call), which
    // gives way to an empty call below (CALL-55 line 5).
    final free = !level.isTutor;
    final refusedTutor =
        free && current.error == _noReplyModelError(freeTalk: false);
    if (refusedTutor) _dropNoReplyModelRefusal();
    if (!current.active && !_starting && current.turns.isEmpty) {
      // With no Free talk model, one chosen in the top bar starts the empty
      // call, as after a refused Free talk start (REG-314.2 A).
      state = state.copyWith(freeTalk: free, clearError: refusedTutor);
      if (refusedTutor && _modelFor(freeTalk: true) == null) {
        _startOnFreeTalkModel();
      }
      return;
    }
    await newSession(
      restart: current.active || _starting,
      paused: current.phase == CallPhase.paused,
    );
    // The empty Free talk call a refused call with turns on screen gave way
    // to starts on a model chosen in the top bar too, as the empty branch
    // above does (CALL-59 line 4).
    if (refusedTutor &&
        ref.mounted &&
        !state.active &&
        !_starting &&
        state.turns.isEmpty &&
        _modelFor(freeTalk: true) == null) {
      _startOnFreeTalkModel();
    }
  }

  /// Takes a tutor call's "No model is set to reply" refusal's pop-up down
  /// if it is still up, and stops watching for a reply model (CALL-TOAST B;
  /// REG-314.2 A). The error itself goes with the call's state.
  void _dropNoReplyModelRefusal() {
    if (_noReplyModelToast case final toast?) {
      _noReplyModelToast = null;
      ref.read(notificationServiceProvider.notifier).closeToast(toast);
    }
    _stopWatchingForReplyModel();
  }

  /// A [newSession] kept paused: [resume] starts it rather than listening.
  bool _startOnResume = false;

  /// Load a saved session's turns into view (History reopen). Does NOT auto-arm
  /// the mic — it opens in idle so the user can review, then tap to continue.
  Future<void> loadSession(String sessionId) async {
    final loadEpoch = ++_loadEpoch;
    _sessionSwitches++;
    try {
      await stop();
      if (!ref.mounted || loadEpoch != _loadEpoch) return;
      _callEpoch++;
      _pickedTopic = null;
      final saved = await ref.read(callRepoProvider).sessionById(sessionId);
      final turns = await ref.read(callRepoProvider).loadTurns(sessionId);
      if (!ref.mounted ||
          loadEpoch != _loadEpoch ||
          _deletedSessions.contains(sessionId)) {
        return;
      }
      _sessionId = sessionId;
      if (saved?.title.isNotEmpty ?? false) _titledSessionIds.add(sessionId);
      // A call said at Free talk: its turns say so (CallTurn.freeTalk).
      final freeTalk = turns.any((t) => t.freeTalk);
      // Tips and topics are transient affordances for starting/responding NOW.
      // copyWith carried the PREVIOUS session's into history, where pills from a
      // new call appeared over a saved conversation that never offered them.
      //
      state = state.copyWith(
        phase: CallPhase.idle,
        // A pronunciation check still running keeps Retry away from its turn
        // (REG-291 line 2).
        turns: [
          for (final t in turns)
            _pronCancels.containsKey(t.id) ? t.copyWith(pronPending: true) : t,
        ],
        title: saved?.title ?? '',
        language: saved?.language ?? state.language,
        hints: const [],
        topics: const [],
        reviewing: false,
        clearError: true,
        freeTalk: freeTalk,
      );
      // The level follows the call opened: Free talk for a Free talk call,
      // the last tutor level for a tutor's, so it goes on as it was.
      await ref
          .read(callLevelProvider.notifier)
          .matchSession(freeTalk: freeTalk);
      if (!ref.mounted || loadEpoch != _loadEpoch) return;
      // Kick a review pass so grammar chips fill in for un-reviewed turns.
      unawaited(reviewCorrections());
    } finally {
      _sessionSwitches--;
    }
  }

  /// Gives [sessionId] the title the user typed. It replaces the generated
  /// one, and no later titling pass writes over it: that pass only fills an
  /// empty title.
  Future<void> renameSession(String sessionId, String title) async {
    _titledSessionIds.add(sessionId);
    _titleRequests.cancel(('title', sessionId));
    await ref.read(callRepoProvider).setTitle(sessionId, title);
    if (ref.mounted && _sessionId == sessionId) {
      state = state.copyWith(title: title.trim());
    }
  }

  Set<String> get pendingDeletionIds =>
      ref.read(callPendingDeletionIdsProvider);

  void cancelSessionDeletion(String sessionId) =>
      ref.read(callPendingDeletionIdsProvider.notifier).remove(sessionId);

  /// Identifies the empty call [detachSessionForDeletion] leaves in place of
  /// the deleted one; pass it to [canRestoreDetached] at Undo.
  ({int call, int load}) get detachedReplacement =>
      (call: _callEpoch, load: _loadEpoch);

  /// Whether Undo may reopen the deleted call: nothing has replaced the empty
  /// call left in its place. Starting a call or opening a session counts;
  /// pausing or muting the empty call does not.
  bool canRestoreDetached(({int call, int load}) replacement) =>
      _sessionId == null &&
      !state.active &&
      state.turns.isEmpty &&
      replacement == detachedReplacement;

  Future<void> detachSessionForDeletion(String sessionId) async {
    _titleRequests.cancel(('title', sessionId));
    _stopPronunciation(sessionId);
    ref.read(callPendingDeletionIdsProvider.notifier).add(sessionId);
    if (_sessionId != sessionId) return;
    _stopped = true;
    _starting = false;
    // Persist what was already visible before clearing the old conversation.
    // Teardown's later finalizer cannot find its bubble after state is reset.
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    final snapshot = state;
    final topic = _pickedTopic;
    final repo = ref.read(callRepoProvider);
    final saving = _persistLock.then(
      (_) => repo.saveSession(
        sessionId: sessionId,
        language: snapshot.language,
        turns: snapshot.turns,
        topic: topic,
      ),
    );
    _persistLock = saving.catchError((_) {});
    _sessionId = null;
    _loadEpoch++;
    _pickedTopic = null;
    final closing = _teardown();
    state = CallState(language: state.language, muted: _muted);
    await saving;
    await closing;
  }

  Future<void> deleteSession(String sessionId) async {
    _titleRequests.cancel(('title', sessionId));
    _stopPronunciation(sessionId);
    _deletedSessions.add(sessionId);
    if (_sessionId == sessionId) {
      _sessionId = null;
      final generation = ++_loadEpoch;
      _stopped = true;
      _starting = false;
      _hintsAfterSpeak = const [];
      _topicsPending = false;
      final closing = _teardown();
      if (ref.mounted) {
        state = state.copyWith(phase: CallPhase.idle, partialTranscript: '');
      }
      await closing;
      if (ref.mounted && generation == _loadEpoch) {
        _pickedTopic = null;
        state = CallState(language: state.language);
      }
    }
    await _persistLock;
    try {
      await ref.read(callRepoProvider).deleteSession(sessionId);
      cancelSessionDeletion(sessionId);
    } catch (_) {
      _deletedSessions.remove(sessionId);
      cancelSessionDeletion(sessionId);
      rethrow;
    }
  }

  Future<void> stop() async {
    _stopped = true;
    _startOnResume = false;
    _starting = false; // cancels a start still awaiting its availability checks
    // Tips are about a specific question in a specific conversation. Anything
    // still pending when the call ends belongs to a call that no longer
    // exists, and must not surface in whatever is opened next.
    _hintsAfterSpeak = const [];
    _topicsPending = false;
    await _teardown();
    if (ref.mounted) {
      state = state.copyWith(
        phase: CallPhase.idle,
        partialTranscript: '',
        reviewing: false,
        requestPending: _requests.isActive,
        turns: state.turns.any((t) => t.grammarPending)
            ? [
                for (final t in state.turns)
                  t.grammarPending ? t.copyWith(grammarPending: false) : t,
              ]
            : state.turns,
      );
    }
    await _persist(finalSave: true);
  }

  // ------------------------------ turn loop -------------------------------

  void _listenTurn({List<String> hints = const []}) {
    if (_stopped) return;
    _turnText = '';
    _turnPcm = null;
    _finalizing = false;
    _awaitingFinal = false;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    _endpointTimer?.cancel();
    state = state.copyWith(
      phase: CallPhase.listening,
      partialTranscript: '',
      // Either the new reply's hints, or none: the PREVIOUS turn's hints are
      // advice about a question already answered.
      hints: hints,
    );
    // The reply carried no tips: the model left out its `[hints]` block (or
    // Tips are off, and [_generateHints] does nothing). Fetch them straight
    // away rather than after the quiet timer, so they come at the same point
    // in the turn as tips the reply carries, not seven seconds later.
    if (hints.isEmpty) unawaited(_generateHints());

    // Muted = do NOT capture the user's voice. It's still the user's turn (mic
    // shows listening/muted), we just don't open the STT stream. Unmuting will
    // start capture. This is independent of whatever the model is doing.
    if (_muted) return;
    _startCapture();
  }

  /// Opens the STT stream for the current listening turn. Separated from
  /// [_listenTurn] so [unmute] can start capture without resetting turn state.
  Future<void> _startCapture() async {
    if (!ref.mounted || _stopped || _muted) return;
    final capture = _captureOwner.supersede();
    try {
      await _openCapture(capture);
    } catch (error) {
      if (!ref.mounted || capture.isStale || _stopped) return;
      // Speech reads one turn, as the Pronunciation check does: the tools'
      // advice (owner, 2026-11-19, FAMILY-ADVICE A), here and below.
      final notice = describeErrorNotice(
        _l10n,
        error,
        context: ErrorContext.tool,
      );
      final message = notice.message;
      state = state.copyWith(error: message);
      Report.error(ref, 'stt', message, summary: notice.summary, error: error);
      unawaited(stop());
    }
  }

  Future<void> _openCapture(OperationTicket capture) async {
    final callEpoch = _callEpoch;
    final svc = ref.read(speechServiceProvider);
    final availability = await svc.sttAvailability(
      language: state.language,
      live: true,
    );
    // Read/Replay can acquire a hold while readiness performs device I/O.
    // Wait for its last release, then recheck the attempt before opening a mic.
    while (ref.mounted && capture.isCurrent && _localPlaybacks > 0) {
      await (_localPlaybackReleased ??= Completer<void>()).future;
    }
    // A cancelled previous session may still be finishing a hardware resume.
    // Its shutdown must retire before a replacement opens the same microphone.
    await _localPlaybackTransition;
    if (!ref.mounted ||
        _stopped ||
        _muted ||
        callEpoch != _callEpoch ||
        capture.isStale ||
        (state.phase != CallPhase.listening &&
            state.phase != CallPhase.transcribing)) {
      return;
    }
    _cloudStt = availability.backendId == 'cloud';
    // Drop any previous subscription first. mute() intentionally leaves its
    // subscription open so the pending final still arrives, so unmute() can get
    // here with one already live — assigning over it would leak a listener that
    // keeps feeding stale events into the new turn.
    unawaited(_sttSub?.cancel());
    final input = _sttInput = svc.listenSession(
      localeId: state.language,
      live: true,
    );
    _captureOwner.attach(capture, input);
    if (state.warmingUp) state = state.copyWith(warmingUp: false);
    // A recoverable recognizer failure (Deepgram's dropped socket) ends the
    // stream with no final. Without [onDone] the turn would sit in Listening
    // with the mic off and nothing to recover it (CALL-44).
    var failed = false;
    _sttSub = input.listen(
      (event) {
        if (!ref.mounted || capture.isStale || _stopped) return;
        switch (event) {
          case SttPartial(:final text):
            _turnText = text;
            // Real WORDS, not a VAD blip: the learner has started talking
            // instead of choosing a topic, so the offer is spent. This is
            // the earliest honest signal — the recogniser has decided the
            // sound was speech and produced text for it, where voice
            // activity alone fires on coughs and passing traffic.
            if (text.trim().isNotEmpty) {
              AppLog.log(
                'call',
                'transcribed speech spends topic offer chars='
                    '${text.trim().length}',
              );
              _dismissTopics();
            }
            state = state.copyWith(
              phase: CallPhase.transcribing,
              partialTranscript: text,
            );
            _armEndpoint();
          case SttFinal(
            :final text,
            :final tokens,
            :final pcm16k,
            :final terminalErrorFollows,
          ):
            AppLog.log(
              'call',
              'stt final textChars=${text.trim().length} '
                  'tokens=${tokens.length} pcmBytes=${pcm16k?.length ?? 0}',
            );
            _turnPcm = pcm16k;
            if (terminalErrorFollows) {
              // A refused batch capture preserves text for dictation, but Call
              // must let the following error stop it without launching a reply.
              _endpointTimer?.cancel();
              _finalGraceTimer?.cancel();
            } else {
              _finishTurn(text.trim().isNotEmpty ? text : _turnText);
            }
          case SttError(:final message, :final permanent, :final cause):
            if (permanent) {
              final error = cause ?? StateError(message);
              final notice = describeErrorNotice(
                _l10n,
                error,
                context: ErrorContext.tool,
              );
              final explanation = notice.message;
              Report.error(
                ref,
                'stt',
                explanation,
                summary: notice.summary,
                error: error,
                dedupeKey: 'voice.stt.error',
              );
              state = state.copyWith(phase: CallPhase.idle, error: explanation);
              unawaited(stop());
            } else {
              failed = true;
            }
          // Handled on the dedicated rescored stream, not here.
          case SttRescored():
            break;
          case SttVoiceActivity(:final speaking):
            // The live "still talking?" signal. While it is true the
            // endpoint timer stays disarmed; when speech stops, the silence
            // window starts from THAT moment.
            _speaking = speaking;
            if (speaking) {
              // They found something to say — the earliest signal there
              // is, so hints never appear over someone already talking.
              _cancelHints();
              _endpointTimer?.cancel();
              _endpointTimer = null;
            } else {
              // Silence again: restart the wait for hints.
              //
              // Without this, ANY blip of voice activity — a cough, a
              // keyboard, a passing noise — cancelled the hints for the
              // whole rest of the turn, with nothing left to re-arm them.
              // The VAD fires on far more than deliberate speech, so in
              // practice the hints simply never appeared.
              _armHints();
              _armEndpoint();
            }
          case SttStateChanged(state: SttListenState.preparing):
            state = state.copyWith(warmingUp: true);
          case SttStateChanged():
            if (state.warmingUp) state = state.copyWith(warmingUp: false);
          case SttSoundLevel(:final level):
            // Feed the live mic level to the equalizer only while listening.
            if (state.phase == CallPhase.listening ||
                state.phase == CallPhase.transcribing) {
              ref.read(callSoundLevelProvider.notifier).set(level);
            }
        }
      },
      onError: (Object e) {
        if (!ref.mounted || capture.isStale || _stopped) return;
        AppLog.error('stt', 'call dictation stream failed', e);
        state = state.copyWith(
          error: describeError(_l10n, e, context: ErrorContext.tool),
        );
        stop();
      },
      // Ends the turn as the final grace timer does: what was heard is sent,
      // and an empty turn re-arms with a fresh capture. Only after a failure:
      // a stream another feature's dictation closed must not take the mic
      // back from it.
      onDone: () {
        if (!failed || !ref.mounted || capture.isStale || _stopped) return;
        if (_finalizing) return;
        AppLog.log('call', 'stt ended after a failure with no final');
        _finishTurn(_turnText);
      },
    );
  }

  /// Starts (or restarts) the silence window that ends the user's turn.
  ///
  /// Only ever armed while the VAD reports SILENCE. It used to be armed from
  /// text partials alone, which cut people off mid-sentence: a partial arrives
  /// only after a phrase is decoded, so pausing between words — or simply
  /// speaking while the last phrase was still decoding — left 1.5s with no new
  /// text and the turn was ended under the speaker.
  void _armEndpoint() {
    _endpointTimer?.cancel();
    _endpointTimer = null;
    if (_localPlaybackPausedCapture && _localPlaybacks > 0) return;
    if (_turnText.trim().isEmpty) return;
    if (_speaking) return; // mid-sentence; the window starts when they stop
    _endpointTimer = Timer(_endpointSilence, _endpointReached);
  }

  /// The VAD silence window elapsed. Ask the recognizer to finalize (which
  /// triggers a final decode → an [SttFinal] carrying text + token timestamps),
  /// then wait briefly for that final. If it doesn't arrive (some backends emit
  /// no final), fall back to the accumulated partial text WITHOUT tokens.
  void _endpointReached() {
    if (_finalizing || _awaitingFinal) return;
    _awaitingFinal = true;
    unawaited(_sttInput?.stop());
    // Grace window for the final decode to land (with tokens). If SttFinal
    // arrives first, it cancels this and finalizes with tokens.
    _finalGraceTimer?.cancel();
    _finalGraceTimer = Timer(
      _cloudStt
          ? const Duration(seconds: 15)
          : const Duration(milliseconds: 1200),
      () {
        if (!_finalizing) _finishTurn(_turnText);
      },
    );
  }

  void _finishTurn(String transcript) {
    if (_finalizing) return;
    _finalizing = true;
    _endpointTimer?.cancel();
    _endpointTimer = null;
    // Only the pending REQUEST is dropped; hints already on screen stay.
    // Muting routes through here, and someone who has just muted to read the
    // suggestions in their own time is the last person who should watch them
    // vanish. They are cleared when the next turn arms, or when speech starts.
    _hintTimer?.cancel();
    _hintTimer = null;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    unawaited(_sttInput?.stop());
    _onTranscript(transcript);
  }

  Future<void> _onTranscript(String transcript) async {
    final capture = _captureOwner.begin();
    final subscription = _sttSub;
    _sttSub = null;
    await subscription?.cancel();
    if (!ref.mounted || capture.isStale || _stopped) return;
    final text = transcript.trim();
    if (text.isEmpty) {
      // Nothing was said, so the assistant's question is still unanswered and
      // its tips still apply. Re-arming with an empty list here wiped them —
      // which is what happened on MUTE: muting finalizes the turn, lands in
      // this branch with no transcript, and cleared the tips of the person who
      // had just muted in order to read them.
      _listenTurn(hints: state.hints);
      return;
    }
    // A final can arrive without VAD/partials. Retire the previous question's
    // aid ownership here too, without clearing hints preserved by empty Mute.
    _cancelHints(clearState: false);
    _syncRequestState();
    final turnId = 'u${DateTime.now().microsecondsSinceEpoch}';
    // Free talk has no tutor listening: the turn is never grammar-checked or
    // scored. Its recording is kept for Replay, as every call's is.
    final freeTalk = state.freeTalk;
    final pronModelRef = freeTalk ? null : ref.read(callPronModelRefProvider);
    final userTurn = CallTurn(
      id: turnId,
      role: Role.user,
      text: text,
      // Snapshot per turn. Changing the setting affects the NEXT utterance,
      // not one already captured and halfway through scoring.
      pronModelRef: pronModelRef,
      freeTalk: freeTalk,
    );
    state = state.copyWith(
      phase: CallPhase.thinking,
      turns: [...state.turns, userTurn],
      partialTranscript: '',
    );
    // Start the model reply IMMEDIATELY — nothing below may delay it.
    unawaited(_replyAndSpeak());

    // Save the captured audio (WAV) off the hot path, so nothing here delays
    // the reply; the grammar check runs alongside the reply (below).
    final pcm = _turnPcm;
    _turnPcm = null;
    if (pcm != null && pcm.isNotEmpty) {
      _pronunciationJobs[turnId] = (
        turn: userTurn,
        language: state.language,
        sessionId: _sessionId,
      );
      AppLog.log(
        'call',
        'pronunciation pipeline queued turn=$turnId pcmBytes=${pcm.length}',
      );
      // Re-decode the WHOLE utterance in one pass, now that it is complete.
      //
      // Streaming decodes phrase-by-phrase as silence arrives — that is what
      // makes text appear live — but each phrase is decoded without the context
      // of its neighbours. In Call this matters twice over: the user cannot
      // correct the transcript by hand, and it doubles as the reference the
      // pronunciation scorer measures against, so a transcription error becomes
      // a pronunciation "error".
      //
      // Sent ONLY here, at turn end, never mid-utterance — and to the SAME
      // loaded recognizer, so it costs no extra model and no extra memory.
      final rescoreId = _rescoreTranscript(turnId, pcm);

      unawaited(
        Future(() async {
          await _saveTurnAudio(turnId, pcm);
          // Give the one-pass decode a moment to land, so scoring measures
          // against the better transcript rather than the streamed one. Bounded:
          // a recognizer that never replies must not stall the critique.
          if (pronModelRef != null) {
            await _awaitRescore(rescoreId);
            await _critiquePronunciation(turnId);
          }
          _pronunciationJobs.remove(turnId);
        }),
      );
    } else {
      AppLog.log(
        'call',
        'pronunciation pipeline skipped turn=$turnId: no retained PCM',
      );
    }

    // The grammar check runs alongside the reply: they are separate requests
    // to (possibly) separate cloud models, so neither waits for the other.
    unawaited(_scoreTurnGrammar(turnId));
  }

  /// Asks the recognizer to re-decode [turnId]'s whole utterance in one pass
  /// ([_applyRescored] takes the better transcript). Returns the request id.
  int _rescoreTranscript(String turnId, List<int> pcm) {
    final rescoreId = ++_rescoreSeq;
    _pendingRescores[rescoreId] = turnId;
    // A backend that cannot re-decode (cloud, or no recognizer loaded) will
    // never answer: forget the request so scoring does not wait out the
    // timeout for nothing.
    if (!ref
        .read(speechServiceProvider)
        .rescore(Uint8List.fromList(pcm), rescoreId)) {
      _pendingRescores.remove(rescoreId);
    }
    return rescoreId;
  }

  /// Turn ids awaiting a one-pass re-decode, keyed by request id so a late
  /// reply cannot overwrite a newer turn.
  final Map<int, String> _pendingRescores = {};
  final Map<int, Completer<void>> _rescoreWaiters = {};
  int _rescoreSeq = 0;
  StreamSubscription<SttRescored>? _rescoreSub;

  /// Replaces a turn's transcript with the better one, if it is still the turn
  /// that asked and the text actually differs.
  void _applyRescored(int requestId, String text) {
    final turnId = _pendingRescores.remove(requestId);
    _rescoreWaiters.remove(requestId)?.complete();
    if (turnId == null) return;
    final clean = text.trim();
    if (clean.isEmpty) return;
    final turn = state.turns.where((t) => t.id == turnId).firstOrNull;
    // Unchanged text is the common case; rewriting state for it would flicker
    // the bubble for no reason.
    if (turn == null || turn.text.trim() == clean) return;
    // Lazy, and debug-file-only by design (see log.dart): this interpolates
    // the learner's own spoken transcript, which must never reach the
    // user-exportable diagnostic timeline — AppLog.log never forwards to it.
    AppLog.logLazy('call', () => 'rescored turn: "${turn.text}" -> "$clean"');
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId
              ? t.copyWith(text: clean, reviewed: false, clearGrammar: true)
              : t,
      ],
    );
    final job = _pronunciationJobs[turnId];
    if (job != null) {
      _pronunciationJobs[turnId] = (
        turn: job.turn.copyWith(text: clean),
        language: job.language,
        sessionId: job.sessionId,
      );
    }
    final key = ('grammar', turnId);
    final ticket = _beginRequest(key);
    Future<void>.microtask(() async {
      if (!ref.mounted || ticket.isStale || _stopped) return;
      _releaseRequest(key, ticket);
      await _scoreTurnGrammar(turnId);
    }).ignore();
  }

  /// Waits briefly for the re-decode of [requestId], so downstream scoring sees
  /// the improved transcript. Returns as soon as it lands, or after a short
  /// bound — a recognizer that never answers must not hold up the critique.
  Future<void> _awaitRescore(int requestId) async {
    if (!_pendingRescores.containsKey(requestId)) return;
    final c = Completer<void>();
    _rescoreWaiters[requestId] = c;
    await c.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        _rescoreWaiters.remove(requestId);
        _pendingRescores.remove(requestId);
      },
    );
  }

  /// The pronunciation request of each turn in flight, so Redo can cancel a
  /// struck turn's as it does the grammar check (CALL-45 line 2).
  final Map<String, LlmCancelToken> _pronCancels = {};

  /// The call each request in [_pronCancels] belongs to, by its token.
  final _pronCallOf = Expando<String>();

  /// Stops [sessionId]'s pronunciation checks at Delete, those still waiting
  /// for the recording or its re-decode and those running, so nothing of a
  /// deleted call is sent after Delete. Undo brings its turns back without
  /// that feedback, and without Retry: no failure is recorded (owner,
  /// 2026-11-18, CALL-49.1 A). A waiting check whose job is gone never
  /// starts: its turn is off screen, or back after Undo as saved, with no
  /// scorer.
  void _stopPronunciation(String sessionId) {
    _pronunciationJobs.removeWhere((_, job) => job.sessionId == sessionId);
    for (final entry in [..._pronCancels.entries]) {
      if (_pronCallOf[entry.value] != sessionId) continue;
      _pronCancels.remove(entry.key);
      entry.value.cancel();
    }
  }

  /// An explicit retry uses the model selected now, unlike automatic scoring
  /// of a captured turn. Turning pronunciation Off revokes retry uploads.
  Future<void> retryPronunciation(String turnId) async {
    final turn = state.turns.where((t) => t.id == turnId).firstOrNull;
    final modelRef = ref.read(callPronModelRefProvider);
    if (turn == null ||
        modelRef == null ||
        turn.cancelled ||
        turn.pronError == null ||
        turn.pronAttempts >= 3 ||
        _pronCancels.containsKey(turnId)) {
      return;
    }
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId ? t.copyWith(pronModelRef: modelRef) : t,
      ],
    );
    await _critiquePronunciation(turnId, retryModelRef: modelRef);
  }

  Future<void> _pronunciationFailed(String turnId, Object error) async {
    final turn =
        state.turns.where((t) => t.id == turnId).firstOrNull ??
        _pronunciationJobs[turnId]?.turn;
    if (turn == null || turn.cancelled) return;
    final failed = turn.copyWith(
      pronError: storeError(error),
      pronAttempts: turn.pronAttempts + 1,
    );
    state = state.copyWith(
      turns: [for (final t in state.turns) t.id == turnId ? failed : t],
    );
    // Called from the check's own catch, so its write failing too (a full
    // disk) is said here rather than escaping (CALL-58).
    final callId = _pronunciationJobs[turnId]?.sessionId;
    try {
      await ref
          .read(callRepoProvider)
          .updateTurnPronunciation(
            turnId,
            error: failed.pronError,
            attempts: failed.pronAttempts,
            modelRef: failed.pronModelRef,
          );
    } catch (e, stack) {
      AppLog.log('call', 'pronunciation failure not saved: $e');
      _saveFailed(callId, e, stack);
    }
  }

  /// Asks only the selected cloud model for feedback on the recording.
  Future<void> _critiquePronunciation(
    String turnId, {
    String? retryModelRef,
  }) async {
    // The controller went with its provider scope (the app's restart after
    // Delete all data or a restore, or its exit) while the turn waited for
    // its re-decode: there is nothing left to check it for (CALL-50 line 1).
    if (!ref.mounted) return;
    final job = _pronunciationJobs[turnId];
    if (job != null && _deletedSessions.contains(job.sessionId)) return;
    final visible = state.turns.where((t) => t.id == turnId).firstOrNull;
    final turn = visible == null
        ? job?.turn
        : visible.copyWith(pronModelRef: job?.turn.pronModelRef);
    if (turn == null) {
      AppLog.log('call', 'pronunciation skipped turn=$turnId: turn missing');
      return;
    }
    if (turn.cancelled) {
      AppLog.log('call', 'pronunciation skipped turn=$turnId: turn redone');
      return;
    }
    if (turn.text.trim().isEmpty) {
      AppLog.log(
        'call',
        'pronunciation skipped turn=$turnId: transcript empty',
      );
      return;
    }
    final path = turn.audioPath;
    if (path == null) {
      AppLog.log(
        'call',
        'pronunciation skipped turn=$turnId: audio path missing',
      );
      return;
    }

    final modelRef = retryModelRef ?? turn.pronModelRef;
    if (modelRef == null || modelRef.isEmpty) return;

    final cancel = LlmCancelToken();
    _pronCancels[turnId] = cancel;
    // The turn's call: its job's, or else the open call, which shows it.
    final call = job != null ? job.sessionId : _sessionId;
    if (call != null) _pronCallOf[cancel] = call;
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId ? t.copyWith(pronPending: true) : t,
      ],
    );
    try {
      final bytes = await ref.read(turnAudioSeamProvider).read(path);
      if (!ref.mounted || _deletedSessions.contains(job?.sessionId)) return;
      if (bytes == null) {
        state = state.copyWith(
          turns: [
            for (final t in state.turns)
              t.id == turnId && t.audioPath == path
                  ? t.copyWith(pronAudioUnavailable: true)
                  : t,
          ],
        );
        return;
      }
      if (cancel.isCancelled) return;
      AppLog.log(
        'call',
        'pronunciation cloud start turn=$turnId model=$modelRef '
            'wavBytes=${bytes.length}',
      );
      // A tutor level's recording checked after a switch to Free talk (a
      // Retry, or a check still waiting) is judged at the default level:
      // Free talk sets no expectations to judge it by.
      final level = ref.read(callLevelProvider);
      final result = await PronunciationCritic(ref.read(llmServiceProvider))
          .critique(
            modelRef: modelRef,
            wav: bytes,
            target: turn.text,
            level: level.isTutor ? level : CallLevel.intermediate,
            language: job?.language ?? state.language,
            feedbackLanguage: _l10n.localeName,
            cancel: cancel,
          );
      if (!ref.mounted || cancel.isCancelled) return;
      final current = state.turns.where((t) => t.id == turnId).firstOrNull;
      if ((current != null &&
              current.pronModelRef != null &&
              current.pronModelRef != modelRef) ||
          _deletedSessions.contains(job?.sessionId)) {
        AppLog.log(
          'call',
          'pronunciation cloud result dropped turn=$turnId: scorer changed',
        );
        return;
      }
      if (result.error != null) {
        await _pronunciationFailed(turnId, result.error!);
        return;
      }
      final critique = result.critique;
      if (critique == null) {
        AppLog.log(
          'call',
          'pronunciation cloud returned no critique turn=$turnId',
        );
      }
      state = state.copyWith(
        turns: [
          for (final t in state.turns)
            t.id == turnId
                ? t.copyWith(pronCritique: critique, clearPronError: true)
                : t,
        ],
      );
      if (current != null) await _persist();
      await ref
          .read(callRepoProvider)
          .updateTurnPronunciation(turnId, critique: critique);
      AppLog.log(
        'call',
        'pronunciation cloud complete turn=$turnId '
            'flagged=${critique?.words.length ?? 0}',
      );
    } catch (e) {
      if (ref.mounted &&
          !cancel.isCancelled &&
          !_deletedSessions.contains(job?.sessionId)) {
        await _pronunciationFailed(turnId, e);
      }
      AppLog.log('call', 'pronunciation critique failed: $e');
    } finally {
      if (identical(_pronCancels[turnId], cancel)) {
        _pronCancels.remove(turnId);
        if (ref.mounted) {
          state = state.copyWith(
            turns: [
              for (final t in state.turns)
                t.id == turnId ? t.copyWith(pronPending: false) : t,
            ],
          );
        }
      }
    }
  }

  /// Writes the turn's clip and attaches its ref, tracked in
  /// [_inFlightAudioSaves] so the call-start orphan sweep
  /// ([_sweepOrphanedTurnAudio]) can wait out every save that began before
  /// it — see that method for the race this closes.
  Future<void> _saveTurnAudio(String turnId, List<int> pcm) {
    final task = _activity.run(() => _writeTurnAudio(turnId, pcm));
    _inFlightAudioSaves.add(task);
    task.whenComplete(() => _inFlightAudioSaves.remove(task)).ignore();
    return task;
  }

  /// Writes [pcm] (16 kHz mono 16-bit LE) as a WAV through the platform
  /// turn-audio seam and attaches the ref to the turn.
  ///
  /// This runs off the hot path, so it can finish AFTER a stop()/session
  /// switch: the state update alone would then never reach the repo (the
  /// stop's snapshot already ran), losing the recording while leaving the
  /// file behind. Two guarantees instead: a turn still on screen gets its
  /// ref persisted into its row immediately ([CallRepo.updateTurnAudioPath]).
  /// A turn off screen still owns its clip while its persisted row exists.
  Future<void> _writeTurnAudio(String turnId, List<int> pcm) async {
    final seam = ref.read(turnAudioSeamProvider);
    final repo = ref.read(callRepoProvider);
    // The turn's call: a recording that can't be saved is a failed save of
    // it, said once per call, not a Replay lost in silence (CALL-58 B).
    final callId = _pronunciationJobs[turnId]?.sessionId;
    final String? audioRef;
    try {
      audioRef = await seam.save(turnId, pcm);
    } catch (e, stack) {
      AppLog.log('call', 'save audio failed: $e');
      _saveFailed(callId, e, stack);
      return;
    }
    if (audioRef == null) return;
    final job = _pronunciationJobs[turnId];
    if (job != null) {
      _pronunciationJobs[turnId] = (
        turn: job.turn.copyWith(audioPath: audioRef),
        language: job.language,
        sessionId: job.sessionId,
      );
    }
    final visible = ref.mounted && state.turns.any((t) => t.id == turnId);
    if (visible) {
      state = state.copyWith(
        turns: [
          for (final t in state.turns)
            t.id == turnId ? t.copyWith(audioPath: audioRef) : t,
        ],
      );
    }
    final bool updated;
    try {
      await _persistLock;
      updated = await repo.updateTurnAudioPath(turnId, audioRef);
    } catch (e, stack) {
      AppLog.log('call', 'persist audio ref failed: $e');
      _saveFailed(callId, e, stack);
      return;
    }
    try {
      final retained = ref.mounted && state.turns.any((t) => t.id == turnId);
      if (!updated && !retained) await seam.delete(audioRef);
    } catch (e) {
      AppLog.log('call', 'unattached recording not deleted: $e');
    }
  }

  /// Calls the LLM with the conversation system prompt + recent history, reads
  /// the reply aloud AS it streams, then re-arms.
  Future<void> _replyAndSpeak() async {
    final turnId = ++_turnId;
    final ticket = _beginRequest(_replyKey);
    final cancel = LlmCancelToken();
    _requests.attach(_replyKey, ticket, cancel);
    final freeTalk = state.freeTalk;
    final modelRef = _modelFor(freeTalk: freeTalk);
    if (modelRef == null) {
      // At Free talk the stopped call's screen says why, from its options.
      if (!freeTalk) {
        state = state.copyWith(error: _noReplyModelError(freeTalk: false));
        _reportNoReplyModel(freeTalk: false);
      }
      unawaited(stop());
      return;
    }

    // Decided BEFORE the prompt is built: with Tips on, the model writes the
    // reply and its tips together ([_replyCarriesHints]).
    final inlineHints = await _replyCarriesHints();
    if (!ref.mounted || ticket.isStale || _turnId != turnId || _stopped) return;
    // Free talk asks as Chat does, with the options of its top bar.
    final talk = freeTalk ? await _freeTalkTurn(modelRef) : null;
    if (!ref.mounted || ticket.isStale || _turnId != turnId || _stopped) return;

    // Build messages: system prompt + recent turns (cap context for speed;
    // Free talk keeps them as Keep context says, as Chat keeps a chat's).
    // Cancelled (mis-spoken) turns are excluded from context.
    final history = state.turns
        // The opener is OUR scene-setting, not something the model said. It is
        // on screen for the learner, but sending it back as assistant history
        // would have the model treat its own prompt as conversation. A line
        // the user hid (Report → Hide) is left out like a cancelled one.
        .where(
          (t) =>
              !t.cancelled &&
              !t.opener &&
              !t.hidden &&
              t.text.trim().isNotEmpty,
        )
        .toList();
    final List<CallTurn> recent;
    if (talk == null) {
      recent = history.length <= 8
          ? history
          : history.sublist(history.length - 8);
    } else {
      // Keep context off sends the latest turn alone, as Chat does.
      recent = talk.options.keepContext || history.isEmpty
          ? history
          : [history.last];
    }
    final messages = [
      Message(
        role: Role.system,
        parts: [
          TextPart(
            talk?.system ??
                _systemPrompt(state.language, withHints: inlineHints),
          ),
        ],
      ),
      for (final t in recent) Message(role: t.role, parts: [TextPart(t.text)]),
    ];
    // A Free talk reply that used the web or MCP tools makes later turns
    // start untrusted, as a chat's does (MCP_PLAN §6.3). Each reply keeps
    // what it took in, saved with it, so a call opened from History asks
    // only where a reply really took in MCP output; a reply saved before
    // Buddy kept that counts as untrusted only (owner, 2026-11-25,
    // REG-312.3 A).
    final kept = [
      for (final t in recent)
        if (t.role == Role.assistant)
          t.evidence ?? (outside: true, thirdParty: false),
    ];
    final startsWithThirdParty = kept.any((e) => e.thirdParty);
    final startsUntrusted = startsWithThirdParty || kept.any((e) => e.outside);

    // The assistant turn we stream into.
    final assistantId = 'a${DateTime.now().microsecondsSinceEpoch}';
    state = state.copyWith(
      turns: [
        ...state.turns,
        CallTurn(
          id: assistantId,
          role: Role.assistant,
          text: '',
          streaming: true,
          modelRef: modelRef,
          evidence: talk == null ? null : (outside: false, thirdParty: false),
        ),
      ],
    );

    // Sentence sink → speakStream (read-while-streaming). Created lazily on the
    // first speakable content so the parsed `[tone: ...]` tag (first line) can
    // be passed as the TTS instruct. The tag is stripped from BOTH the
    // transcript and the spoken text — it never appears in either.
    StreamController<String>? sink;
    int committed = 0;
    // A sentence end waits for what follows it before it is spoken (CALL-48).
    // A reply that stalls there, and may then fail, still speaks it after a
    // short wait, as it is shown and as every period was before.
    Timer? stalled;
    final rawBuf = StringBuffer(); // full model output incl. the tone tag
    final buf = StringBuffer(); // tag-stripped text (transcript + speech)
    String? tone;
    var toneParsed = false;

    void ensureSink() {
      if (sink != null) return;
      final s = sink = StreamController<String>();
      _ttsSub = ref
          .read(speechServiceProvider)
          .speakCallStream(
            s.stream,
            languageHint: state.language,
            instruct: tone,
          )
          .listen(
            (event) {
              if (!ref.mounted || _turnId != turnId) return;
              if (event is TtsStarted && state.phase == CallPhase.thinking) {
                state = state.copyWith(phase: CallPhase.speaking);
              } else if (event is TtsError) {
                _handleTtsError(
                  turnId,
                  event.cause ?? StateError(event.message),
                );
              } else if (event is TtsUnsupportedScript) {
                _warnSkippedScript(turnId, event.script);
              } else if (event is TtsCompleted) {
                _warnSkippedSentences(turnId, event.skipped);
              }
            },
            onError: (Object error) {
              _handleTtsError(turnId, error);
              _afterSpeak(turnId);
            },
            onDone: () => _afterSpeak(turnId),
          );
    }

    // What the reply says, shown and spoken: the text before any `[hints]`
    // block, and for Free talk without a tone tag written again after a
    // search or a source number ([freeTalkText]).
    String said({required bool done}) {
      final body = splitHints(buf.toString()).body;
      return freeTalk ? freeTalkText(body, done: done) : body;
    }

    // The SINGLE finalization path for a TtsError that lands while this reply
    // is still streaming (see [_pendingReplyFinalize]'s doc comment): folds in
    // whatever text `consume` below had already written, marks the turn
    // non-streaming so its bubble stops showing "…" forever, and closes the
    // sentence sink so it can't leak. Registered as [_pendingReplyFinalize]
    // and called from [_handleTtsError] — never invoked directly, so it always
    // runs through that single choke point.
    //
    // Cancellation supersedes the generation, not the captured assistant id.
    // Finalize that bubble too; only future stream callbacks become inert.
    void finalizeStreamingReplyOnError() {
      stalled?.cancel();
      stalled = null;
      if (sink != null && !sink!.isClosed) sink!.close();
      if (!ref.mounted) return;
      final body = said(done: true);
      state = state.copyWith(
        turns: [
          for (final turn in state.turns)
            if (turn.id != assistantId)
              turn
            else if (body.trim().isNotEmpty)
              turn.copyWith(text: body, streaming: false),
        ],
      );
    }

    _pendingReplyFinalize = finalizeStreamingReplyOnError;

    // Feeds raw model output through the tone-tag stripper, updating the
    // display/speech buffer and (once tone is known) the speech sink.
    void consume(String rawSoFar, {required bool done}) {
      // Parse + strip a leading `[tone: ...]` first line, once.
      if (!toneParsed) {
        final parsed = _stripToneTag(rawSoFar);
        if (parsed == null && !done) return; // tag line not complete yet; wait
        toneParsed = true;
        tone = parsed?.tone;
        buf
          ..clear()
          ..write(parsed?.body ?? _stripIncompleteToneTag(rawSoFar));
      } else {
        final parsed = _stripToneTag(rawSoFar);
        buf
          ..clear()
          ..write(parsed?.body ?? rawSoFar);
        tone ??= parsed?.tone;
      }
      // Split off the trailing `[hints]` block: it is instruction output, not
      // conversation, and must reach neither the transcript nor the voice.
      final split = splitHints(buf.toString());
      // Held until the reply has finished SPEAKING (see _afterSpeak): hints on
      // screen while the question is still being read compete with it for
      // attention, and the learner cannot act on them yet anyway.
      if (split.hints.isNotEmpty) {
        _hintsAfterSpeak = split.hints;
        _hintsAfterSpeakTurn = turnId;
      }
      final body = said(done: done);
      _updateAssistant(assistantId, body, streaming: !done);
      ensureSink();
      // Once the tips' marker is in, the spoken text is complete: its last
      // sentence goes now, not after the whole tips block, though the reply
      // (and the sink) runs on until it ends.
      final spokenDone = done || _hintsMarker.hasMatch(buf.toString());
      committed = _emitSentences(body, committed, sink!, done: spokenDone);
      stalled?.cancel();
      stalled = null;
      // The first piece also waits at a clause (`,`, `;`, `:`), as it may end
      // there.
      final rest = body.substring(committed);
      final first = body.substring(0, committed).trim().isEmpty;
      if (!spokenDone &&
          (_sentenceEndAtEnd.hasMatch(rest) ||
              (first && _clauseEndAtEnd.hasMatch(rest)))) {
        stalled = Timer(_stallBeforeSentenceEnd, () {
          stalled = null;
          final s = sink;
          if (!ref.mounted || _turnId != turnId || s == null || s.isClosed) {
            return;
          }
          committed = _emitSentences(body, committed, s, done: true);
        });
      }
      if (done) {
        if (!sink!.isClosed) sink!.close();
        // The reply finished on its own — nothing left for a later TtsError
        // to finalize.
        if (identical(_pendingReplyFinalize, finalizeStreamingReplyOnError)) {
          _pendingReplyFinalize = null;
        }
      }
    }

    // The reply flows through LlmService.chat. A cancel token lets
    // interrupt/redo/teardown abort the generation.
    final llm = ref.read(llmServiceProvider);
    Stream<LlmStreamEvent> gatedReply() async* {
      if (ticket.isStale || cancel.isCancelled || _turnId != turnId) return;
      // No per-call ceiling. Measured, not guessed:
      //
      // gemini-3.6-flash, this exact system prompt, max_tokens=220 →
      //   completion_tokens 216, of which reasoning 208 and TEXT 8,
      //   finish_reason "length". The whole reply was the tone tag.
      // The same request at 4096 → reasoning 681, text 52, finish "stop",
      //   a full three-sentence reply.
      //
      // A reasoning model spends its budget thinking BEFORE it writes, so a
      // cap sized for the answer is consumed before the answer starts. And a
      // budget cannot make a reply short — it can only cut one off mid-word.
      // Length is the prompt's job ("2–3 sentences, under about 40 words").
      //
      // Passing null lets each backend apply its own considered default.
      yield* llm.chat(
        ChatTurnRequest(
          modelRef: modelRef,
          messages: messages,
          maxOutputTokens: null,
          // Spoken conversation is latency-critical, and a reasoning model
          // "thinks" before emitting a single word — measured at 200–370 hidden
          // tokens on a routed Gemini model, all of it dead air before the reply
          // starts. `minimal` skips that (verified: reasoning drops to none) with
          // no loss of reply quality for casual chat. Ignored by non-reasoning
          // models, and backends that reject `minimal` normalize it to `low`.
          //
          // Free talk sends what its top bar says, where the model takes it,
          // as Chat does (owner, 2026-11-24).
          reasoning: talk == null ? ReasoningEffort.minimal : talk.reasoning,
          temperature: talk?.temperature,
          // Chat's tool loop (LlmService): web search and page reading, the
          // MCP servers' tools, each run while the call shows Thinking, their
          // results back before the reply is spoken.
          webSearch: talk?.web ?? false,
          webFetch: talk?.web ?? false,
          extraTools: talk?.mcp.tools ?? const [],
          startsUntrusted: talk != null && startsUntrusted,
          startsWithThirdPartyOutput: talk != null && startsWithThirdParty,
          allowedForReply: talk == null ? null : <String>{},
          approveTool: talk == null || (talk.mcp.tools.isEmpty && !talk.web)
              ? null
              : mcpApprover(
                  cancel: cancel,
                  show: (pending) => _showApproval(assistantId, pending),
                ),
          readAloud: freeTalk,
        ),
        cancel: cancel,
      );
    }

    final replyStream = gatedReply();
    _llmSub = replyStream.listen(
      (event) {
        if (!ref.mounted ||
            ticket.isStale ||
            cancel.isCancelled ||
            _turnId != turnId) {
          return;
        }
        switch (event) {
          case ToolRan(:final serverId, :final detail, :final failure):
            // What the reply took in, for the turns after it, kept with the
            // reply and saved with it.
            final declined = detail == LlmService.toolCallDeclined;
            _tookIn(
              assistantId,
              outside: !declined,
              thirdParty:
                  serverId != null &&
                  !declined &&
                  toolFailureQuotesServer(failure),
            );
          case TextDelta(:final text):
            rawBuf.write(text);
            consume(rawBuf.toString(), done: false);
          case StreamDone():
            consume(rawBuf.toString(), done: true);
            // A model can finish successfully yet emit NO text — e.g. a
            // reasoning model whose whole token budget went to hidden
            // reasoning, returning an empty `choices` array. Previously this
            // just left a blank turn with no explanation.
            if (said(done: true).trim().isEmpty) {
              AppLog.log('call', 'reply was empty (no content from model)');
              // Free talk's model is chosen in its top bar, not in Options →
              // Models, greyed there: its sentence names the top bar, with
              // no link or Options action (owner, 2026-11-27, REG-314.1 A).
              final error = freeTalk
                  ? _l10n.callErrorEmptyReplyFreeTalk
                  : _l10n.callErrorEmptyReply;
              state = state.copyWith(error: error);
              finalizeStreamingReplyOnError();
              _afterSpeak(turnId);
              Report.error(
                ref,
                'llm',
                error,
                dedupeKey: 'call.reply.error',
                action: freeTalk ? null : NotificationAction.callModels,
              );
            } else {
              state = state.copyWith(clearError: true);
            }
            _releaseRequest(_replyKey, ticket);
          case StreamError(:final error):
            if (rawBuf.isNotEmpty) {
              consume(rawBuf.toString(), done: true);
            }
            // A session's advice: Call has New session, not a new chat
            // (owner, 2026-11-18, XC-68.2 A).
            final message = _l10n.callErrorReplyFailed(
              describeError(_l10n, error, context: ErrorContext.session),
            );
            state = state.copyWith(error: message);
            finalizeStreamingReplyOnError();
            _afterSpeak(turnId);
            Report.error(
              ref,
              'llm',
              message,
              error: error,
              dedupeKey: 'call.reply.error',
            );
            cancel.cancel();
            _releaseRequest(_replyKey, ticket);
          default:
            break;
        }
      },
      onError: (Object error) {
        if (ticket.isStale ||
            cancel.isCancelled ||
            _turnId != turnId ||
            !ref.mounted) {
          return;
        }
        finalizeStreamingReplyOnError();
        _pendingReplyFinalize = null;
        final message = _l10n.callErrorReplyFailed(
          describeError(_l10n, error, context: ErrorContext.session),
        );
        state = state.copyWith(error: message);
        Report.error(
          ref,
          'llm',
          message,
          error: error,
          dedupeKey: 'call.reply.error',
        );
        _afterSpeak(turnId);
        cancel.cancel();
        _releaseRequest(_replyKey, ticket);
      },
      onDone: () => _releaseRequest(_replyKey, ticket),
    );
  }

  /// A whole line that is a tone tag, after the reply's first, with the
  /// line break that ends it: a model that searched may open its answer with
  /// one again.
  static final _laterToneTag = RegExp(
    r'(^|\n)[ \t]*\[\s*tone\s*:[^\]\n]*\][ \t]*(?:\n|$)',
    caseSensitive: false,
  );

  /// A tone tag still arriving at the end of the text, held back until it
  /// is whole: `[`, `[to`, `[tone: cal`.
  static final _toneTagArriving = RegExp(
    r'(^|\n)[ \t]*\[(?:\s*t(?:o(?:n(?:e(?:\s*:[^\]\n]*)?)?)?)?)?$',
    caseSensitive: false,
  );

  /// The same, once the reply has ended: only a tag that says it is one.
  static final _toneTagUnfinished = RegExp(
    r'(^|\n)[ \t]*\[\s*tone\s*:[^\]\n]*$',
    caseSensitive: false,
  );

  /// A source number (`[2]`, `[1, 3]`, `[4-6]`) with the space before it,
  /// and one still arriving at the end (`[2`).
  static final _sourceNumber = RegExp(r'[ \t]*\[\s*\d[\d,\s-]*\]');
  static final _sourceNumberArriving = RegExp(r'[ \t]*\[\s*\d[\d,\s-]*$');

  /// A Free talk reply as it is shown and spoken: without a tone tag
  /// written again after a search, or a source number the model wrote
  /// although it was asked to name sources aloud. Mid-stream ([done] false),
  /// a tag or a number still arriving at the end is held back, so it is
  /// never shown or spoken in part. The read-aloud path drops source numbers
  /// too (`sanitizeForSpeech`); this keeps them out of the transcript.
  @visibleForTesting
  static String freeTalkText(String body, {required bool done}) {
    var text = body
        .replaceAllMapped(_laterToneTag, (m) => m[1]!)
        .replaceAll(_sourceNumber, '');
    text = text
        .replaceFirstMapped(
          done ? _toneTagUnfinished : _toneTagArriving,
          (m) => m[1]!,
        )
        .replaceFirst(_sourceNumberArriving, '');
    return text.trimLeft();
  }

  /// Adds to what reply [turnId] took in ([CallTurn.evidence]): the web (a
  /// search or a page) when [outside], a third-party tool's output when
  /// [thirdParty].
  void _tookIn(
    String turnId, {
    required bool outside,
    required bool thirdParty,
  }) {
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          if (t.id != turnId)
            t
          else
            t.copyWith(
              evidence: (
                outside: (t.evidence?.outside ?? false) || outside,
                thirdParty: (t.evidence?.thirdParty ?? false) || thirdParty,
              ),
            ),
      ],
    );
  }

  /// What a Free talk reply asks with, built as Chat builds a turn
  /// (owner, 2026-11-24): the agent's instructions and the skills on
  /// (`AgentComposer`), then Call's spoken-reply rules ([freeTalkPrompt]) as
  /// the one system message; web access and the MCP servers' tools for a
  /// model that takes tools; reasoning and temperature where the model takes
  /// them. Nothing of Chat's own chat is read: the options are Free talk's
  /// ([callFreeTalkOptionsProvider]).
  Future<
    ({
      ChatOptions options,
      String system,
      bool web,
      McpTurnTools mcp,
      ReasoningEffort? reasoning,
      double? temperature,
    })
  >
  _freeTalkTurn(String modelRef) async {
    final options = ref.read(callFreeTalkOptionsProvider);
    final agent = ref.read(callFreeTalkOptionsProvider.notifier).activeAgent;
    final caps = await _capsOf(modelRef);
    final toolsOk = caps?.tools ?? false;
    final library = ref.read(agentLibraryProvider);
    final skills = options.skills.ordered(
      library.skills,
      agent?.skillIds ?? const [],
    );
    final agentPrompt = AgentComposer.compose(
      agent?.instruction ?? '',
      skills,
    ).trim();
    final mcp = toolsOk && options.mcpServerIds.isNotEmpty
        ? await mcpTurnTools(
            ref.read(mcpServerServiceProvider),
            options.mcpServerIds,
          )
        : McpTurnTools.none;
    if (mcp.leftOut > 0 && ref.mounted) {
      // A call's words: "This call's … with each reply" (owner, 2026-11-27,
      // REG-314.5 A, as CHAT-54.2 A); Chat and the Workshop keep theirs.
      Report.info(
        'call',
        _l10n.mcpCallToolCap(mcp.total, mcpMaxToolsPerTurn, mcp.leftOut),
        ref: ref,
        warning: true,
      );
    }
    final spoken = freeTalkPrompt(state.language, now: DateTime.now());
    return (
      options: options,
      system: agentPrompt.isEmpty ? spoken : '$agentPrompt\n\n$spoken',
      web: toolsOk && options.webEnabled,
      mcp: mcp,
      reasoning: (caps?.acceptsReasoningEffort ?? false)
          ? options.reasoningEffort
          : null,
      temperature: (caps?.acceptsTemperature ?? true)
          ? options.temperature
          : null,
    );
  }

  /// [modelRef]'s auto-detected capabilities, read as the service resolves
  /// the model; null when it isn't there.
  Future<ModelCapabilities?> _capsOf(String modelRef) async {
    final slash = modelRef.indexOf('/');
    if (slash < 0) return null;
    try {
      final models = await ref
          .read(providerRepoProvider)
          .modelsFor(modelRef.substring(0, slash));
      final id = modelRef.substring(slash + 1);
      return models.where((m) => m.id == id).firstOrNull?.caps;
    } catch (error, stack) {
      AppLog.error('call', 'reply model lookup failed', error, stack);
      return null;
    }
  }

  /// Puts [pending], a tool call the Free talk reply [turnId] waits on the
  /// user to allow, in that reply as Chat's card; null takes it away.
  void _showApproval(String turnId, PendingToolApproval? pending) {
    if (!ref.mounted) return;
    if (pending != null) {
      state = state.copyWith(approval: pending, approvalTurnId: turnId);
    } else if (state.approvalTurnId == turnId) {
      state = state.copyWith(clearApproval: true);
    }
  }

  /// Parses and strips a leading `[tone: ...]` directive from the model's reply.
  ///
  /// Returns `(tone, body)` with the tag removed, or null when the leading tag
  /// line hasn't fully arrived yet (so the caller waits for more deltas before
  /// committing anything — the tag must never reach the transcript or TTS).
  /// When the reply clearly does NOT start with a tag, returns an empty tone and
  /// the text unchanged.
  ({String? tone, String body})? _stripToneTag(String raw) {
    final s = raw.trimLeft();
    if (s.isEmpty) return null; // nothing yet
    if (!s.startsWith('[')) {
      // Model didn't emit a tag — pass the text through untouched.
      return (tone: null, body: raw);
    }
    // A tag is starting; wait until it's closed by `]` (possibly then newline).
    final close = s.indexOf(']');
    if (close < 0) return null; // tag still streaming; hold
    final tag = s.substring(0, close + 1); // e.g. "[tone: warm]"
    final m = RegExp(
      r'^\[\s*tone\s*:\s*(.*?)\s*\]$',
      caseSensitive: false,
    ).firstMatch(tag);
    // Body = everything after the tag, with a single leading newline trimmed.
    var body = s.substring(close + 1);
    body = body.replaceFirst(RegExp(r'^[ \t]*\r?\n'), '');
    final tone = m?.group(1)?.trim();
    return (tone: (tone == null || tone.isEmpty) ? null : tone, body: body);
  }

  /// Drops a malformed/truncated leading tone directive at end-of-stream so an
  /// LLM failure cannot make the control text audible. A following line is
  /// preserved as the reply body when present.
  String _stripIncompleteToneTag(String raw) {
    final s = raw.trimLeft();
    if (!RegExp(r'^\[\s*tone\s*:', caseSensitive: false).hasMatch(s)) {
      return raw;
    }
    final newline = s.indexOf(RegExp(r'\r?\n'));
    return newline < 0 ? '' : s.substring(newline + 1);
  }

  /// How long a reply that stops at a sentence end waits for more text before
  /// that sentence is spoken anyway.
  static const _stallBeforeSentenceEnd = Duration(milliseconds: 500);

  /// Text that starts with a Han, kana or Hangul letter.
  static final _cjkLetterFirst = RegExp(
    r'^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}'
    r'\p{Script=Hangul}]',
    unicode: true,
  );

  /// Uncommitted text that ends at a sentence end (a closing quote or bracket
  /// may follow it).
  static final _sentenceEndAtEnd = RegExp(r'[.!?]["”’»)\]]*\s*$');

  /// Uncommitted text that ends at a clause break, as [_sentenceEndAtEnd].
  static final _clauseEndAtEnd = RegExp(r'[,;:]["”’»)\]]*\s*$');

  ///
  /// To minimize the time-to-first-audio (read-while-streaming), the FIRST
  /// segment may also end at a clause break (comma/colon/semicolon — incl. CJK
  /// forms), not just at sentence punctuation, or once ~6+ words have
  /// accumulated with a trailing space. After the first flush we go back to
  /// sentence-granular chunks (better prosody). This shaves the gap where a long
  /// first sentence would otherwise leave the user waiting in silence.
  ///
  /// A Latin mark ends a piece once what follows it has arrived (whitespace,
  /// or a CJK letter), a CJK mark or a line break as soon as it lands; [done]
  /// ends the last piece.
  int _emitSentences(
    String full,
    int committed,
    StreamController<String> sink, {
    required bool done,
  }) {
    // A cut at "?\n\n" commits the line breaks, which [splitHints] trims off
    // the body once a "[hints]" marker starts after them.
    if (committed > full.length) committed = full.length;
    if (sink.isClosed) return committed;
    final pending = full.substring(committed);

    // Before the first segment is spoken, break early on clause boundaries too
    // (not just sentence-final punctuation) so audio starts ASAP.
    //
    // Each piece is read on its own, so a Latin mark ends one only once
    // whitespace and more text follow it, and a `.`, `!` or `?` only where
    // read-aloud ends a sentence ([isSentenceBreak]): "3.5", "5:30",
    // "5 p.m.", "Dr. Smith" and "e.g. at" stay whole rather than being read
    // as two sentences, each its own voice request (CALL-48).
    var first = full.substring(0, committed).trim().isEmpty;
    var consumed = 0;
    for (final m in RegExp(r'[.!?。！？,;:，、；：\n]+').allMatches(pending)) {
      final run = m[0]!;
      final clause = ',;:，、；：'.contains(run[run.length - 1]);
      if (clause && !first) continue;
      // A line break and the CJK marks end a piece as soon as they arrive.
      if (!run.contains(RegExp('[\n。！？，、；：]'))) {
        final rest = pending.substring(m.end);
        final next = rest.trimLeft();
        // Chinese, Japanese and Korean written with Latin marks put no space
        // after them ("好的.我们走吧."); a decimal or a time never has one of
        // their letters right after its mark.
        if (next.isEmpty ||
            (next.length == rest.length && !_cjkLetterFirst.hasMatch(rest))) {
          continue;
        }
        if (!clause &&
            !isSentenceBreak(pending.substring(consumed, m.end), next)) {
          continue;
        }
      }
      final s = pending.substring(consumed, m.end).trim();
      if (s.isNotEmpty) {
        sink.add(s);
        first = false;
      }
      consumed = m.end;
    }
    committed += consumed;

    // Fallback for a long clause with no punctuation yet: once ~6 words have
    // piled up (with a trailing space marking a word boundary), flush them so
    // the voice isn't stalled waiting for a comma that never comes. Kept low so
    // the first audio starts ASAP; later chunks use sentence granularity.
    if (!done && consumed == 0 && committed == 0) {
      final trimmed = pending.trimRight();
      if (trimmed.length < pending.length &&
          pending.trim().split(' ').length >= 6) {
        final chunk = pending.trim();
        if (chunk.isNotEmpty) {
          sink.add(chunk);
          committed = full.length;
        }
      }
    }

    if (done) {
      final tail = full.substring(committed).trim();
      if (tail.isNotEmpty) sink.add(tail);
      committed = full.length;
    }
    return committed;
  }

  void _updateAssistant(String id, String text, {bool streaming = true}) {
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == id ? t.copyWith(text: text, streaming: streaming) : t,
      ],
    );
  }

  bool _speakDone = false;

  /// Hints from the reply currently being spoken, shown once it finishes.
  List<String> _hintsAfterSpeak = const [];
  int? _hintsAfterSpeakTurn;

  /// A [TtsError] arrived on the currently-playing utterance's event stream.
  ///
  /// Unlike [SttError]/[StreamError], a failed voice was previously dropped
  /// silently here: no case matched it, so the turn just sat there with no
  /// spoken reply and no explanation — indistinguishable from the app doing
  /// nothing. The backend always closes its controller right after emitting
  /// this (see `sherpa_onnx_tts.dart` / `cloud_tts.dart`), so the stream's
  /// own `onDone` still runs [_afterSpeak] to advance the turn loop; this
  /// otherwise only has to log + surface the message.
  ///
  /// For a STREAMED reply (`_replyAndSpeak`), that is not the whole story: the
  /// LLM stream can still be mid-generation when the voice fails, and this is
  /// the ONE place that both sides of the failure meet. [_pendingReplyFinalize]
  /// is the single finalization path — run it BEFORE cancelling the LLM
  /// subscription below, so it can still fold in whatever the model had
  /// already produced.
  void _handleTtsError(int turnId, Object message) {
    if (!ref.mounted || _turnId != turnId) return;
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    _cancelRequest(_replyKey);
    _llmSub?.cancel();
    _llmSub = null;
    // The voice reads one reply: the tools' advice (FAMILY-ADVICE A).
    final explanation = _l10n.callErrorTtsFailed(
      describeError(_l10n, message, context: ErrorContext.tool),
    );
    Report.error(
      ref,
      'tts',
      explanation,
      error: message,
      dedupeKey: 'call.tts.error',
    );
    state = state.copyWith(error: explanation);
  }

  /// The voice skipped a sentence it can't pronounce (Kokoro meeting Chinese
  /// in an English call) and goes on with the rest. The first skip of a call
  /// raises the same warning as Read, with its way to a cloud voice.
  void _warnSkippedScript(int turnId, SpeechScript script) {
    if (!ref.mounted || _turnId != turnId || _skipWarned) return;
    _skipWarned = true;
    final l10n = _l10n;
    final name =
        scriptLanguageName(l10n, script) ?? l10n.voiceScriptThisLanguage;
    ref
        .read(notificationServiceProvider.notifier)
        .readAloudNeedsCloudVoice(
          l10n.voiceReadAloudEnglishOnly(name),
          summary: l10n.voiceReadAloudEnglishOnlyShort(name),
        );
  }

  /// The voice left sentences of this turn out (their requests failed
  /// twice): said once the turn has been read, as Chat and Translate say it,
  /// since in a call the voice is the conversation (owner, 2026-11-30,
  /// SPEECH-56 A).
  void _warnSkippedSentences(int turnId, int skipped) {
    if (skipped == 0 || !ref.mounted || _turnId != turnId) return;
    ref
        .read(notificationServiceProvider.notifier)
        .readAloudSkipped(_l10n.voiceReadAloudSkipped);
  }

  void _afterSpeak(int turnId) {
    if (!ref.mounted || _turnId != turnId || _speakDone) return;
    _speakDone = true;
    _ttsSub?.cancel();
    _ttsSub = null;
    // A full exchange just completed — snapshot it.
    _persist();
    final guard = ref.read(speechServiceProvider).callPostPlaybackGuard;
    void rearm() {
      if (!ref.mounted) return;
      _speakDone = false;
      // Always return to the user's turn. If muted, _listenTurn sets the
      // listening phase but doesn't open the mic until unmute.
      if (!_stopped && _turnId == turnId) {
        // The reply has finished speaking, so its hints can surface now —
        // shown WITH the question rather than seven seconds after it, and
        // without competing with the voice that was still reading it out.
        final hints = _hintsAfterSpeakTurn == turnId
            ? _hintsAfterSpeak
            : const <String>[];
        _hintsAfterSpeak = const [];
        _hintsAfterSpeakTurn = null;
        _listenTurn(hints: hints);
      }
    }

    // A zero guard (tests; a backend reporting no acoustic tail) re-arms on a
    // microtask, exactly as this used to unconditionally. A positive guard
    // needs a real Timer — `Future.delayed(Duration.zero, ...)` ALSO schedules
    // a Timer, which virtual-time tests drive with `elapse()`, not
    // `flushMicrotasks()`; keeping the zero case a microtask preserves every
    // existing test's timing assumptions unrelated to the guard itself.
    if (guard == Duration.zero) {
      Future.microtask(rearm);
    } else {
      Future<void>.delayed(guard, rearm);
    }
  }

  /// Scores ONE user turn's grammar in the background (fire-and-forget), so the
  /// score/correction appears shortly after the user speaks — not only at
  /// session end. Runs in parallel with the model's reply + TTS. Best-effort:
  /// silently does nothing if no model is configured, the turn vanished, or the
  /// controller was torn down. Does NOT touch [CallState.reviewing] (that
  /// flag guards the bulk review pass); several of these may run concurrently.
  Future<void> _scoreTurnGrammar(String turnId) async {
    if (!ref.mounted) return;
    final key = ('grammar', turnId);
    final modelRef = _grammarModelRef;
    if (modelRef == null) return;
    final turn = state.turns.where((t) => t.id == turnId).firstOrNull;
    if (turn == null ||
        turn.freeTalk ||
        turn.reviewed ||
        turn.cancelled ||
        turn.grammarAttempts >= 3 ||
        turn.text.trim().isEmpty ||
        _requests.keys.contains(key)) {
      return;
    }
    final ticket = _beginRequest(key);
    final cancel = LlmCancelToken();
    _requests.attach(key, ticket, cancel);
    final sessionId = _sessionId;
    // Read before the first await: by the time the request goes out, `state`
    // may hold another conversation.
    final context = _grammarContext(turnId);
    final feedbackLanguage = _l10n.localeName;
    // Persist a retryable fallback before sending; a crash cannot strand the
    // turn. Pending is UI-only and hides that fallback while the request runs.
    // Only a completed result spends the three-attempt failure budget.
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId
              ? t.copyWith(
                  grammarFailed: true,
                  grammarPending: true,
                  grammarError: 'call.grammar:interrupted',
                )
              : t,
      ],
    );

    final svc = CallCorrectionService(ref.read(llmServiceProvider));
    try {
      await _persist();
      if (ticket.isStale || cancel.isCancelled || !ref.mounted) return;
      final result = await svc.correct(
        modelRef: modelRef,
        utterance: turn.text,
        language: state.language,
        feedbackLanguage: feedbackLanguage,
        context: context,
        cancel: cancel,
      );
      // Cancelled (the turn was redone, or the call ended): drop the result.
      if (cancel.isCancelled || ticket.isStale || sessionId != _sessionId) {
        return;
      }
      if (!ref.mounted) return;
      // The turn may have been cancelled/removed, or the session torn down.
      final current = state.turns.where((t) => t.id == turnId).firstOrNull;
      if (current == null || current.cancelled || current.text != turn.text) {
        return;
      }
      if (result.failed) {
        state = state.copyWith(
          turns: [
            for (final t in state.turns)
              t.id == turnId
                  ? t.copyWith(
                      grammarAttempts: t.grammarAttempts + 1,
                      grammarFailed: true,
                      grammarPending: false,
                      grammarError: storeError(
                        result.error ??
                            const LlmError(
                              LlmErrorKind.unknown,
                              'Grammar check failed',
                            ),
                      ),
                    )
                  : t,
          ],
        );
        await _persist();
        return;
      }
      state = state.copyWith(
        turns: [
          for (final t in state.turns)
            t.id == turnId
                ? t.copyWith(
                    reviewed: true,
                    grammarAttempts: t.grammarAttempts + 1,
                    grammarFailed: false,
                    grammarPending: false,
                    correction: result.ok ? null : result.correction,
                    explanation: result.ok ? null : result.explanation,
                    grammarScore: result.grammarScore,
                    grammarAlternatives: result.alternatives,
                    // The grammar model the check ran on wrote it, which
                    // need not be the tutor's.
                    grammarModelRef: modelRef,
                    grammarHidden: false,
                  )
                : t,
        ],
      );
      await _persist();
    } finally {
      if (ref.mounted &&
          ticket.isCurrent &&
          sessionId == _sessionId &&
          _requests.keys.contains(key) &&
          state.turns.any(
            (t) => t.id == turnId && t.text == turn.text && t.grammarPending,
          )) {
        state = state.copyWith(
          turns: [
            for (final t in state.turns)
              t.id == turnId && t.text == turn.text
                  ? t.copyWith(grammarPending: false)
                  : t,
          ],
        );
      }
      cancel.cancel();
      _releaseRequest(key, ticket);
    }
  }

  /// What was said just before [turnId]'s turn, oldest first: the two latest
  /// spoken turns, normally the tutor's line the learner answered and the
  /// learner's turn before it. Cancelled (redone) and unfinished turns were
  /// never part of the conversation, so they are left out.
  List<CorrectionContextLine> _grammarContext(String turnId) {
    final index = state.turns.indexWhere((t) => t.id == turnId);
    if (index <= 0) return const [];
    final spoken = [
      for (final t in state.turns.take(index))
        if (!t.cancelled &&
            !t.hidden &&
            !t.streaming &&
            t.text.trim().isNotEmpty)
          (role: t.role, text: t.text),
    ];
    return spoken.length > 2 ? spoken.sublist(spoken.length - 2) : spoken;
  }

  /// Runs the NON-real-time grammar-correction pass over user turns that
  /// haven't been reviewed yet, attaching [CallTurn.correction] /
  /// [CallTurn.explanation] as each completes so a review UI can reveal
  /// them progressively. Safe to call while idle (i.e. when reviewing history).
  /// No-op if already reviewing, no model is configured, or nothing is pending.
  Future<void> reviewCorrections({String? turnId}) async {
    if (turnId != null) {
      await _scoreTurnGrammar(turnId);
      return;
    }
    if (state.reviewing) return;
    final modelRef = _grammarModelRef;
    if (modelRef == null) return;
    final pending = state.turns
        .where(
          (t) =>
              t.role == Role.user &&
              !t.freeTalk &&
              !t.reviewed &&
              !t.cancelled &&
              t.grammarAttempts == 0 &&
              t.text.trim().isNotEmpty,
        )
        .map((t) => t.id)
        .toList();
    if (pending.isEmpty) return;

    final reviewSessionId = _sessionId;
    final ticket = _beginRequest(_reviewKey);
    state = state.copyWith(reviewing: true);
    try {
      for (final id in pending) {
        await _scoreTurnGrammar(id);
        if (!ref.mounted || ticket.isStale || _sessionId != reviewSessionId) {
          // The controller or loaded session changed mid-review.
          return;
        }
      }
    } finally {
      if (ref.mounted && _sessionId == reviewSessionId && ticket.isCurrent) {
        state = state.copyWith(reviewing: false);
      }
      _releaseRequest(_reviewKey, ticket);
    }
  }

  /// Pause the turn loop: stop listening + speaking and hold in [paused]. The
  /// session state (turns) is kept; [resume] re-arms listening. No-op if not
  /// active or already paused, except that [hidden] (hiding Buddy is what
  /// pauses it) marks a paused call [pausedByHide].
  ///
  /// Pausing saves the call as End does, every turn so far including a reply
  /// the pause cut short, and titles it once a title is due. The call then
  /// counts as running work no more until it resumes (owner, 2026-11-08,
  /// REG-215).
  void pause({bool hidden = false}) {
    if (!ref.mounted) return;
    _cancelAllRequests();
    _captureOwner.supersede();
    _sttInput = null;
    _topicsPending = false;
    _cancelHints(clearState: false);
    // Cleared FIRST and unconditionally: a start awaiting its availability
    // checks has not made the call active yet, so the early return below would
    // otherwise let its greeting speak after the user has already left.
    _starting = false;
    // A model chosen later starts no call while Call is left.
    _stopStartOnFreeTalkModel();
    if (!state.active) return;
    if (state.phase == CallPhase.paused) {
      if (hidden) _pausedByHide = true;
      return;
    }
    // A Read or Replay still playing keeps its hold, so [resume] opens the
    // mic only once it ends (CALL-43). The capture it paused is cancelled
    // below, so its release has nothing to resume.
    _localPlaybackPausedCapture = false;
    _localPlaybackStoppedHints = false;
    _releaseLocalPlaybackWaiters();
    // Bump the turn id so any in-flight STT/LLM/TTS callbacks are ignored.
    _turnId++;
    _cancelHints(clearState: false);
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _hintTimer?.cancel();
    _hintTimer = null;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    _awaitingFinal = false;
    _sttSub?.cancel();
    _sttSub = null;
    _llmSub?.cancel();
    _llmSub = null;
    // Closes the sentence sink of a reply still streaming when pause() lands
    // (harmless no-op otherwise) — the _turnId bump above already makes the
    // callback itself inert, but nothing else would close its sink.
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    _ttsSub?.cancel();
    _ttsSub = null;
    _finalizing = false;
    // Queued before the phase changes: the save holds the call's registration
    // from the moment the paused call stops counting until its turns are on
    // disk, so a backup can't start in between and miss them.
    unawaited(_persist());
    _pausedByHide = hidden;
    state = state.copyWith(
      phase: CallPhase.paused,
      partialTranscript: '',
      warmingUp: false,
    );
  }

  /// Resume from [paused]: re-arm the listen loop, or start a new session kept
  /// paused ([newSession]'s `paused`). No-op if not paused.
  void resume() {
    if (state.phase == CallPhase.idle) {
      unawaited(reviewCorrections());
      return;
    }
    if (state.phase != CallPhase.paused) return;
    if (_startOnResume) {
      _startOnResume = false;
      state = state.copyWith(phase: CallPhase.idle);
      unawaited(start(language: state.language));
      return;
    }
    _listenTurn(hints: state.hints);
    unawaited(reviewCorrections());
  }

  /// Mute = STOP sending the user's voice. Purely an input gate — it does
  /// NOT affect the model's reply/reading or the turn phase.
  ///
  /// Audio already captured IS still transcribed. Muting mid-sentence is
  /// effectively "I've finished speaking", so it takes the same path as the VAD
  /// silence endpoint: [_endpointReached] asks the recognizer to finalize and
  /// waits briefly for the [SttFinal], falling back to the accumulated partial
  /// if none arrives. Previously mute cancelled the STT subscription outright,
  /// which threw that audio away, and cleared `partialTranscript`, which made the
  /// words the user had just spoken vanish from the screen.
  void mute() {
    if (_muted) return;
    _muted = true;
    // Stop the silence timer — we're finalizing now, not waiting for a gap.
    _endpointTimer?.cancel();
    _endpointTimer = null;
    // Keep partialTranscript: it's what the user just said, and it stays visible
    // until the final replaces it.
    state = state.copyWith(muted: true);
    ref.read(callSoundLevelProvider.notifier).set(0);
    // Finalize whatever was captured (no-op if a final is already pending or the
    // turn is already being committed).
    if (state.phase == CallPhase.listening ||
        state.phase == CallPhase.transcribing) {
      _endpointReached();
    } else {
      unawaited(_sttInput?.stop());
    }
  }

  /// Unmute = RESUME capturing the user's voice. If it's currently the user's
  /// turn, start capture now; if the model is still replying, capture starts
  /// automatically when its turn ends (via the listen loop).
  void unmute() {
    if (!_muted) return;
    _muted = false;
    state = state.copyWith(muted: false);
    if (_stopped) return;
    // Mute already asked this capture for its final. Keep its subscription and
    // grace period until it commits; the next listen turn observes unmuted.
    if (_awaitingFinal) return;
    if (state.phase == CallPhase.listening ||
        state.phase == CallPhase.transcribing) {
      _startCapture();
    }
  }

  /// How many transcript playbacks (a Replay/Read button, a pronunciation clip)
  /// are currently holding the mic closed. A counter, not a flag: the buttons
  /// live under every turn in a scrolling transcript, so two can overlap.
  int _localPlaybacks = 0;
  int _localPlaybackGeneration = 0;
  Future<void> _localPlaybackTransition = Future.value();
  int _localPlaybackTransitionsPending = 0;
  Future<bool>? _localPlaybackPause;
  Completer<void>? _localPlaybackReleased;

  /// Whether the first of the current holds paused an open capture, so the
  /// last release resumes it. A hold taken while nothing captures (the tutor
  /// thinks or speaks, the call is muted or paused) only counts, and the next
  /// turn's capture waits for it in [_openCapture].
  bool _localPlaybackPausedCapture = false;

  /// Whether the pause of the current holds stopped the tips' countdown. A
  /// mic resumed into silence reports no new silence, so the last release
  /// starts it again (REG-303 line 11); tips already asked for are not.
  bool _localPlaybackStoppedHints = false;

  /// The turn's silence windows once a hold's mic is back, or failed to come
  /// back (its endpoint still ends the turn): the endpoint, and the tips'
  /// countdown when the hold stopped it.
  void _rearmAfterLocalPlayback() {
    _armEndpoint();
    if (_localPlaybackStoppedHints) _armHints();
    _localPlaybackStoppedHints = false;
  }

  void _releaseLocalPlaybackWaiters() {
    _localPlaybackReleased?.complete();
    _localPlaybackReleased = null;
  }

  /// Closes the mic for the duration of a TRANSCRIPT playback — a Replay of the
  /// learner's own recording, a Read of a tutor line, a dictionary
  /// pronunciation clip.
  ///
  /// The turn loop is half-duplex by construction (see
  /// [call_phase_transitions.dart]: entering `speaking` means STT was already
  /// stopped), but these buttons sit OUTSIDE it — they play on the shared
  /// speaker while `phase` is still `listening`/`transcribing` with the mic
  /// open. That is a live feedback path: the loudspeaker's output reaches the
  /// mic, STT transcribes the tutor's own voice (or the learner's own
  /// recording), and the loop answers it as if the learner had said it.
  ///
  /// The phase is deliberately NOT changed. This is not the model's turn: the
  /// learner is still the one being waited on, the transcript reads
  /// "listening", and the mic reopens where it left off. Only capture pauses.
  ///
  /// A call takes the hold in every phase. Read cuts the tutor's voice (one
  /// voice plays at a time), and Replay plays over a reply, so the tutor's
  /// turn can end while the playback goes on: the hold keeps the next turn's
  /// mic closed until it ends (CALL-43). An idle call (opened from History,
  /// or ended) takes it too, so Tap to continue opens the mic only once the
  /// playback ends (CALL-56). Only an open capture is paused; otherwise the
  /// hold just counts.
  Future<int?> beginLocalPlayback() async {
    // Once finalization starts the recognizer cannot be paused safely.
    if ((_awaitingFinal || _finalizing) &&
        (state.phase == CallPhase.listening ||
            state.phase == CallPhase.transcribing)) {
      return null;
    }
    final generation = _localPlaybackGeneration;
    final input = _sttInput;
    _localPlaybacks++;
    if (_localPlaybacks > 1) {
      final paused = await _localPlaybackPause;
      if (paused == true && generation == _localPlaybackGeneration) {
        return generation;
      }
      if (generation == _localPlaybackGeneration) {
        _localPlaybacks--;
        if (_localPlaybacks == 0) {
          _localPlaybackPause = null;
          _localPlaybackPausedCapture = false;
          _releaseLocalPlaybackWaiters();
          if (identical(input, _sttInput) && !_stopped && !_muted) {
            _rearmAfterLocalPlayback();
          }
        }
      }
      return null;
    }
    if (_muted ||
        (state.phase != CallPhase.listening &&
            state.phase != CallPhase.transcribing)) {
      _localPlaybackPausedCapture = false;
      _localPlaybackPause = Future.value(true);
      return generation;
    }
    // pauseListening, not stopListening: the recognizer session stays alive so
    // whatever the learner had already said this turn is not thrown away — the
    // mic simply stops feeding it (see [SpeechService.pauseListening]).
    _localPlaybackPausedCapture = true;
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    _localPlaybackStoppedHints = _hintTimer?.isActive ?? false;
    _hintTimer?.cancel();
    _hintTimer = null;
    final pause = _localPlaybackPause = _queueLocalPlaybackTransition(
      generation,
      pause: true,
    );
    final paused = await pause;
    if (!paused || generation != _localPlaybackGeneration) {
      if (generation == _localPlaybackGeneration && _localPlaybacks > 0) {
        _localPlaybacks--;
      }
      if (_localPlaybacks == 0) {
        _localPlaybackPause = null;
        _localPlaybackPausedCapture = false;
        _releaseLocalPlaybackWaiters();
        if (generation == _localPlaybackGeneration &&
            identical(input, _sttInput) &&
            !_stopped &&
            !_muted) {
          _rearmAfterLocalPlayback();
        }
      }
      return null;
    }
    return generation;
  }

  /// Reopens the mic after [beginLocalPlayback], once the LAST overlapping
  /// playback has finished. Safe to call unpaired (a button disposed without
  /// having played), which is why the counter floors at zero.
  void endLocalPlayback(int generation) {
    if (generation != _localPlaybackGeneration) return;
    if (_localPlaybacks == 0) return;
    _localPlaybacks--;
    if (_localPlaybacks > 0) return; // another clip is still playing
    _localPlaybackPause = null;
    _releaseLocalPlaybackWaiters();
    final resume = _localPlaybackPausedCapture;
    _localPlaybackPausedCapture = false;
    if (!resume || _stopped || _muted) return;
    final input = _sttInput;
    unawaited(
      _queueLocalPlaybackTransition(generation, pause: false).then((resumed) {
        // A resume that failed leaves this capture paused, with no VAD or
        // partial to end the turn; its endpoint still does, and the next
        // turn opens a fresh capture (REG-303 line 13).
        if ((resumed || identical(input, _sttInput)) &&
            generation == _localPlaybackGeneration &&
            _localPlaybacks == 0 &&
            !_stopped &&
            !_muted) {
          _rearmAfterLocalPlayback();
        }
      }),
    );
  }

  void _cancelCapture(SpeechInputSession input) {
    if (_localPlaybackTransitionsPending == 0) {
      // With no device control in flight, cancellation is immediate. Do not
      // enqueue a needless transition just to stop an already-idle device.
      unawaited(
        input.cancel().catchError((Object error, StackTrace stack) {
          AppLog.error('call', 'capture shutdown failed', error, stack);
        }),
      );
      return;
    }
    // Invalidate the capture ticket immediately, but stop its device only after
    // any already-started pause/resume. Otherwise a late resume can reopen it.
    _localPlaybackTransition = _localPlaybackTransition
        .then((_) => input.cancel())
        .catchError((Object error, StackTrace stack) {
          AppLog.error('call', 'capture shutdown failed', error, stack);
        });
  }

  Future<bool> _queueLocalPlaybackTransition(
    int generation, {
    required bool pause,
  }) {
    final input = _sttInput;
    _localPlaybackTransitionsPending++;
    final operation = _localPlaybackTransition
        .catchError((Object error, StackTrace stack) {
          AppLog.error(
            'call',
            'local playback transition failed',
            error,
            stack,
          );
        })
        .then((_) async {
          // A pause() since has cancelled this capture (holds outlive it,
          // CALL-43): touching the device now would pause the next one.
          if (generation != _localPlaybackGeneration ||
              !identical(input, _sttInput)) {
            _localPlaybackTransitionsPending--;
            return false;
          }
          try {
            // Only this call's own session: another feature's dictation that
            // took the mic since must not be paused or resumed from here.
            if (pause) {
              await input?.pause();
            } else {
              await input?.resume();
            }
            return true;
          } catch (error, stack) {
            AppLog.error(
              'call',
              'local playback transition failed',
              error,
              stack,
            );
            return false;
          } finally {
            _localPlaybackTransitionsPending--;
          }
        });
    _localPlaybackTransition = operation.then<void>((_) {});
    return operation;
  }

  /// Toggle mute/unmute — the mute button's action.
  void togglePause() {
    if (_muted) {
      unmute();
    } else {
      mute();
    }
  }

  /// Whether the most-recent exchange can be redone. Only the LATEST turn is
  /// withdrawable (item 2) — redo does NOT walk backward through history. The
  /// rule: the VERY LAST turn in the list must be non-cancelled and there must
  /// be a non-cancelled user turn to withdraw. After a redo the tail turns are
  /// cancelled, so this returns false until the user speaks a fresh turn.
  bool get canRedoLastTurn {
    // Free talk has no Redo (owner, 2026-11-24).
    if (state.freeTalk) return false;
    if (state.turns.isEmpty) return false;
    if (state.turns.last.cancelled) return false; // already redone the tail
    return state.turns.any((t) => t.role == Role.user && !t.cancelled);
  }

  /// Cancel the last exchange (user mis-spoke): mark the most recent
  /// non-cancelled USER turn AND the assistant reply that followed it as
  /// [CallTurn.cancelled] (struck-through, NOT deleted), stop any in-flight
  /// reply/speech, and re-arm listening so they can redo the turn. The cancelled
  /// turns are excluded from future LLM context.
  void cancelLastExchange() {
    if (!canRedoLastTurn) return;
    // Find the last non-cancelled user turn.
    int userIdx = -1;
    for (var i = state.turns.length - 1; i >= 0; i--) {
      final t = state.turns[i];
      if (t.role == Role.user && !t.cancelled) {
        userIdx = i;
        break;
      }
    }
    if (userIdx < 0) return;

    // Stop any in-flight generation/speech for the current turn.
    _turnId++;
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _hintTimer?.cancel();
    _hintTimer = null;
    _cancelRequest(_replyKey);
    _cancelHints();
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    _llmSub?.cancel();
    _llmSub = null;
    _ttsSub?.cancel();
    _ttsSub = null;
    _finalizing = false;

    // Mark that user turn + everything after it (its assistant reply) cancelled.
    final turns = [
      for (var i = 0; i < state.turns.length; i++)
        i >= userIdx
            ? state.turns[i].copyWith(cancelled: true, grammarPending: false)
            : state.turns[i],
    ];
    state = state.copyWith(turns: turns, partialTranscript: '');
    // Cancel the grammar and pronunciation checks of the cancelled turns still
    // in flight (the cancelled-turn guards drop a late result anyway).
    for (var i = userIdx; i < turns.length; i++) {
      _cancelRequest(('grammar', turns[i].id));
      _pronCancels.remove(turns[i].id)?.cancel();
    }

    // Re-arm listening for the redo only while the call is live. An idle call
    // (a History call, a start that was refused or abandoned) keeps its mic
    // closed, and a paused one re-arms when it resumes.
    if (!_stopped && state.active && state.phase != CallPhase.paused) {
      _listenTurn();
    }
    // Save the strike at once, as Hide does: a History call or a paused one
    // may not be saved again before Buddy quits (CALL-53 line 1).
    unawaited(_persist());
  }

  /// Hides tutor line [turnId] on this device (Report → Hide), or shows it
  /// again. It stays saved; while hidden, Call shows a line with Show in its
  /// place and leaves it out of later replies, tips, the call's title and
  /// grammar checks. Hiding the line being read out stops the voice, as a tap
  /// on the circle does, and its tips go with it.
  void setHidden(String turnId, bool hidden) {
    final turn = state.turns.where((t) => t.id == turnId).firstOrNull;
    if (turn == null || turn.hidden == hidden) return;
    final latest = hidden && _lastSpokenAssistantTurn()?.id == turnId;
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId ? t.copyWith(hidden: hidden) : t,
      ],
    );
    if (latest) {
      if (state.phase == CallPhase.speaking) {
        interrupt();
      } else {
        _cancelHints();
      }
    }
    unawaited(_persist());
  }

  /// Hides the pronunciation feedback under learner turn [turnId] on this
  /// device (Report → Hide), or shows it again. Saved with the turn; its
  /// grammar feedback keeps a Hide of its own ([setGrammarHidden]).
  void setPronunciationHidden(String turnId, bool hidden) {
    final critique = state.turns
        .where((t) => t.id == turnId)
        .firstOrNull
        ?.pronCritique;
    if (critique == null || critique.hidden == hidden) return;
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId
              ? t.copyWith(pronCritique: critique.copyWith(hidden: hidden))
              : t,
      ],
    );
    unawaited(_persist());
  }

  /// Hides the grammar feedback under learner turn [turnId] on this device
  /// (Report → Hide), or shows it again. Saved with the turn.
  void setGrammarHidden(String turnId, bool hidden) {
    final turn = state.turns.where((t) => t.id == turnId).firstOrNull;
    if (turn == null || !turn.reviewed || turn.grammarHidden == hidden) return;
    state = state.copyWith(
      turns: [
        for (final t in state.turns)
          t.id == turnId ? t.copyWith(grammarHidden: hidden) : t,
      ],
    );
    unawaited(_persist());
  }

  /// Whether any of the lines [ids] of call [sessionId] is hidden now: as
  /// shown while the call is open, otherwise as saved.
  Future<bool> _anyHidden(String sessionId, Set<String> ids) async {
    if (_sessionId == sessionId) {
      return state.turns.any((t) => t.hidden && ids.contains(t.id));
    }
    final rows = await ref.read(callRepoProvider).turnRowsFor(sessionId);
    return rows.any((t) => t.hidden && ids.contains(t.id));
  }

  /// The learner picked one of the suggested topics.
  ///
  /// Cuts the greeting off if it is still playing — they have decided what to
  /// talk about, and making them sit through "nice to have you here" first
  /// would be the app talking over its own user. Then speaks that topic's
  /// opener as the real first line of the conversation.
  void pickTopic(CallTopic topic) {
    if (_stopped || !state.active || state.phase == CallPhase.paused) return;
    _cancelRequest(_topicKey);
    _topicsPending = false;
    // Lazy: `topic.label` is generated conversation copy, not app state — no
    // reason to format it into a string when nothing is reading the log.
    AppLog.logLazy(
      'call',
      () =>
          'topic picked label=${topic.label} openerChars=${topic.opener.length}',
    );
    // Supersede whatever is speaking, INCLUDING the greeting.
    _turnId++;
    final turnId = _turnId;
    final speech = ref.read(speechServiceProvider);
    // Topic selection switches from the user's half of the duplex to the
    // assistant's. Detach STT before audio starts so the opener cannot be
    // transcribed as the user's answer, and retire mute's pending final timer.
    _sttSub?.cancel();
    _sttSub = null;
    _captureOwner.supersede();
    _sttInput = null;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    _awaitingFinal = false;
    _finalizing = false;
    _turnText = '';
    _turnPcm = null;
    _speaking = false;
    _ttsSub?.cancel();
    _ttsSub = null;
    _endpointTimer?.cancel();
    _endpointTimer = null;

    _spokenOpener = topic.opener;
    _pickedTopic = topic.label;
    state = state.copyWith(
      title: topic.label,
      phase: CallPhase.speaking,
      // The pills have done their job; leaving them up would invite a second
      // pick over a conversation that has already started.
      topics: const [],
      hints: const [],
      turns: [
        // Keep the greeting as seq 0. A selected topic adds the model's real
        // opener after it; the learner's answer follows both in history.
        ...state.turns,
        CallTurn(
          id: '${_sessionId ?? 'live'}_topic_opener_$turnId',
          role: Role.assistant,
          text: topic.opener,
          // This IS conversation: unlike the canned hello it names the topic
          // the learner chose and is the question their first answer responds
          // to. Marking it as an opener filtered it out of persistence, so a
          // reopened call began with an answer to a missing question.
          opener: false,
          modelRef: topic.modelRef,
        ),
      ],
    );
    // The opener gives the helper everything it needs. Generate while TTS is
    // speaking, then reveal the result in [_afterSpeak], so cloud latency is
    // hidden without putting text on screen that competes with the voice.
    unawaited(_generateHints());
    _speakDone = false;
    // A one-shot `speakCall`, same as the greeting — no sink to close, so any
    // finalizer left over from a PRIOR streamed reply must not run against
    // this turn.
    _pendingReplyFinalize = null;
    _ttsSub = speech
        .speakCall(topic.opener, localeId: state.language)
        .listen(
          (event) {
            if (event is TtsError) {
              _handleTtsError(turnId, event.cause ?? StateError(event.message));
            } else if (event is TtsUnsupportedScript) {
              _warnSkippedScript(turnId, event.script);
            } else if (event is TtsCompleted) {
              _warnSkippedSentences(turnId, event.skipped);
            }
          },
          onError: (Object error) {
            _handleTtsError(turnId, error);
            _afterSpeak(turnId);
          },
          onDone: () => _afterSpeak(turnId),
        );
  }

  /// Tap-to-stop: cut the tutor's reply and speech, then listen. Only a tap
  /// calls this. The microphone is closed while the tutor thinks and speaks,
  /// so no voice or background noise can stop the tutor.
  void interrupt() {
    if (state.phase != CallPhase.speaking &&
        state.phase != CallPhase.thinking) {
      return;
    }
    _turnId++;
    _cancelHints();
    _cancelRequest(_replyKey);
    _llmSub?.cancel();
    _llmSub = null;
    // Closes the sentence sink of a reply still streaming when the tap lands
    // (no-op otherwise) — nothing else would close it.
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    _ttsSub?.cancel();
    _ttsSub = null;
    if (!_stopped) _listenTurn();
  }

  Future<void> _teardown({bool updateState = true}) async {
    _stopped = true;
    // A pronunciation check still running outlives the call and still lands,
    // so its turn keeps Retry away until then (REG-291 line 2).
    bool stale(CallTurn t) => t.pronPending && !_pronCancels.containsKey(t.id);
    if (updateState && ref.mounted && state.turns.any(stale)) {
      state = state.copyWith(
        turns: [
          for (final t in state.turns)
            stale(t) ? t.copyWith(pronPending: false) : t,
        ],
      );
    }
    _requests.cancelAll();
    _captureOwner.supersede();
    _sttInput = null;
    _topicsPending = false;
    _turnId++;
    _cancelHints(clearState: false);
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _finalGraceTimer?.cancel();
    _finalGraceTimer = null;
    _awaitingFinal = false;
    final stt = _sttSub;
    _sttSub = null;
    final tts = _ttsSub;
    _ttsSub = null;
    final llm = _llmSub;
    _llmSub = null;
    final rescore = _rescoreSub;
    _rescoreSub = null;
    // Detach every owned resource before awaiting the cancellations. A new
    // session opened during shutdown keeps its own subscriptions intact.
    final closing = Future.wait<void>([
      if (stt != null) stt.cancel(),
      if (tts != null) tts.cancel(),
      if (llm != null) llm.cancel(),
      if (rescore != null) rescore.cancel(),
    ]);
    _pendingReplyFinalize?.call();
    _pendingReplyFinalize = null;
    // A Read or Replay still playing keeps its hold, as at [pause], so the
    // call continued or started next opens its mic only once it ends
    // (CALL-56). The capture it paused is gone, so its release has nothing
    // to resume. With none left, a new generation keeps a late transition of
    // the old capture off the next one.
    if (_localPlaybacks == 0) {
      _localPlaybackGeneration++;
      _localPlaybackPause = null;
    }
    _localPlaybackPausedCapture = false;
    _localPlaybackStoppedHints = false;
    _releaseLocalPlaybackWaiters();
    await closing;
    await _localPlaybackTransition;
  }
}

final callProvider = NotifierProvider<CallController, CallState>(
  CallController.new,
);

/// The live mic level (0..1) while the learner speaks, for the circle's
/// equalizer alone, so it reacts to the actual voice (flat on silence). Kept
/// out of [CallState]: up to 15 updates a second each rebuilt the whole Call
/// screen and its transcript (CALL-49 line 3).
final callSoundLevelProvider = NotifierProvider<CallSoundLevel, double>(
  CallSoundLevel.new,
);

class CallSoundLevel extends Notifier<double> {
  @override
  double build() => 0;

  void set(double level) => state = level;
}

/// How long a set of tips may take before it is dropped; tests override it.
final callHintTimeoutProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 35),
);
