/// Domain types for the voice subsystem (speech-to-text + text-to-speech).
///
/// On-device and cloud backends emit streams with one contract for the UI.
/// See [SttBackend] / [TtsBackend] in `services/speech/`.
library;

import '../../core/ort_support.dart';
import '../../l10n/app_localizations.dart';
import 'speech_script.dart';

export 'speech_script.dart' show SpeechScript;

// ============================ STT ============================

/// A speech-to-text event stream item.
sealed class SttEvent {
  const SttEvent();
}

/// An interim transcript that may still change. UIs show it live but shouldn't
/// commit it (e.g. dictation preview text).
class SttPartial extends SttEvent {
  const SttPartial(this.text);
  final String text;
}

/// A single recognized token with its start time (seconds from the utterance
/// start). Emitted alongside [SttFinal] when the backend exposes per-token
/// timestamps (sherpa offline models do). Used for timed transcript highlighting.
class SttToken {
  const SttToken(this.text, this.start);

  /// The token piece as produced by the model's tokenizer. For SenseVoice
  /// (BPE/char) English tokens carry a leading space marker; Chinese are
  /// per-character. Consumers should trim/join as appropriate.
  final String text;

  /// Start time in seconds from the beginning of the utterance.
  final double start;
}

/// The recognized transcript for a completed utterance. This is the value to
/// commit (e.g. insert into the composer).
class SttFinal extends SttEvent {
  const SttFinal(
    this.text, {
    this.tokens = const [],
    this.pcm16k,
    this.terminalErrorFollows = false,
  });
  final String text;

  /// This text is retained before a permanent [SttError], not a successful
  /// turn to answer. Dictation still commits it; Call waits for the error.
  final bool terminalErrorFollows;

  /// Per-token timestamps for the utterance, in order. Empty when the backend
  /// doesn't expose them (e.g. cloud STT) — consumers must tolerate that.
  final List<SttToken> tokens;

  /// The raw 16 kHz mono PCM (16-bit little-endian) captured for this utterance,
  /// so callers can save/replay the audio (e.g. pronunciation review). Null when
  /// the backend doesn't retain it. Consumers must tolerate absence.
  final List<int>? pcm16k;
}

/// A change in the listening lifecycle. [SttListenState.done] means the session
/// ended (timeout, silence, or [SttBackend.stop]); the UI should disarm the mic.
/// [SttListenState.preparing] means the recognizer is not ready yet. The facade
/// already captures and buffers PCM during preparation; the UI shows warming,
/// not the live wave, until [SttListenState.listening].
enum SttListenState { preparing, listening, notListening, done }

class SttStateChanged extends SttEvent {
  const SttStateChanged(this.state);
  final SttListenState state;
}

/// The shared PCM microphone input level (0..1), for a live waveform / pulse.
class SttSoundLevel extends SttEvent {
  const SttSoundLevel(this.level);
  final double level;
}

/// A better transcript for an utterance already shown on screen.
///
/// Streaming decodes phrase-by-phrase as silence arrives — that is what makes
/// text appear live — but each phrase is decoded without the context of its
/// neighbours. Re-decoding the finished utterance in one pass lets the SAME
/// recognizer use that context. It matters most in Call, where the user cannot
/// correct the transcript by hand and where it doubles as the reference the
/// pronunciation scorer measures against.
///
/// [requestId] ties the result to the turn that asked for it, so a late reply
/// cannot overwrite a newer turn.
class SttRescored extends SttEvent {
  const SttRescored(this.text, this.requestId);
  final String text;
  final int requestId;
}

/// Whether the recognizer's VAD currently hears speech.
///
/// The live "is the user still talking?" signal, and the only event that can
/// answer it: [SttPartial] arrives only once a phrase has been DECODED, so a
/// speaker who pauses between words, or whose audio is still being decoded,
/// looks idle to anything watching text. Endpointing must gate on this instead,
/// or it cuts people off mid-sentence.
///
/// Emitted on change. Backends without a VAD simply never send it.
class SttVoiceActivity extends SttEvent {
  const SttVoiceActivity(this.speaking);
  final bool speaking;
}

/// A recognition error. [permanent]: the recognizer won't recover without
/// listening again (a model that won't load, a refused cloud upload, no
/// microphone); transient errors (e.g. a brief no-match) can be ignored.
class SttError extends SttEvent {
  const SttError(this.message, {this.permanent = false, this.cause});
  final String message;
  final bool permanent;

  /// Original backend failure, retained for localized typed presentation.
  final Object? cause;
}

// ============================ TTS ============================

/// A text-to-speech playback event stream item.
sealed class TtsEvent {
  const TtsEvent();
}

/// Playback started for the utterance.
class TtsStarted extends TtsEvent {
  const TtsStarted();
}

/// The synthesizer reached a word. [start]/[end] are character offsets into the
/// spoken text so the UI can highlight the current word. Reserved for backends
/// with [TtsBackend.providesWordBoundaries]; current backends do not emit these.
class TtsWordBoundary extends TtsEvent {
  const TtsWordBoundary({
    required this.word,
    required this.start,
    required this.end,
  });
  final String word;
  final int start;
  final int end;
}

/// Playback finished normally.
///
/// [skipped] counts sentences the voice couldn't read and left out: a cloud
/// sentence whose request failed twice, or an on-device sentence that made
/// no sound. Chat, Translate and Call say so after the read with one notice
/// (owner, 2026-11-30, SPEECH-56 A). A sentence in a script the on-device
/// voice can't pronounce is not counted: [TtsUnsupportedScript] warns of it.
class TtsCompleted extends TtsEvent {
  const TtsCompleted({this.skipped = 0});
  final int skipped;
}

/// The on-device voice (Kokoro, English only) met a script it can't pronounce,
/// such as Chinese inside an English reply. The backend skips those segments;
/// Chat, Translate and OCR stop the read and warn that a cloud read-aloud model
/// is needed.
///
/// Carries the [SpeechScript] itself, NOT a label: the notification is built
/// from `voiceReadAloudEnglishOnly`, so a label decided down here would fill a
/// translated sentence with an English word ("本地暂不支持Chinese朗读").
/// The controller resolves the script through the catalog instead.
class TtsUnsupportedScript extends TtsEvent {
  const TtsUnsupportedScript(this.script);
  final SpeechScript script;
}

/// Playback was stopped/cancelled before completing.
class TtsCancelled extends TtsEvent {
  const TtsCancelled();
}

/// A synthesis/playback error.
class TtsError extends TtsEvent {
  const TtsError(this.message, {this.cause});
  final String message;

  /// Original transport/player failure, never its diagnostic string in the UI.
  final Object? cause;
}

// ======================= Languages =======================

/// An available STT recognition locale, identified by its engine [id]
/// (`''` = auto-detect, `en`, `zh`, `yue`, `ja`, `ko`).
///
/// Carries the ID ONLY. A `name` field used to travel with it and every picker
/// rendered that name, so a Chinese UI listed "English / Cantonese / Japanese"
/// in English. The id is the contract; [sttLocaleLabel] decides what is shown.
class SttLocale {
  const SttLocale(this.id);

  /// The engine's language pin, persisted under `voice.stt.locale`. Stable: the
  /// sherpa backends branch on it, so it is never translated.
  final String id;
}

/// The label to SHOW for an STT locale [id].
///
/// Keyed on the id — the stable identity — so the rendered text follows the UI
/// language while the persisted pin never moves. An id the catalog has no name
/// for falls back to the id itself, which at least names the language the engine
/// was given rather than the wrong one.
String sttLocaleLabel(AppLocalizations l10n, String id) => switch (id) {
  '' => l10n.settingsVoiceLanguageAuto,
  'en' => l10n.settingsVoiceLanguageEn,
  'zh' => l10n.settingsVoiceLanguageZh,
  'yue' => l10n.settingsVoiceLanguageYue,
  'ja' => l10n.settingsVoiceLanguageJa,
  'ko' => l10n.settingsVoiceLanguageKo,
  _ => id,
};

// ======================= Availability =======================

/// What the UI should prompt the user to do when voice isn't available yet, so
/// it can offer a path forward instead of failing silently (per §8).
enum SpeechRemedy {
  /// The OS microphone (and, for STT, speech-recognition) permission is denied
  /// or not yet requested. Prompt to grant it.
  grantPermission,

  /// The system has no audio input device at all (a Mac mini or Mac Studio
  /// without a microphone). Prompt to connect one.
  connectMicrophone,

  /// No on-device speech model for this use is downloaded. Prompt to download
  /// one.
  downloadModel,

  /// A cloud backend is selected but no API key is stored. Prompt to add one.
  addCloudKey,

  /// The language has no on-device read-aloud voice (only English has one); a
  /// cloud voice can read it. Prompt to choose one.
  useCloudVoice,

  /// The platform has no usable backend for this capability at all.
  unsupported,
}

/// The resolved state of a voice capability (STT or TTS) on this device right
/// now: either an active backend id is available, or a [remedy] tells the UI
/// what to prompt.
class SpeechAvailability {
  const SpeechAvailability.available(this.backendId) : remedy = null;
  const SpeechAvailability.unavailable(this.remedy) : backendId = null;

  /// The id of the backend that will be used (`cloud`, `sherpa` or
  /// `on-device`), or null.
  final String? backendId;

  /// Why it's unavailable and what to prompt — null when [available].
  final SpeechRemedy? remedy;

  bool get isAvailable => backendId != null;
}

/// Which capability a remedy message is about — the subject of the sentence.
///
/// A TYPED value, not the English word: [remedyMessage] used to take a
/// `capability` string and every caller passed `'Voice input'` / `'Read-aloud'`,
/// so a translated sentence got an English subject spliced into it.
enum SpeechCapability { voiceInput, readAloud }

/// The capability's name, as the sentence's subject.
String speechCapabilityLabel(
  AppLocalizations l10n,
  SpeechCapability capability,
) => switch (capability) {
  SpeechCapability.voiceInput => l10n.speechCapabilityVoiceInput,
  SpeechCapability.readAloud => l10n.speechCapabilityReadAloud,
};

/// What the user has to DO about [remedy], for [capability].
///
/// Callers used to hardcode "download one first" for every remedy, which sent
/// people hunting for a missing model when the real cause was an unselected
/// cloud voice or a missing API key. Now the remedy is matched exhaustively AND
/// resolved through the catalog, so neither the cause nor the language can drift.
/// Voice input has its own sentences where the fix is a model: it needs a
/// speech-to-text model, while a cloud voice is a read-aloud setting.
String speechRemedyMessage(
  AppLocalizations l10n, {
  required SpeechCapability capability,
  required SpeechRemedy? remedy,
}) => speechRemedyNotice(l10n, capability: capability, remedy: remedy).message;

/// [speechRemedyMessage]'s sentence, with the toast's short text where the
/// sentence is long: a saved notice keeps the sentence, its toast says the
/// short text (owner, 2026-11-13).
({String message, String? summary}) speechRemedyNotice(
  AppLocalizations l10n, {
  required SpeechCapability capability,
  required SpeechRemedy? remedy,
}) {
  final subject = speechCapabilityLabel(l10n, capability);
  final voiceInput = capability == SpeechCapability.voiceInput;
  return switch (remedy) {
    SpeechRemedy.addCloudKey => (
      message: voiceInput
          ? l10n.speechRemedyVoiceInputAddCloudKey
          : l10n.speechRemedyAddCloudKey(subject),
      summary: null,
    ),
    SpeechRemedy.grantPermission => (
      message: l10n.voiceMicPermissionDenied,
      summary: null,
    ),
    SpeechRemedy.connectMicrophone => (
      message: l10n.speechRemedyConnectMicrophone(subject),
      summary: null,
    ),
    // Name the OS and the fix when that's WHY it's unsupported. The generic
    // "not supported on this device" reads as permanent, when in fact an OS
    // update — or a cloud model, right now — restores the feature.
    SpeechRemedy.unsupported => (
      message: _unsupportedMessage(l10n, capability, subject),
      summary: null,
    ),
    SpeechRemedy.downloadModel =>
      voiceInput
          ? (message: l10n.speechRemedyVoiceInputDownloadModel, summary: null)
          : (
              message: l10n.speechRemedyDownloadModel(subject),
              summary: l10n.speechRemedyDownloadModelShort(subject),
            ),
    // Every read-aloud caller answers useCloudVoice first with Kokoro's
    // English-only warning, which names the language (`voiceReadAloudEnglishOnly`
    // through `readAloudNeedsCloudVoice`); voice input never gets it.
    SpeechRemedy.useCloudVoice ||
    null => (message: l10n.speechRemedyUnavailable(subject), summary: null),
  };
}

/// "Unsupported" names the OS requirement when the host macOS is the reason —
/// otherwise it stays generic, since on other platforms the cause isn't the OS.
String _unsupportedMessage(
  AppLocalizations l10n,
  SpeechCapability capability,
  String subject,
) {
  final os = OrtSupport.currentMacOsVersion;
  if (os == null) return l10n.speechRemedyUnsupported(subject);
  final required = OrtSupport.requiredMacOsVersion;
  return switch (capability) {
    SpeechCapability.voiceInput => l10n.speechRemedyVoiceInputUnsupportedOs(
      required,
      os,
    ),
    SpeechCapability.readAloud => l10n.speechRemedyUnsupportedOs(
      subject,
      required,
      os,
    ),
  };
}
