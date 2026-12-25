import '../../domain/speech/speech.dart';

/// A clip that broke off while it played: the player reported [cause] (its
/// stream or the output device failed) after playback had started, and no
/// completion follows. A clip that cannot start is skipped and the read goes
/// on; this one ends the read with a [TtsError] carrying [cause], which each
/// reader shows as its read-aloud failure notice.
class TtsPlaybackBrokeOff implements Exception {
  const TtsPlaybackBrokeOff(this.cause);
  final Object cause;

  /// The player's own error, under a broken-off clip.
  static Object causeOf(Object error) =>
      error is TtsPlaybackBrokeOff ? error.cause : error;

  @override
  String toString() => 'playback broke off: $cause';
}

/// A text-to-speech engine. One active backend is chosen per platform; all
/// present the same [speak] stream contract.
///
/// [providesWordBoundaries] tells the UI whether [TtsWordBoundary] events will
/// arrive. Current sherpa-onnx and cloud engines do not provide these events,
/// so read-aloud uses playback without word highlighting.
abstract class TtsBackend {
  /// Stable backend id (e.g. `sherpa`).
  String get id;

  /// Human label for settings UI.
  String get label;

  /// Whether [speak] emits [TtsWordBoundary] events (for word highlighting).
  bool get providesWordBoundaries;

  /// Whether the on-device runtime or configured cloud backend is available.
  Future<bool> isSupported();

  /// The language codes this backend offers (e.g. `en-US`, `zh-CN`), for the
  /// read-aloud voice picker. Empty if none/unsupported.
  Future<List<String>> languages();

  /// Speaks [text], streaming [TtsEvent]s (started, word boundaries when
  /// [providesWordBoundaries], completed/cancelled, errors). Completes the
  /// stream when playback ends.
  ///
  /// [instruct] is an optional natural-language tone/style instruction (e.g.
  /// "speak calmly", "用愤怒的语气说"). Qwen3-TTS variants use it; backends such
  /// as Kokoro ignore it. Product-level policy decides who may provide it.
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct});

  /// Reads a STREAM of text chunks as they arrive (read-while-streaming). Each
  /// chunk is segmented + queued to the synth pipeline in order. Defaults to a
  /// one-shot join for backends that don't stream natively.
  Stream<TtsEvent> speakStream(
    Stream<String> chunks, {
    String? localeId,
    String? instruct,
  }) async* {
    final buf = StringBuffer();
    await for (final c in chunks) {
      buf.write(c);
    }
    yield* speak(buf.toString(), localeId: localeId, instruct: instruct);
  }

  /// Stops playback immediately (emits [TtsCancelled]).
  Future<void> stop();

  /// Releases native/player resources owned by this backend.
  void dispose();

  /// Warms up backend synthesizer / network connections.
  Future<void> warmUp() async {}

  /// Current playback speed (if supported).
  double? get speed => null;

  /// Current speaker id (if supported).
  int? get speakerId => null;

  /// Updates runtime parameters on a cached backend.
  void updateParameters({double? speed, int? speakerId}) {}

  /// Refreshes parameters from a freshly-resolved backend instance.
  void refreshFrom(TtsBackend other) {
    updateParameters(speed: other.speed, speakerId: other.speakerId);
  }
}
