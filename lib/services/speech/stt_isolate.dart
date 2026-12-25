import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../../domain/speech/speech.dart' show SttToken;
import 'dictation_join.dart';
import 'speech_worker.dart';

/// A dedicated, long-lived isolate that OWNS an offline sherpa recognizer for
/// its entire lifetime and does ALL decoding off the UI thread.
///
/// Why: the offline recognizer's FFI handle is not portable across isolates, so
/// we never move it — it's created inside this isolate and only PCM bytes (in)
/// and result strings (out) cross the port. This fixes the app-hang caused by
/// the old design, which ran a synchronous full-buffer native decode on the
/// MAIN isolate roughly once a second (cost grew with the buffer; catastrophic
/// for the autoregressive Qwen3 model).
///
/// Partials: with a Silero VAD model ([SttIsolateConfig.vadModel], the normal
/// path) the worker decodes each completed phrase and emits it as
/// [SttIsoPartial], for both families. Without one, a fast
/// non-autoregressive model (SenseVoice) re-decodes the growing buffer about
/// once a second (off-thread, so no jank); a slow autoregressive model
/// (Qwen3) gets no partials ([emitPartials]=false), only the final decode at
/// [finish].
class SttIsolateClient {
  SttIsolateClient({
    required this.config,
    required this.emitPartials,
    @visibleForTesting this.spawnWorker,
  });

  final SttIsolateConfig config;
  final bool emitPartials;

  /// Starts a test's worker isolate in place of the native recognizer's,
  /// given the port it answers on and the ports its exit and its uncaught
  /// errors go to.
  final Future<Isolate> Function(
    SendPort toMain,
    SendPort onExit,
    SendPort onError,
  )?
  spawnWorker;

  /// What a worker sends once its recognizer is loaded, for a test's worker.
  @visibleForTesting
  static const Object loadedForTesting = _Ready(true);

  /// The session [command] asks the worker to finish, or null for any other
  /// command, for a test's worker.
  @visibleForTesting
  static int? finishedSessionForTesting(Object? command) =>
      command is _Finish ? command.sessionId : null;

  late final _worker = SpeechWorker(_onWorkerMessage);
  SendPort? get _toWorker => _worker.port;
  final Completer<bool> _ready = Completer<bool>();
  bool _spawning = false;
  bool _disposed = false;

  final _events = StreamController<SttIsoEvent>.broadcast();

  /// Whether the recognizer is loaded and ready to accept audio.
  bool get isReady => _readyOk;
  bool _readyOk = false;

  /// Whether the worker's isolate has exited. Its client can never decode
  /// again, whatever load it finished before, so its owner drops it and
  /// starts a new one (UNC-44).
  bool get exited => _exited;
  bool _exited = false;

  /// Partial/final/error events from the worker.
  Stream<SttIsoEvent> get events => _events.stream;

  /// Asks the worker to re-decode [pcm] (16-bit LE mono 16 kHz) as one
  /// utterance, replying with [SttIsoRescored] carrying [requestId].
  ///
  /// Fire-and-forget: the caller keeps the streamed transcript unless and until
  /// a better one arrives. Returns whether the request was sent, so a caller
  /// waiting for the answer knows when none will come.
  bool rescore(Uint8List pcm, int requestId) {
    final port = _toWorker;
    if (port == null || !_readyOk) return false;
    port.send(_Rescore(TransferableTypedData.fromList([pcm]), requestId));
    return true;
  }

  /// Spawns the worker and loads the recognizer inside it. Completes with true
  /// once the model is resident, false on load failure.
  Future<bool> start() async {
    if (_disposed || _exited) return false;
    if (_ready.isCompleted) return _ready.future;
    if (_spawning) return _ready.future;
    _spawning = true;

    try {
      await _worker.start(
        (port) =>
            spawnWorker?.call(port, _worker.exitPort, _worker.errorPort) ??
            Isolate.spawn(
              _sttIsolateEntry,
              _Init(port, config, emitPartials),
              debugName: 'sherpa-stt',
              errorsAreFatal: false,
              onExit: _worker.exitPort,
              onError: _worker.errorPort,
            ),
      );
    } catch (e) {
      if (!_ready.isCompleted) _ready.complete(false);
    }
    return _ready.future;
  }

  void _onWorkerMessage(dynamic message) {
    if (message is SpeechWorkerFailure) {
      if (message is SpeechWorkerExited) _exited = true;
      _readyOk = false;
      if (!_ready.isCompleted) _ready.complete(false);
      if (!_events.isClosed) {
        _events.add(SttIsoError(message.message));
      }
      return;
    }
    if (message is _Ready) {
      _readyOk = message.ok;
      if (!_ready.isCompleted) _ready.complete(message.ok);
      return;
    }
    if (message is SttIsoEvent) {
      if (!_events.isClosed) _events.add(message);
    }
  }

  /// Sends a PCM chunk (16-bit LE mono @ 16k) to the worker for buffering.
  void sendPcm(Uint8List bytes, int sessionId) {
    _toWorker?.send(_Pcm(TransferableTypedData.fromList([bytes]), sessionId));
  }

  /// Updates the language pin for subsequent decodes ('' = auto-detect). Lets a
  /// cached/warm worker switch language without a reload: Qwen3 reads it per
  /// decode stream, and the worker replaces SenseVoice's in its recognizer's
  /// config ([sttRecognizerConfigForLanguage]).
  void setLanguage(String language) => _toWorker?.send(_SetLanguage(language));

  /// Asks the worker to run the final decode and emit [SttIsoFinal].
  void finish(int sessionId) => _toWorker?.send(_Finish(sessionId));

  void beginSession(int sessionId) => _toWorker?.send(_Begin(sessionId));
  void reset(int sessionId) => _toWorker?.send(_Reset(sessionId));

  /// Tears the worker down, freeing the recognizer inside it.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _readyOk = false;
    if (!_ready.isCompleted) _ready.complete(false);
    await _worker.dispose();
    if (!_events.isClosed) await _events.close();
  }
}

/// Immutable model paths/params to build the recognizer inside the worker.
class SttIsolateConfig {
  const SttIsolateConfig({
    required this.isQwen3,
    this.senseVoiceModel = '',
    this.tokens = '',
    this.convFrontend = '',
    this.encoder = '',
    this.decoder = '',
    this.tokenizer = '',
    this.vadModel = '',
    this.language = '',
    this.numThreads = 2,
    this.provider = 'cpu',
  });

  final bool isQwen3;
  // SenseVoice:
  final String senseVoiceModel;
  final String tokens;
  // Qwen3:
  final String convFrontend;
  final String encoder;
  final String decoder;
  final String tokenizer;

  /// Silero VAD model path. When set, live phrase-by-phrase partials are driven
  /// by VAD segmentation (decode each completed utterance chunk — bounded, no
  /// growing re-decode) for BOTH model families. Empty disables VAD partials.
  final String vadModel;

  /// Optional language pin. Empty = auto-detect. SenseVoice reads it only
  /// from its model config (en/zh/yue/ja/ko), which a later pin replaces in
  /// place; Qwen3 reads it per decode stream via setOption('language', …), in
  /// its own value format (see langOptionValue), and also takes
  /// es/fr/de/hi/it/pt, so a pin outside SenseVoice's five is routed to Qwen3
  /// (`supportsSenseVoiceLanguage`).
  final String language;

  final int numThreads;
  final String provider;
}

// ------------------------------- messages ---------------------------------

class _Init {
  const _Init(this.sendPort, this.config, this.emitPartials);
  final SendPort sendPort;
  final SttIsolateConfig config;
  final bool emitPartials;
}

class _Ready {
  const _Ready(this.ok);
  final bool ok;
}

class _Pcm {
  const _Pcm(this.data, this.sessionId);
  final TransferableTypedData data;
  final int sessionId;
}

class _Finish {
  const _Finish(this.sessionId);
  final int sessionId;
}

class _Begin {
  const _Begin(this.sessionId);
  final int sessionId;
}

class _Reset {
  const _Reset(this.sessionId);
  final int sessionId;
}

/// Re-decode a COMPLETE utterance in one pass.
///
/// Streaming decodes phrase-by-phrase as silence arrives, which is what makes
/// the transcript appear live — but each phrase is decoded without the context
/// of the ones around it. Handing the recognizer the whole utterance at once
/// lets it use that context, and in Call the user cannot correct the result by
/// hand, so the accuracy is worth one extra pass.
///
/// The SAME loaded recognizer serves both, so this costs no extra memory and
/// no second model.
class _Rescore {
  const _Rescore(this.data, this.requestId);
  final TransferableTypedData data;
  final int requestId;
}

class _SetLanguage {
  const _SetLanguage(this.language);
  final String language;
}

/// Events the worker emits to the main isolate.
sealed class SttIsoEvent {
  const SttIsoEvent({this.sessionId});
  final int? sessionId;
}

class SttIsoPartial extends SttIsoEvent {
  const SttIsoPartial(this.text, {required super.sessionId});
  final String text;
}

class SttIsoFinal extends SttIsoEvent {
  const SttIsoFinal(
    this.text, {
    this.tokens = const [],
    required super.sessionId,
  });
  final String text;

  /// Per-token timestamps for the whole utterance (VAD phrases concatenated
  /// with absolute sample offsets relative to this utterance). Empty if unavailable.
  final List<SttToken> tokens;
}

/// The result of a [_Rescore]: a better transcript for an utterance already
/// shown on screen. [requestId] ties it to the turn that asked, so a late reply
/// cannot overwrite a newer turn.
class SttIsoRescored extends SttIsoEvent {
  const SttIsoRescored(this.text, this.requestId);
  final String text;
  final int requestId;
}

/// Whether the VAD currently hears speech.
///
/// Emitted on every change, so the caller can tell "the user is mid-sentence"
/// from "the user has stopped". A text partial cannot answer that: it only
/// arrives when a phrase has already been decoded, so a speaker who pauses
/// between words — or whose words are still being decoded — looks idle.
class SttIsoActivity extends SttIsoEvent {
  const SttIsoActivity(this.speaking, {required super.sessionId});
  final bool speaking;
}

class SttIsoError extends SttIsoEvent {
  const SttIsoError(this.message, {super.sessionId});
  final String message;
}

/// Diagnostic timing (phrase duration + decode ms), logged on the main side.
class SttIsoDebug extends SttIsoEvent {
  const SttIsoDebug(this.message);
  final String message;
}

// ------------------------------- worker -----------------------------------

void _sttIsolateEntry(_Init init) {
  sherpa_onnx.initBindings();
  final toMain = init.sendPort;
  final commands = ReceivePort();
  toMain.send(commands.sendPort);

  sherpa_onnx.OfflineRecognizer? rec;
  sherpa_onnx.VoiceActivityDetector? vad;
  final useVad = init.config.vadModel.isNotEmpty;
  try {
    rec = _build(init.config);
    if (useVad) {
      vad = sherpa_onnx.VoiceActivityDetector(
        config: sherpa_onnx.VadModelConfig(
          sileroVad: sherpa_onnx.SileroVadModelConfig(
            model: init.config.vadModel,
            // Lower than the 0.5 default so quiet/soft speech isn't dropped as
            // silence. 0.3 catches low-voice dictation; slight cost is more
            // sensitivity to background noise (acceptable for push-to-talk).
            threshold: 0.3,
            // Commit a phrase after ~0.35s of silence — snappy but avoids
            // chopping mid-word.
            minSilenceDuration: 0.35,
            // Keep short quiet words (>=150ms) instead of the 0.25s default.
            minSpeechDuration: 0.15,
          ),
          numThreads: 1,
          sampleRate: 16000,
          debug: false,
        ),
        bufferSizeInSeconds: 30,
      );
    }
    toMain.send(const _Ready(true));
  } catch (e) {
    toMain.send(_Ready(false));
    toMain.send(SttIsoError('Failed to load model: $e'));
    rec?.free();
    vad?.free();
    commands.listen((message) {
      if (message is SpeechWorkerShutdown) {
        message.reply.send(true);
        commands.close();
      }
    });
    return;
  }

  // Full-buffer fallback (no VAD): grows; used only when VAD is unavailable.
  final samples = <double>[];
  var lastPartialLen = 0;
  var lastPartialAt = DateTime.now();
  var decoding = false;
  // Last VAD verdict, so activity is reported on CHANGE rather than per chunk.
  var lastSpeaking = false;

  // VAD path: text of already-committed (silence-delimited) phrases, plus the
  // per-chunk decode. Committed text accumulates; each new chunk appends.
  var committed = '';
  // VAD segment starts include silence; reset the detector per utterance so
  // those absolute sample positions share the captured audio's origin.
  final committedTokens = <SttToken>[];
  int? sessionId;

  void resetUtterance() {
    samples.clear();
    lastPartialLen = 0;
    lastPartialAt = DateTime.now();
    lastSpeaking = false;
    committed = '';
    committedTokens.clear();
    vad?.reset();
  }

  var lang = init.config.language;
  final isQwen3 = init.config.isQwen3;

  /// The stream `language` option value for the loaded model family. SenseVoice
  /// wants the ISO code ("en"/"zh"); Qwen3-ASR wants the full English NAME
  /// ("English"/"Chinese") — it injects `language <value>` into its chat prompt,
  /// so an ISO code like "en" is not recognized and the pin is silently ignored
  /// (→ auto-detect). Map accordingly.
  String? langOptionValue() {
    if (lang.isEmpty) return null; // auto-detect
    if (!isQwen3) return lang; // SenseVoice: ISO code as-is
    return switch (lang) {
      'en' => 'English',
      'zh' => 'Chinese',
      'es' => 'Spanish',
      'fr' => 'French',
      'de' => 'German',
      'hi' => 'Hindi',
      'it' => 'Italian',
      'ja' => 'Japanese',
      'ko' => 'Korean',
      'pt' => 'Portuguese',
      'yue' => 'Cantonese',
      _ => lang,
    };
  }

  /// Decodes [s] and returns the sherpa result (text + tokens + timestamps).
  sherpa_onnx.OfflineRecognizerResult decodeResult(Float32List s) {
    final r = rec!;
    final stream = r.createStream();
    // Pin the recognition language when set (empty = auto-detect). Qwen3
    // reads the stream option, in its own value format (see langOptionValue);
    // SenseVoice ignores it and takes the language from its config (see
    // _SetLanguage below), so the option is harmless there.
    final value = langOptionValue();
    if (value != null) stream.setOption(key: 'language', value: value);
    stream.acceptWaveform(samples: s, sampleRate: 16000);
    r.decode(stream);
    final res = r.getResult(stream);
    stream.free();
    return res;
  }

  /// Strips Qwen3-ASR chat-scaffold leakage from a decoded transcript.
  ///
  /// Qwen3-ASR is an LLM: sherpa injects a `language <Lang><asr_text>` scaffold
  /// and the model is meant to emit only the transcript after `<asr_text>`. Its
  /// native cleanup only fires when `<asr_text>` lands in the first ~16 tokens,
  /// so when the model emits real text first (or repeats the scaffold), markers
  /// like `language English<asr_text>` and stray chat tokens leak through. This
  /// is a Dart-side safety net: drop everything up to and including the LAST
  /// `<asr_text>`, then remove any residual scaffold/chat tokens. No-op for
  /// non-Qwen3 models.
  String cleanText(String text) {
    if (!isQwen3 || text.isEmpty) return text;
    var t = text;
    // Everything up to and including the final `language <Lang><asr_text>`
    // scaffold is prompt echo; keep only what the model generated after it.
    final scaffold = RegExp(
      r'.*language\s+\w+\s*<asr_text>',
      caseSensitive: false,
      dotAll: true,
    );
    t = t.replaceFirst(scaffold, '');
    // Any residual bare tags / chat-template tokens that slipped through.
    t = t.replaceAll(RegExp(r'<asr_text>'), '');
    t = t.replaceAll(
      RegExp(
        r'<\|im_start\|>|<\|im_end\|>|<\|audio_(start|end)\|>|<\|endoftext\|>',
      ),
      '',
    );
    return t.trim();
  }

  /// Builds [SttToken]s from a sherpa result, shifting each timestamp by
  /// [offset] seconds. Guards against a tokens/timestamps length mismatch.
  List<SttToken> stampsFrom(
    sherpa_onnx.OfflineRecognizerResult res,
    double offset,
  ) {
    final toks = res.tokens;
    final ts = res.timestamps;
    final out = <SttToken>[];
    final n = toks.length < ts.length ? toks.length : ts.length;
    for (var i = 0; i < n; i++) {
      out.add(SttToken(toks[i], ts[i] + offset));
    }
    return out;
  }

  // Drain any VAD-completed phrases: decode each, append to committed, emit a
  // running partial. Bounded work per chunk (no growing re-decode → no hang).
  void drainVad() {
    final v = vad;
    if (v == null) return;
    while (!v.isEmpty()) {
      final seg = v.front();
      v.pop();
      try {
        final sw = Stopwatch()..start();
        final res = decodeResult(Float32List.fromList(seg.samples));
        sw.stop();
        // Debug timing: phrase duration + decode ms, so we can compare models.
        final phraseDur = seg.samples.length / 16000;
        toMain.send(
          SttIsoDebug(
            'phrase ${phraseDur.toStringAsFixed(1)}s '
            'decode=${sw.elapsedMilliseconds}ms',
          ),
        );
        final phrase = cleanText(res.text).trim();
        if (phrase.isNotEmpty) {
          committed = sttCommitPhrase(committed, phrase);
          committedTokens.addAll(stampsFrom(res, sttSegmentOffset(seg.start)));
          toMain.send(SttIsoPartial(committed, sessionId: sessionId));
        }
      } catch (_) {
        /* skip a bad chunk */
      }
    }
  }

  ({String text, List<SttToken> tokens})? decodeOnceFullBuffer() {
    final r = rec;
    if (r == null || samples.isEmpty) {
      return (text: '', tokens: const <SttToken>[]);
    }
    final res = decodeResult(Float32List.fromList(samples));
    return (text: cleanText(res.text), tokens: stampsFrom(res, 0));
  }

  commands.listen((message) {
    if (message is _Begin) {
      resetUtterance();
      sessionId = message.sessionId;
      return;
    }
    if (message is _Reset) {
      if (message.sessionId == sessionId) {
        resetUtterance();
        sessionId = null;
      }
      return;
    }
    if (message is _SetLanguage) {
      if (message.language == lang) return;
      lang = message.language;
      // SenseVoice reads its language only from the recognizer's config,
      // never from the stream option: replace it in place, or the rest of
      // the session decodes in the old language (SPEECH-47).
      final switched = sttRecognizerConfigForLanguage(init.config, lang);
      if (switched != null) {
        try {
          rec?.setConfig(switched);
        } catch (e) {
          toMain.send(SttIsoDebug('language switch failed: $e'));
        }
      }
      return;
    }
    if (message is _Rescore) {
      // One-shot decode of a whole utterance. Deliberately does NOT touch the
      // streaming state: the live path may already be listening to the next
      // turn, and disturbing its stream would drop audio.
      try {
        final samples = _pcmToFloat32(message.data.materialize().asUint8List());
        if (samples.isNotEmpty && rec != null) {
          final res = decodeResult(samples);
          final text = cleanText(res.text).trim();
          if (text.isNotEmpty) {
            toMain.send(SttIsoRescored(text, message.requestId));
          }
        }
      } catch (e) {
        // A failed rescore leaves the streaming transcript in place, which is
        // the honest fallback — never an error the user has to dismiss.
        toMain.send(SttIsoDebug('rescore failed: $e'));
      }
      return;
    }
    if (message is _Pcm) {
      if (message.sessionId != sessionId) return;
      final bytes = message.data.materialize().asUint8List();
      if (useVad) {
        // Feed VAD; decode only completed (silence-delimited) phrases.
        vad!.acceptWaveform(_pcmToFloat32(bytes));
        // Report speech starting/stopping as the VAD sees it. This is the only
        // live signal that the user is still talking; text partials lag behind
        // a decode and go quiet during a pause.
        final speaking = vad!.isDetected();
        if (speaking != lastSpeaking) {
          lastSpeaking = speaking;
          toMain.send(SttIsoActivity(speaking, sessionId: sessionId));
        }
        drainVad();
      } else {
        // Fallback: fast-model periodic full-buffer partial (off-thread).
        _appendPcm(bytes, samples);
        if (init.emitPartials &&
            !decoding &&
            samples.length > lastPartialLen &&
            DateTime.now().difference(lastPartialAt).inMilliseconds >= 900) {
          decoding = true;
          lastPartialLen = samples.length;
          lastPartialAt = DateTime.now();
          try {
            final res = decodeOnceFullBuffer();
            if (res != null && res.text.isNotEmpty) {
              toMain.send(SttIsoPartial(res.text, sessionId: sessionId));
            }
          } catch (_) {
            /* ignore */
          } finally {
            decoding = false;
          }
        }
      }
      return;
    }
    if (message is _Finish) {
      if (message.sessionId != sessionId) return;
      try {
        if (useVad) {
          // Flush the VAD tail (audio after the last silence) and decode it.
          vad!.flush();
          drainVad();
          toMain.send(
            SttIsoFinal(
              committed,
              tokens: List.of(committedTokens),
              sessionId: sessionId,
            ),
          );
        } else {
          final res = decodeOnceFullBuffer();
          toMain.send(
            SttIsoFinal(
              res?.text ?? '',
              tokens: res?.tokens ?? const <SttToken>[],
              sessionId: sessionId,
            ),
          );
        }
      } catch (e) {
        toMain.send(SttIsoError('decode failed: $e', sessionId: sessionId));
      }
      // Reset for a possible next utterance on the same worker.
      resetUtterance();
      sessionId = null;
      return;
    }
    if (message is SpeechWorkerShutdown) {
      rec?.free();
      rec = null;
      vad?.free();
      vad = null;
      message.reply.send(true);
      commands.close();
      return;
    }
  });
}

/// The VAD is reset at each session start, making sample zero the PCM origin.
double sttSegmentOffset(int startSample) => startSample / 16000;

/// The utterance's [committed] phrases with the VAD's next [phrase] appended,
/// joined as dictation joins text ([dictationSeparator]): a space between
/// words of scripts written with spaces, none next to Chinese or Japanese.
String sttCommitPhrase(String committed, String phrase) =>
    committed + dictationSeparator(committed, phrase) + phrase;

sherpa_onnx.OfflineRecognizer _build(SttIsolateConfig c) =>
    sherpa_onnx.OfflineRecognizer(_recognizerConfig(c, c.language));

/// The config that switches [c]'s recognizer to [language] in place
/// (`OfflineRecognizer.setConfig`), the one it was built with but for the
/// language; null for Qwen3, which reads the language per decode stream.
/// SenseVoice reads it only from this config (sherpa-onnx 2.0.3's
/// offline-recognizer-sense-voice-impl.h), so a stream option alone left it
/// decoding in the language it was built with.
@visibleForTesting
sherpa_onnx.OfflineRecognizerConfig? sttRecognizerConfigForLanguage(
  SttIsolateConfig c,
  String language,
) => c.isQwen3 ? null : _recognizerConfig(c, language);

sherpa_onnx.OfflineRecognizerConfig _recognizerConfig(
  SttIsolateConfig c,
  String language,
) {
  final sherpa_onnx.OfflineModelConfig model;
  if (c.isQwen3) {
    model = sherpa_onnx.OfflineModelConfig(
      qwen3Asr: sherpa_onnx.OfflineQwen3AsrModelConfig(
        convFrontend: c.convFrontend,
        encoder: c.encoder,
        decoder: c.decoder,
        tokenizer: c.tokenizer,
        maxTotalLen: 2048,
        maxNewTokens: 512,
      ),
      tokens: '',
      numThreads: c.numThreads,
      provider: c.provider,
      debug: false,
    );
  } else {
    model = sherpa_onnx.OfflineModelConfig(
      senseVoice: sherpa_onnx.OfflineSenseVoiceModelConfig(
        model: c.senseVoiceModel,
        // SenseVoice's language lives here, not in the stream option. Empty =
        // auto-detect, which lets the multilingual model wander to Japanese;
        // a pin keeps en/zh from the start.
        language: language,
        useInverseTextNormalization: true,
      ),
      tokens: c.tokens,
      numThreads: c.numThreads,
      modelType: 'sense_voice',
      provider: c.provider,
      debug: false,
    );
  }
  return sherpa_onnx.OfflineRecognizerConfig(model: model);
}

/// Appends 16-bit LE PCM [bytes] to [out] as normalized Float32 samples.
void _appendPcm(Uint8List bytes, List<double> out) {
  final bd = ByteData.sublistView(bytes);
  final n = bytes.length ~/ 2;
  for (var i = 0; i < n; i++) {
    out.add(bd.getInt16(i * 2, Endian.little) / 32768.0);
  }
}

/// Converts 16-bit LE PCM [bytes] to a normalized Float32List.
Float32List _pcmToFloat32(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  final n = bytes.length ~/ 2;
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}
