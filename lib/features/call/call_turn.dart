import '../../domain/llm/llm.dart' show Role;
import 'call_correction_service.dart' show GrammarAlternative;
import 'pronunciation_critic.dart' show PronCritique;

/// A single call turn (user utterance or tutor reply). Grammar corrections are
/// attached LATER (review-time), so they're nullable here.
///
/// Lives in its own library, apart from the controller that drives the call,
/// because it is also the shape `CallRepo` persists and reads back. The
/// controller reaches the microphone and filesystem; the repo should not depend
/// on either. The turn itself is plain data.
class CallTurn {
  const CallTurn({
    required this.id,
    required this.role,
    required this.text,
    this.streaming = false,
    this.reviewed = false,
    this.grammarAttempts = 0,
    this.grammarFailed = false,
    this.grammarPending = false,
    this.grammarError,
    this.cancelled = false,
    this.correction,
    this.explanation,
    this.grammarScore,
    this.audioPath,
    this.pronCritique,
    this.pronModelRef,
    this.pronError,
    this.pronAttempts = 0,
    this.pronPending = false,
    this.pronAudioUnavailable = false,
    this.grammarAlternatives = const [],
    this.grammarModelRef,
    this.grammarHidden = false,
    this.opener = false,
    this.modelRef,
    this.hidden = false,
    this.freeTalk = false,
    this.evidence,
  });

  /// The id of the canned greeting ([opener]) that opens session
  /// [sessionId]. Globally unique: `call_turns.id` is the table's primary key,
  /// while [turnId] restarts at 0 with every app process.
  static String greetingId(String sessionId, int turnId) =>
      '${sessionId}_opener_$turnId';

  /// Whether [id] is a [greetingId]. The [opener] mark has no column, so a
  /// saved call's greeting is recognized by its id when it loads (CALL-45
  /// line 6). A picked topic's opener (`_topic_opener_`) is conversation.
  static bool isGreetingId(String id) =>
      id.contains('_opener_') && !id.contains('_topic_opener_');

  final String id;
  final Role role; // user | assistant
  final String text;
  final bool streaming;

  /// True once the review-time correction pass has run for this (user) turn.
  /// Distinguishes "already checked, no change needed" (reviewed=true,
  /// correction=null) from "not yet checked" (reviewed=false).
  final bool reviewed;
  final int grammarAttempts;
  final bool grammarFailed;

  /// In-flight UI state only. Saved failure state recovers an interrupted check.
  final bool grammarPending;

  /// Locale-independent stored cause (or a legacy diagnostic sentence).
  /// Present with `presentStoredError`; interrupted checks use their marker.
  final String? grammarError;

  /// True when the user cancelled this exchange (mis-spoke). Kept in the list
  /// and rendered struck-through — NOT deleted — but excluded from the LLM
  /// conversation context on subsequent turns.
  final bool cancelled;

  /// Review-time grammar feedback for a USER turn (null until computed / if OK).
  final String? correction;
  final String? explanation;

  /// Turn-level grammar score (0–100) from the review pass. Null until computed.
  final int? grammarScore;

  /// Path to the saved WAV of the user's speech for this turn, for replay/review
  /// (pronunciation). Null for assistant turns or when capture was unavailable.
  final String? audioPath;

  /// Word-level pronunciation feedback from a cloud model that heard the recording.
  /// Null when no model is configured or its critique failed.
  final PronCritique? pronCritique;

  /// The pronunciation model selection captured when this turn finished.
  /// Null means no pronunciation review; a model ref opts in to cloud review.
  ///
  /// The setting can change while audio is being written or a cloud request is
  /// in flight. Reading it later makes a switch retroactively change who scores
  /// an earlier turn, and lets a late result from the previous choice overwrite
  /// the new one.
  final String? pronModelRef;

  /// Stored provider failure, presented in the current locale.
  final String? pronError;
  final int pronAttempts;

  /// In-flight and recording-availability UI state; never persisted.
  final bool pronPending;
  final bool pronAudioUnavailable;

  /// Other natural ways to say what the learner said, from the review pass.
  ///
  /// Kept even when the turn scored 100: "correct" is where a learner stops
  /// improving unless they are shown what else they could have said.
  final List<GrammarAlternative> grammarAlternatives;

  /// `providerId/modelId` of the model that wrote this turn's grammar
  /// feedback (the grammar model the check ran on, not the tutor's), named
  /// by Report. Null until checked, and for feedback saved before it was
  /// recorded.
  final String? grammarModelRef;

  /// The user hid this turn's grammar feedback on this device (Report →
  /// Hide): the open Grammar chip shows a line with Show in place of the
  /// panel. The pronunciation feedback's Hide is its own
  /// ([PronCritique.hidden]).
  final bool grammarHidden;

  /// The spoken greeting that opens a fresh call.
  ///
  /// Shown like any other assistant turn — it is the tutor's first line, and
  /// the learner is expected to answer it. But it is NOT conversation: it is
  /// excluded from the history sent to the model (which should see the
  /// exchange, not our own scene-setting) and from the text the call's title
  /// is written from. It is saved with the call once the learner answers (a
  /// call where nothing was said persists nothing), and marked again when the
  /// call loads ([isGreetingId]).
  ///
  /// It used to be audio only. That made a TTS failure indistinguishable from
  /// the app doing nothing: no bubble, no error, just silence.
  final bool opener;

  /// `providerId/modelId` of the model that wrote this tutor line (its reply,
  /// or the opener of a topic the learner picked), named by Report. Null for
  /// the learner's turns and the canned greeting, which no model wrote.
  final String? modelRef;

  /// The user hid this tutor line on this device (Report → Hide). It stays
  /// saved; Call shows a line with Show in its place, never replays it, and
  /// leaves it out of everything later sent to a model.
  final bool hidden;

  /// The learner said this at the Free talk level ([CallLevel.free]): no
  /// tutor heard it, so it is never grammar-checked or scored, now or after
  /// a switch back to a tutor level, and shows no feedback under it. Saved
  /// with the grammar state (`encodeGrammarState`), so a reopened call keeps
  /// it.
  final bool freeTalk;

  /// What this Free talk reply took in: the web, a search or a page
  /// ([outside]), or a third-party tool's output ([thirdParty]), so a later
  /// turn's tools start as untrusted as a chat's do (MCP_PLAN §6.3). Saved
  /// with the grammar state (`encodeGrammarState`), so a call opened from
  /// History asks only where a reply really took in MCP output (owner,
  /// 2026-11-25, REG-312.3 A). Null for a tutor's line and for a reply
  /// saved before Buddy kept it.
  final ({bool outside, bool thirdParty})? evidence;

  CallTurn copyWith({
    String? text,
    bool? streaming,
    bool? reviewed,
    int? grammarAttempts,
    bool? grammarFailed,
    bool? grammarPending,
    String? grammarError,
    bool? cancelled,
    String? correction,
    String? explanation,
    int? grammarScore,
    String? audioPath,
    PronCritique? pronCritique,
    String? pronModelRef,
    String? pronError,
    int? pronAttempts,
    bool? pronPending,
    bool? pronAudioUnavailable,
    bool clearPronError = false,
    List<GrammarAlternative>? grammarAlternatives,
    String? grammarModelRef,
    bool? grammarHidden,
    bool? opener,
    bool? hidden,
    bool clearGrammar = false,
    ({bool outside, bool thirdParty})? evidence,
  }) => CallTurn(
    id: id,
    role: role,
    text: text ?? this.text,
    streaming: streaming ?? this.streaming,
    reviewed: reviewed ?? this.reviewed,
    grammarAttempts: clearGrammar
        ? 0
        : (grammarAttempts ?? this.grammarAttempts),
    grammarFailed: clearGrammar ? false : (grammarFailed ?? this.grammarFailed),
    grammarPending: clearGrammar
        ? false
        : (grammarPending ?? this.grammarPending),
    grammarError: clearGrammar || grammarFailed == false
        ? null
        : (grammarError ?? this.grammarError),
    cancelled: cancelled ?? this.cancelled,
    correction: clearGrammar ? null : (correction ?? this.correction),
    explanation: clearGrammar ? null : (explanation ?? this.explanation),
    grammarScore: clearGrammar ? null : (grammarScore ?? this.grammarScore),
    audioPath: audioPath ?? this.audioPath,
    pronCritique: pronCritique ?? this.pronCritique,
    pronModelRef: pronModelRef ?? this.pronModelRef,
    pronError: clearPronError ? null : (pronError ?? this.pronError),
    pronAttempts: clearPronError ? 0 : (pronAttempts ?? this.pronAttempts),
    pronPending: pronPending ?? this.pronPending,
    pronAudioUnavailable: audioPath != null && audioPath != this.audioPath
        ? false
        : (pronAudioUnavailable ?? this.pronAudioUnavailable),
    grammarAlternatives: clearGrammar
        ? const []
        : (grammarAlternatives ?? this.grammarAlternatives),
    grammarModelRef: clearGrammar
        ? null
        : (grammarModelRef ?? this.grammarModelRef),
    grammarHidden: clearGrammar ? false : (grammarHidden ?? this.grammarHidden),
    opener: opener ?? this.opener,
    modelRef: modelRef,
    hidden: hidden ?? this.hidden,
    freeTalk: freeTalk,
    evidence: evidence ?? this.evidence,
  );
}
