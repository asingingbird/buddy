/// The legal [CallPhase] transitions for Call's half-duplex turn loop.
///
/// Half-duplex means the mic and TTS playback are never BOTH active: entering
/// `listening`/`transcribing` implies the assistant's voice has already been
/// stopped, and entering `speaking` implies STT capture has already been
/// stopped (or was never started). Every edge below corresponds to a real
/// call site in [CallController], each of which already performs that
/// teardown BEFORE changing the phase (`stopListening`/`stopSpeaking` in
/// `pause`, `pickTopic`, `interrupt`, `_afterSpeak`, `_endpointReached`, etc.).
/// This map exists to make that invariant an ENFORCED, testable contract
/// instead of an implicit property scattered across a dozen call sites: a
/// transition missing here is either a genuine product state that hasn't been
/// wired yet, or a bug (e.g. jumping straight from `speaking` to
/// `transcribing`, which would mean the mic produced a partial while the
/// assistant's own voice was still the audio source — an echo waiting to
/// happen).
///
/// A same-phase "transition" (`from == to`) is always legal — it's how a
/// `copyWith` that only touches an unrelated field (e.g. `muted`) is
/// expressed, not a real state change — and is intentionally NOT encoded in
/// [_edges] to keep the table exhaustive-but-minimal.
const Map<String, Set<String>> _edges = {
  // A fresh call always arms the user's turn first ([CallController.start]
  // sets `listening` before either resuming or greeting); the greeting itself
  // is entered FROM `listening`, never straight from `idle`.
  'idle': {'listening'},

  // The user's turn: a partial arrives (transcribing), muting finalizes with
  // no partial ever seen (thinking), the greeting/topic-pick supersedes it
  // (speaking), or the call ends/pauses/errors out.
  'listening': {'transcribing', 'thinking', 'speaking', 'idle', 'paused'},

  // A recognized/still-recognizing utterance: it either finishes with real
  // text (thinking), finishes empty and re-arms (listening), gets superseded
  // by a topic pick (speaking), or the call ends/pauses/errors out.
  'transcribing': {'thinking', 'listening', 'speaking', 'idle', 'paused'},

  // Waiting on the LLM reply: its TTS starts (speaking), it's interrupted/
  // redone (listening), or the call ends/pauses.
  'thinking': {'speaking', 'listening', 'idle', 'paused'},

  // The assistant's voice is playing: it finishes and re-arms the user's turn
  // (listening), or the call ends/pauses.
  'speaking': {'listening', 'idle', 'paused'},

  // Explicitly not listening/speaking: only [CallController.resume] (back to
  // listening) or ending the call leave this phase.
  'paused': {'listening', 'idle'},
};

/// Whether transitioning from [from] to [to] is a legal step in Call's
/// half-duplex turn loop. Same-phase is always legal (see [_edges]'s doc).
bool isLegalCallPhaseTransition(Enum from, Enum to) =>
    from.name == to.name || (_edges[from.name]?.contains(to.name) ?? false);
