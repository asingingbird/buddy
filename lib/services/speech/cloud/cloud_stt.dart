import 'dart:async';
import 'dart:typed_data';

import '../../../core/log.dart';
import '../../../domain/speech/speech.dart';
import '../audio_source.dart';
import '../stt_backend.dart';
import 'cloud_speech_adapter.dart';
import 'vad_chunker.dart';

/// Cloud speech-to-text backend. Does NOT own the mic
/// ([capturesOwnAudio] = false) — the facade injects a shared [AudioSource]
/// whose 16 kHz mono PCM16 stream is handed to a [CloudSttAdapter]:
///   * batch adapters (OpenAI-compatible, ElevenLabs): upload VAD-delimited
///     chunks and emit cumulative partials, then a final when capture ends.
///   * streaming adapter (Deepgram): websocket partials → finals.
///
/// [VadChunker] supplies local pause boundaries. Releasing the mic calls [stop],
/// closing the shared PCM stream and flushing the last batch chunk.
class CloudStt implements SttBackend {
  // Public named params intentionally map to private fields, which initialising
  // formals cannot express.
  // ignore_for_file: prefer_initializing_formals
  CloudStt({
    required CloudSttAdapter adapter,
    required CloudSpeechConfig config,
    required String backendId,
  }) : _adapter = adapter,
       _config = config,
       _backendId = backendId;

  final CloudSttAdapter _adapter;
  final CloudSpeechConfig _config;
  final String _backendId;

  AudioSource? _audioSource;
  CancelSignal? _cancel;

  /// No second pass in the cloud: the utterance already went up as paid
  /// requests (a batch adapter's chunks, a streaming adapter's session), and
  /// re-decoding it would upload the whole utterance again as another. The
  /// streamed transcript stands.
  @override
  bool rescore(Uint8List pcm16, int requestId) => false;

  @override
  Stream<SttRescored> get rescoredStream => const Stream.empty();

  @override
  String get id => _backendId;

  @override
  String get label => 'Cloud (${_adapter.id})';

  /// Cloud STT consumes the injected [AudioSource].
  @override
  bool get capturesOwnAudio => false;

  @override
  Future<bool> isSupported() async => true;

  /// Mic permission is handled by the injected [AudioSource] via the facade.
  @override
  Future<bool> hasPermission() async =>
      await _audioSource?.hasPermission() ?? false;

  @override
  Future<bool> requestPermission() async =>
      await _audioSource?.requestPermission() ?? false;

  /// The facade owns permission for record-based backends.
  @override
  bool get managesOwnPermission => false;

  /// Locale list comes from the facade's shared set; the adapter accepts any
  /// language hint per request.
  @override
  Future<List<SttLocale>> locales() async => const [];

  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) async* {
    final src = audioSource;
    if (src == null) {
      yield const SttError(
        'cloud STT: no audio source injected',
        permanent: true,
      );
      yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    _audioSource = src;
    final cancel = CancelSignal();
    _cancel = cancel;

    yield const SttStateChanged(SttListenState.preparing);
    // Per-request config: pin the language hint from this session's localeId.
    // `auto` (Auto-detect in Call and Translate) replaces even the model's
    // saved language with the vendor's own request to detect it (none, or
    // Deepgram's `multi`); no localeId keeps the saved one, and with none saved
    // either the vendor is asked to detect it too, since Deepgram would
    // otherwise hear English (owner, 2026-11-09, CALL-32 line 6).
    final saved = _config.language ?? '';
    final cfg = _config.copyWith(
      language: localeId == 'auto'
          ? _adapter.autoDetectLanguage
          : (localeId != null && localeId.isNotEmpty)
          ? localeId
          : saved.isNotEmpty
          ? saved
          : _adapter.autoDetectLanguage,
    );

    final Stream<dynamic> pcm;
    try {
      pcm = src.start(sampleRate: 16000);
    } catch (e, s) {
      AppLog.error('stt', 'cloud STT: mic start failed', e, s);
      yield SttError('microphone unavailable: $e', permanent: true, cause: e);
      yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    // The adapter emits listening/partial/final/done; forward as-is.
    final events = StreamController<SttEvent>();
    final audio = StreamController<Uint8List>();
    final activity = VadChunker(
      onActivity: (speaking) {
        if (!events.isClosed) events.add(SttVoiceActivity(speaking));
      },
    );
    // A lost input (REG-311) ends the audio, not the recognition: the
    // adapter sees the end of its audio, as at a stop, so a batch adapter
    // uploads the chunk in progress and Deepgram's CloseStream brings the
    // words still on screen; the capture error follows the adapter's final
    // (REG-314 line 6).
    AudioSourceUnavailable? lost;
    var lostReported = false;
    void reportLost() {
      final error = lost;
      if (error == null || lostReported || events.isClosed) return;
      lostReported = true;
      events.add(
        SttError('Audio capture error: $error', permanent: true, cause: error),
      );
    }

    final sourceSub = pcm.cast<Uint8List>().listen(
      (data) {
        if (audio.isClosed) return;
        activity.observe(data);
        audio.add(data);
      },
      onError: (Object error, StackTrace stack) {
        if (audio.isClosed) return;
        if (error is AudioSourceUnavailable) {
          lost = error;
          unawaited(audio.close());
          return;
        }
        audio.addError(error, stack);
      },
      onDone: audio.close,
    );
    StreamSubscription<SttEvent>? recognition;
    var finalized = false;
    try {
      recognition = _adapter
          .transcribe(audio.stream, cfg, cancel: cancel)
          .listen(
            (event) {
              if (events.isClosed) return;
              if (event is SttFinal) finalized = true;
              if (lost != null && !lostReported) {
                switch (event) {
                  // The adapter's own error ends the take.
                  case SttFinal(terminalErrorFollows: true):
                  case SttError(permanent: true):
                    lostReported = true;
                  // What was heard, then the capture error.
                  case SttFinal():
                    events.add(
                      SttFinal(
                        event.text,
                        tokens: event.tokens,
                        pcm16k: event.pcm16k,
                        terminalErrorFollows: true,
                      ),
                    );
                    reportLost();
                    return;
                  case SttStateChanged(state: SttListenState.done):
                    reportLost();
                  default:
                    break;
                }
              }
              events.add(event);
            },
            onError: (Object error, StackTrace stack) {
              if (events.isClosed) return;
              AppLog.error('stt', 'cloud STT setup failed', error, stack);
              events.add(
                SttError(
                  'Cloud STT failed: $error',
                  permanent: true,
                  cause: error,
                ),
              );
              if (!finalized) events.add(const SttFinal(''));
              events.add(const SttStateChanged(SttListenState.done));
              unawaited(events.close());
            },
            onDone: () {
              if (!cancel.isCancelled) reportLost();
              unawaited(events.close());
            },
          );
      yield* events.stream;
    } catch (error, stack) {
      AppLog.error('stt', 'cloud STT setup failed', error, stack);
      yield SttError('Cloud STT failed: $error', permanent: true, cause: error);
      if (!finalized) yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
    } finally {
      cancel.cancel();
      await sourceSub.cancel();
      await recognition?.cancel();
      unawaited(audio.close());
      unawaited(events.close());
    }
  }

  @override
  Future<void> stop() async {
    // Close the mic stream → batch adapter finalizes; streaming adapter sends
    // its close control frame. Do NOT cancel (that would drop the transcript).
    await _audioSource?.stop();
  }

  @override
  Future<void> cancel() async {
    _cancel?.cancel();
    await _audioSource?.stop();
  }

  @override
  void setLanguage(String language) {
    // Batch: language is per-request (set at listen() from localeId). No-op for
    // an in-flight utterance; streaming adapters may override upstream.
  }
}
