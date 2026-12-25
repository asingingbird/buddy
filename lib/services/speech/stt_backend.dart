import 'dart:typed_data';

import '../../domain/speech/speech.dart';
import 'audio_source.dart';

/// A speech-to-text engine. Lives in `services/` (the layer allowed platform +
/// key access). One active backend is chosen per platform by the
/// `SpeechBackendResolver`; all present the same [listen] stream contract.
///
/// Mic ownership is asymmetric and modeled by [capturesOwnAudio]:
///   * A backend owning its mic sets [capturesOwnAudio] = true.
///   * Current sherpa-onnx and cloud backends consume raw PCM from the shared
///     [AudioSource], with [capturesOwnAudio] = false.
abstract class SttBackend {
  /// Re-decodes a COMPLETE utterance and, if it can do better than the
  /// streamed transcript, emits [SttRescored] with [requestId].
  ///
  /// Optional: a backend that cannot batch-decode simply does nothing, and the
  /// caller keeps what streaming produced. Never throws. Returns whether a
  /// re-decode was actually requested (false: no answer will ever arrive).
  bool rescore(Uint8List pcm16, int requestId) => false;

  /// Re-decoded transcripts. Separate from [listen] because a rescore is asked
  /// for at turn END, after the listen stream has already closed.
  Stream<SttRescored> get rescoredStream => const Stream.empty();

  /// Stable backend id used for config and availability.
  String get id;

  /// Human label for settings UI.
  String get label;

  /// True when the backend captures the microphone itself. When false the
  /// backend consumes the injected [audioSource].
  bool get capturesOwnAudio;

  /// Whether the runtime or configured cloud backend is available.
  /// Does NOT check permission — that's the
  /// resolver's job. Cheap/cached after first call.
  Future<bool> isSupported();

  /// Whether this backend manages the microphone/speech permission itself
  /// in its own initialization or listening path. When true
  /// the resolver trusts [isSupported]/[hasPermission] and does NOT apply the
  /// generic AudioSource mic gate (which is for the P2 record-based
  /// backends). When false the facade must ensure mic permission separately.
  bool get managesOwnPermission => capturesOwnAudio;

  /// Whether this backend currently has the microphone permission it needs.
  Future<bool> hasPermission();

  /// Requests the permission this backend needs (triggers the OS prompt).
  /// Returns true if granted.
  Future<bool> requestPermission();

  /// The recognition locales this backend/platform offers (empty if none or
  /// unsupported). The UI lets the user pick one; passing its id to [listen]
  /// sets the recognition language.
  Future<List<SttLocale>> locales();

  /// Begins a listening session, streaming [SttEvent]s (partials, the final
  /// transcript, state changes, sound levels, errors). Ends on [stop], silence,
  /// or a platform timeout (emits [SttStateChanged] with
  /// [SttListenState.done]). [localeId] is an optional BCP-47 locale.
  ///
  /// [audioSource] is used only when [capturesOwnAudio] is false.
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource});

  /// Stops the current session and finalizes the transcript (a final result may
  /// still arrive on the stream).
  Future<void> stop();

  /// Aborts the current session, discarding any pending transcript.
  Future<void> cancel();

  /// Re-pins the recognition language mid-session ('' = auto-detect). Applies to
  /// subsequently-decoded audio; already-committed text is unaffected. No-op for
  /// backends that don't support it.
  void setLanguage(String language) {}
}
