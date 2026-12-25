import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../../core/log.dart';
import '../../domain/speech/speech.dart';
import 'audio_source.dart';
import 'sherpa_init.dart';
import 'stt_backend.dart';
import 'stt_isolate.dart';

/// The recognizer family a [SherpaOnnxStt] instance drives, deciding whether it
/// uses the offline (batch) or online (streaming) sherpa API.
enum SherpaSttFamily {
  /// SenseVoice — an OFFLINE (non-streaming) model, decoded in
  /// [SttIsolateClient]'s isolate. With the Silero VAD (the normal path) each
  /// completed phrase is decoded and emitted as an [SttPartial], and [stop]
  /// decodes the tail after the last pause and emits the phrases joined as
  /// the [SttFinal]. Without it, the isolate accumulates the whole utterance,
  /// re-decodes the growing buffer about once a second for partials, and
  /// decodes it once at [stop] for the [SttFinal].
  senseVoice,

  /// Zipformer transducer — an ONLINE (streaming) model. Each PCM chunk is fed
  /// to a persistent stream and decoded incrementally, emitting [SttPartial]s
  /// as they change and a final [SttFinal] at [stop].
  zipformer,

  /// Qwen3-ASR — an OFFLINE (non-streaming) LLM-based model. Higher accuracy
  /// than SenseVoice (esp. en+zh code-switching / punctuation) at the cost of
  /// slower autoregressive decode. Files: `conv_frontend.onnx`,
  /// `encoder.int8.onnx`, `decoder.int8.onnx`, and a `tokenizer/` dir. Same
  /// VAD phrase partials and joined final as SenseVoice; without the VAD it
  /// accumulates and decodes once at [stop], with no partials, since
  /// re-decoding the buffer would be too slow.
  qwen3,
}

/// On-device speech-to-text backed by the `sherpa_onnx` package. Consumes raw
/// 16 kHz mono PCM from the injected [AudioSource] (it does NOT own the mic:
/// [capturesOwnAudio] is false) and turns sherpa's synchronous decode API into
/// the streaming [SttEvent] contract.
///
/// Two model families are supported ([SherpaSttFamily]); the constructor picks
/// which sherpa API to build. Model files are located under [modelDir]:
///   * SenseVoice: `model.int8.onnx` (or `model.onnx`) + `tokens.txt`.
///   * Zipformer:  `encoder*.onnx` + `decoder*.onnx` + `joiner*.onnx`
///     + `tokens.txt`.
///
/// ISOLATE TRADEOFF: sherpa's FFI handles (recognizer + stream pointers) are
/// not portable across isolates. SenseVoice and Qwen3 therefore decode inside
/// [SttIsolateClient]'s isolate, which builds its own recognizer, so only PCM
/// and text cross the port. Zipformer, which no catalog model uses, still
/// decodes on the main isolate: its recognizer is built lazily inside an
/// async gap so model LOAD never blocks the first frame, and each chunk is
/// decoded with `await`-yielded microtask gaps rather than one blocking pass.
class SherpaOnnxStt implements SttBackend {
  SherpaOnnxStt({
    required this.modelDir,
    required this.family,
    this.numThreads = 2,
    this.provider = 'cpu',
    this.createClient,
  });

  /// Absolute path to the extracted model directory, resolved by
  /// [SpeechBackendResolver] from [SpeechModelManager.installedDirFor]; this
  /// backend just reads files out of it.
  final String modelDir;

  /// Which sherpa recognizer family / API to use.
  final SherpaSttFamily family;

  /// Threads for the native ONNX runtime (2 is a good phone/desktop default).
  final int numThreads;

  /// onnxruntime execution provider ('cpu' | 'coreml' | 'nnapi' | ...).
  final String provider;

  /// Worker construction seam; defaults to the native off-thread recognizer.
  final SttIsolateClient Function(SttIsolateConfig config, bool emitPartials)?
  createClient;

  sherpa_onnx.OnlineRecognizer? _online;

  /// Offline decode runs in a dedicated isolate (owns its recognizer) so it
  /// never blocks the UI thread. Null when no offline session is active.
  SttIsolateClient? _sttClient;
  StreamSubscription<SttIsoEvent>? _sttEventsSub;
  StreamSubscription<SttIsoEvent>? _rescoreEventsSub;
  SttIsolateClient? _rescoreClient;
  int _sessionId = 0;

  /// The language pin resolved for the current session ('' = auto-detect).
  String _sessionLanguage = '';

  /// The language [_sttClient]'s worker decodes in: its config's, then the
  /// last pin sent to it, which it applies in place.
  String? _clientLanguage;

  /// Maps a stored dictation-locale preference to a sherpa language code.
  /// null / 'auto' / unknown → '' (auto-detect, no pin). Accepts either bare
  /// sherpa codes ('en','zh','ja','ko','yue') or BCP-47-ish ('en-US','zh-CN').
  static String _toSherpaLanguage(String? localeId) {
    if (localeId == null) return '';
    final id = localeId.trim().toLowerCase();
    if (id.isEmpty || id == 'auto') return '';
    if (id.startsWith('yue') || id.contains('hk')) return 'yue';
    if (id.startsWith('zh')) return 'zh';
    if (id.startsWith('en')) return 'en';
    if (id.startsWith('es')) return 'es';
    if (id.startsWith('fr')) return 'fr';
    if (id.startsWith('de')) return 'de';
    if (id.startsWith('hi')) return 'hi';
    if (id.startsWith('it')) return 'it';
    if (id.startsWith('ja')) return 'ja';
    if (id.startsWith('ko')) return 'ko';
    if (id.startsWith('pt')) return 'pt';
    return ''; // unknown → auto-detect
  }

  /// Short label for timing logs.
  String get _familyLabel => switch (family) {
    SherpaSttFamily.qwen3 => 'qwen3',
    SherpaSttFamily.senseVoice => 'sensevoice',
    SherpaSttFamily.zipformer => 'zipformer',
  };

  StreamController<SttEvent>? _controller;
  StreamSubscription<Uint8List>? _pcmSub;
  AudioSource? _audioSource;

  /// Accumulates raw PCM bytes for the current utterance so [SttFinal] can carry
  /// them for save/replay (pronunciation review). Bounded to ~30s to cap memory.
  final BytesBuilder _captureBuf = BytesBuilder(copy: false);
  static const _maxCaptureBytes = 30 * 16000 * 2; // ~30s of 16kHz 16-bit mono
  bool _captureOverflow = false;

  @override
  String get id => 'sherpa';

  @override
  String get label => 'On-device (sherpa-onnx)';

  /// sherpa consumes injected PCM — it never touches the mic itself.
  @override
  bool get capturesOwnAudio => false;

  /// The mic permission belongs to the [AudioSource]/facade, not this backend.
  @override
  bool get managesOwnPermission => false;

  @override
  Future<bool> isSupported() async {
    // Supported when the model directory holds the files the chosen family
    // needs. Native library availability is validated when the recognizer is
    // built (construction throws if the bindings/libs are missing).
    try {
      final dir = Directory(modelDir);
      if (!await dir.exists()) return false;
      switch (family) {
        case SherpaSttFamily.senseVoice:
          return await _findModelFile() != null && await _tokensPath() != null;
        case SherpaSttFamily.qwen3:
          return await _qwen3Files() != null;
        case SherpaSttFamily.zipformer:
          final t = await _transducerFiles();
          return t != null && await _tokensPath() != null;
      }
    } catch (e, s) {
      AppLog.error('stt', 'sherpa isSupported failed', e, s);
      return false;
    }
  }

  /// Permission is not this backend's concern (the facade gates the mic via its
  /// AudioSource). Report false so the facade always runs
  /// its own gate rather than trusting us.
  @override
  Future<bool> hasPermission() async => false;

  @override
  Future<bool> requestPermission() async => false;

  /// sherpa STT models are single-language; the facade tracks the human label,
  /// so there are no selectable locales here.
  @override
  Future<List<SttLocale>> locales() async => const [];

  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    // One active session at a time — tear down any prior one defensively.
    _controller?.close();
    final teardown = _teardownCapture();
    final sessionId = ++_sessionId;
    // Resolve the language pin for this session ('' = auto-detect).
    _sessionLanguage = _toSherpaLanguage(localeId);
    final controller = StreamController<SttEvent>();
    _controller = controller;
    // Fresh audio capture for this utterance (save/replay).
    _captureBuf.clear();
    _captureOverflow = false;

    controller.onCancel = () {
      if (sessionId != _sessionId) return Future<void>.value();
      if (identical(_controller, controller)) _controller = null;
      final teardown = _teardownCapture();
      ++_sessionId;
      return teardown;
    };

    if (audioSource == null) {
      // sherpa cannot capture audio itself; without a source there is nothing
      // to transcribe.
      controller.add(
        const SttError(
          'No audio source provided to sherpa STT',
          permanent: true,
        ),
      );
      controller.close();
      return controller.stream;
    }
    _audioSource = audioSource;

    switch (family) {
      case SherpaSttFamily.senseVoice:
      case SherpaSttFamily.qwen3:
        // Both are offline (batch) models: decode in a dedicated isolate.
        _runOffline(controller, audioSource, sessionId, teardown);
      case SherpaSttFamily.zipformer:
        unawaited(
          teardown.then((_) {
            if (sessionId == _sessionId && !controller.isClosed) {
              return _runZipformer(controller, audioSource);
            }
          }),
        );
    }

    return controller.stream;
  }

  // ----------------------------- Offline (batch: SenseVoice / Qwen3) ------

  /// Runs an offline model via a dedicated [SttIsolateClient] so ALL decoding
  /// happens off the UI thread (fixes the app-hang from the old main-isolate
  /// decode). Both SenseVoice and Qwen3 emit phrase-by-phrase live partials
  /// when VAD is available, followed by the final result.
  Future<void> _runOffline(
    StreamController<SttEvent> controller,
    AudioSource source,
    int sessionId,
    Future<void> teardown,
  ) async {
    try {
      await teardown;
      if (sessionId != _sessionId || controller.isClosed) return;
      // Capture has already started in SpeechService; readiness is distinct
      // from capture, so keep the warming cue until the model is loaded.
      controller.add(const SttStateChanged(SttListenState.preparing));

      final config = await _buildIsolateConfig();
      if (controller.isClosed || sessionId != _sessionId) return;
      if (config == null) {
        controller.add(
          const SttError('Failed to locate STT model files', permanent: true),
        );
        await controller.close();
        return;
      }

      // VAD (when available) drives phrase partials for BOTH families. Only the
      // non-VAD fallback uses the family gate (fast SenseVoice re-decode only).
      final emitPartials =
          config.vadModel.isNotEmpty || family != SherpaSttFamily.qwen3;
      // A worker that exited can never decode again, though its client still
      // holds the load it finished before (UNC-44): drop it, so this listen
      // loads a fresh one, warming up as a first listen does.
      if (_sttClient case final dead? when dead.exited) {
        _sttClient = null;
        unawaited(dead.dispose());
      }
      // Reuse a warm client if one is already loaded (warmUp / prior session);
      // else spawn one now. Caching avoids reloading the model on every tap.
      //
      // BUT if a warm SenseVoice client decodes a DIFFERENT language, discard
      // it: its isolate baked that language into the model config, and a stale
      // pin makes the multilingual model auto-detect (and sometimes emit
      // Japanese) for the new language. A fresh client spawns with the correct
      // language in its config. A language the menu chose mid-session was
      // applied in place, so the next dictation in it keeps the client
      // (SPEECH-47). Qwen3 reads the pin per decode stream, sent below, so its
      // client is kept for any language.
      if (_sttClient != null &&
          family != SherpaSttFamily.qwen3 &&
          _clientLanguage != _sessionLanguage) {
        final stale = _sttClient!;
        _sttClient = null;
        unawaited(stale.dispose());
      }
      final client = _sttClient ??= () {
        _clientLanguage = config.language;
        return createClient?.call(config, emitPartials) ??
            SttIsolateClient(config: config, emitPartials: emitPartials);
      }();
      if (!identical(_rescoreClient, client)) {
        await _rescoreEventsSub?.cancel();
        _rescoreClient = client;
        _rescoreEventsSub = client.events.listen((event) {
          if (event is SttIsoRescored && !_rescored.isClosed) {
            _rescored.add(SttRescored(event.text, event.requestId));
          }
        });
      }
      if (sessionId != _sessionId || controller.isClosed) return;
      await _sttEventsSub?.cancel();
      if (sessionId != _sessionId || controller.isClosed) return;

      // Set when the microphone stops sending: the user's stop, or a lost
      // input ([lost]).
      var micDone = false;
      // Whether any audio came, so a lost input has something to decode.
      var heard = false;
      // The input that went away mid-take (REG-311): the take's audio ends
      // there, and its error is reported after the final decode of what was
      // heard since the last pause (REG-314 line 6).
      AudioSourceUnavailable? lost;

      // Relay worker events → SttEvent stream (set up before we start capture so
      // no partial/final is missed).
      _sttEventsSub = client.events.listen((e) {
        if (controller.isClosed ||
            sessionId != _sessionId ||
            (e.sessionId != null && e.sessionId != sessionId)) {
          return;
        }
        switch (e) {
          case SttIsoPartial(:final text):
            if (text.isNotEmpty) controller.add(SttPartial(text));
          case SttIsoFinal(:final text, :final tokens):
            final pcm = (_captureBuf.length > 0 && !_captureOverflow)
                ? _captureBuf.toBytes()
                : null;
            final lostInput = lost;
            controller.add(
              SttFinal(
                text,
                tokens: tokens,
                pcm16k: pcm,
                terminalErrorFollows: lostInput != null,
              ),
            );
            if (lostInput != null) {
              controller.add(
                SttError(
                  'Audio capture error: $lostInput',
                  permanent: true,
                  cause: lostInput,
                ),
              );
            }
            controller.add(const SttStateChanged(SttListenState.done));
            controller.close();
            if (identical(_controller, controller)) _controller = null;
            _teardownCapture();
          case SttIsoRescored():
            // Onto the DEDICATED stream, not this listen controller: a rescore
            // is asked for at turn END, by which point the caller has already
            // dropped this subscription and the result would be discarded.
            break;
          case SttIsoActivity(:final speaking):
            controller.add(SttVoiceActivity(speaking));
          case SttIsoError(:final message) when client.exited:
            // The worker is gone, and the audio it held with it: no final is
            // coming, so the listen ends with its error rather than waiting
            // for a Stop (SPEECH-51 line 3). The next listen loads a fresh
            // worker (UNC-44).
            controller.add(SttError(message, permanent: true));
            controller.close();
            if (identical(_controller, controller)) _controller = null;
            unawaited(_teardownCapture());
          case SttIsoError(:final message):
            controller.add(SttError(message));
          case SttIsoDebug(:final message):
            AppLog.log('stt', '[$_familyLabel] $message');
        }
      });

      // SpeechService buffers during file resolution; hold subsequent PCM
      // during isolate loading, then replay every chunk in order.
      var isReady = client.isReady;
      if (isReady) client.beginSession(sessionId);
      final pending = <Uint8List>[];

      final warm = client.isReady;

      _audioSource = source;
      _pcmSub = source.start().listen(
        (bytes) {
          if (sessionId != _sessionId || controller.isClosed) return;
          heard = true;
          // Retain a copy for save/replay (bounded). Drop the whole capture if
          // it would exceed the cap rather than store a truncated clip.
          if (!_captureOverflow) {
            if (_captureBuf.length + bytes.length > _maxCaptureBytes) {
              _captureOverflow = true;
              _captureBuf.clear();
            } else {
              _captureBuf.add(bytes);
            }
          }
          if (isReady) {
            client.sendPcm(bytes, sessionId);
          } else {
            pending.add(bytes);
          }
        },
        onError: (Object e, StackTrace s) {
          AppLog.error('stt', 'sherpa PCM stream error', e, s);
          if (controller.isClosed) return;
          if (e is AudioSourceUnavailable) {
            if (micDone) return;
            if (heard) {
              // No audio comes after a lost input: finish as a stop does,
              // so the phrase in progress is decoded, and end the take with
              // the error after its final.
              lost = e;
              micDone = true;
              if (isReady) client.finish(sessionId);
              return;
            }
            // Nothing heard to decode: the take ends with the error now.
            controller.add(
              SttError('Audio capture error: $e', permanent: true, cause: e),
            );
            controller.close();
            if (identical(_controller, controller)) _controller = null;
            unawaited(_teardownCapture());
            return;
          }
          controller.add(SttError('Audio capture error: $e', cause: e));
        },
        onDone: () {
          if (micDone) return;
          micDone = true;
          // If ready, request the final decode now; otherwise the drain step
          // below (once ready) will request it after replaying the buffer.
          if (isReady) client.finish(sessionId);
        },
        cancelOnError: false,
      );

      // Load the model (or reuse a warm client), in parallel with capture.
      final loadSw = Stopwatch()..start();
      final ready = await client.start();
      loadSw.stop();
      AppLog.log(
        'stt',
        '[$_familyLabel] engine ${warm ? "warm (reused)" : "cold load"} '
            '${loadSw.elapsedMilliseconds}ms ready=$ready',
      );
      if (!ready) {
        if (identical(_sttClient, client)) _sttClient = null;
        if (identical(_rescoreClient, client)) {
          _rescoreClient = null;
          await _rescoreEventsSub?.cancel();
          _rescoreEventsSub = null;
        }
        await client.dispose();
        if (controller.isClosed || sessionId != _sessionId) return;
        controller.add(
          const SttError('Failed to load STT model', permanent: true),
        );
        await controller.close();
        return;
      }
      if (controller.isClosed || sessionId != _sessionId) return;
      if (!isReady) client.beginSession(sessionId);

      // Pin the recognition language NOW — after start() has resolved, so the
      // worker's SendPort exists and the message can't be silently dropped
      // (setLanguage no-ops while _toWorker is null). Must precede draining the
      // buffered PCM below so the very first phrase decodes in the right
      // language (a stale/unset pin makes SenseVoice auto-detect → Japanese).
      client.setLanguage(_sessionLanguage);

      // Drain buffered PCM in order, then go live.
      for (final bytes in pending) {
        client.sendPcm(bytes, sessionId);
      }
      pending.clear();
      isReady = true;
      if (!controller.isClosed) {
        controller.add(const SttStateChanged(SttListenState.listening));
      }
      // If the mic already stopped while we were loading, finalize now.
      if (micDone) client.finish(sessionId);
    } catch (e, s) {
      AppLog.error('stt', 'sherpa offline listen failed', e, s);
      if (!controller.isClosed) {
        controller.add(
          SttError('sherpa STT failed: $e', permanent: true, cause: e),
        );
        await controller.close();
      }
    }
  }

  /// Resolves model file paths into the isolate load config, or null if files
  /// are missing.
  Future<SttIsolateConfig?> _buildIsolateConfig() async {
    final vad = await _vadModelPath(); // '' if unavailable → VAD partials off
    if (family == SherpaSttFamily.qwen3) {
      final q = await _qwen3Files();
      if (q == null) return null;
      return SttIsolateConfig(
        isQwen3: true,
        convFrontend: q.convFrontend,
        encoder: q.encoder,
        decoder: q.decoder,
        tokenizer: q.tokenizer,
        vadModel: vad,
        language: _sessionLanguage,
        numThreads: numThreads,
        provider: provider,
      );
    }
    final modelPath = await _findModelFile();
    final tokens = await _tokensPath();
    if (modelPath == null || tokens == null) return null;
    return SttIsolateConfig(
      isQwen3: false,
      senseVoiceModel: modelPath,
      tokens: tokens,
      vadModel: vad,
      language: _sessionLanguage,
      numThreads: numThreads,
      provider: provider,
    );
  }

  /// Path to the bundled Silero VAD model, copied to app-support on first use
  /// (native sherpa needs a real file path, not an asset). Cached across the
  /// app run. Returns '' if the asset can't be materialized (VAD partials then
  /// simply stay off).
  static Future<String>? _vadPath;
  Future<String> _vadModelPath() => _vadPath ??= _placeVadModel();

  static Future<String> _placeVadModel() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final data = await rootBundle.load('assets/models/silero_vad.onnx');
      return await placeBundledCopy(
        File('${dir.path}/silero_vad.onnx'),
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } catch (e, s) {
      AppLog.error('stt', 'VAD model unavailable (partials disabled)', e, s);
      return '';
    }
  }

  /// Puts [bytes] at [out] and returns its path. A copy already there is
  /// kept only when it holds exactly [bytes]: one cut short (Buddy killed,
  /// or the disk full, during its write) would fail every on-device
  /// recognizer that loads it, launch after launch (SPEECH-51 line 2). The
  /// copy is written under another name, flushed and renamed into place,
  /// so [out] is never half written.
  @visibleForTesting
  static Future<String> placeBundledCopy(File out, Uint8List bytes) async {
    if (await out.exists() &&
        await out.length() == bytes.length &&
        listEquals(await out.readAsBytes(), bytes)) {
      return out.path;
    }
    final part = File('${out.path}.part');
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(out.path);
    return out.path;
  }

  /// Locates the Qwen3-ASR files under [modelDir], or null if incomplete.
  Future<_Qwen3Files?> _qwen3Files() async {
    final conv = File('$modelDir/conv_frontend.onnx');
    final tokenizer = Directory('$modelDir/tokenizer');
    // Prefer int8 encoder/decoder, fall back to fp32.
    final enc = await _firstExisting(['encoder.int8.onnx', 'encoder.onnx']);
    final dec = await _firstExisting(['decoder.int8.onnx', 'decoder.onnx']);
    if (!await conv.exists() ||
        enc == null ||
        dec == null ||
        !await tokenizer.exists()) {
      return null;
    }
    return _Qwen3Files(
      convFrontend: conv.path,
      encoder: enc,
      decoder: dec,
      tokenizer: tokenizer.path,
    );
  }

  Future<String?> _firstExisting(List<String> names) async {
    for (final n in names) {
      final f = File('$modelDir/$n');
      if (await f.exists()) return f.path;
    }
    return null;
  }

  // ----------------------------- Zipformer (streaming) --------------------

  Future<void> _runZipformer(
    StreamController<SttEvent> controller,
    AudioSource source,
  ) async {
    try {
      controller.add(const SttStateChanged(SttListenState.preparing));
      ensureSherpaInit();
      final recognizer = await _ensureOnlineRecognizer();
      if (controller.isClosed) return;
      if (recognizer == null) {
        controller.add(
          const SttError('Failed to load Zipformer model', permanent: true),
        );
        await controller.close();
        return;
      }

      controller.add(const SttStateChanged(SttListenState.listening));

      final stream = recognizer.createStream();
      var lastText = '';
      // Zipformer owns the microphone stream, so this is the only place the
      // utterance's raw audio exists. Keep it until finalization: Call needs
      // the PCM to save replay audio and run pronunciation scoring. The old
      // Zipformer final emitted text/tokens only, so Call's pronunciation path
      // never started at all even though transcription succeeded.
      final utterancePcm = BytesBuilder(copy: false);

      _pcmSub = source.start().listen(
        (bytes) {
          if (controller.isClosed) return;
          utterancePcm.add(bytes);
          final floats = _pcmToFloat32(bytes);
          stream.acceptWaveform(samples: floats, sampleRate: 16000);
          while (recognizer.isReady(stream)) {
            recognizer.decode(stream);
          }
          final text = recognizer.getResult(stream).text;
          if (text != lastText && !controller.isClosed) {
            lastText = text;
            controller.add(SttPartial(text));
          }
        },
        onError: (Object e, StackTrace s) {
          AppLog.error('stt', 'sherpa PCM stream error', e, s);
          if (!controller.isClosed) {
            controller.add(
              SttError(
                'Audio capture error: $e',
                permanent: e is AudioSourceUnavailable,
                cause: e,
              ),
            );
            if (e is AudioSourceUnavailable) {
              controller.close();
              if (identical(_controller, controller)) _controller = null;
              unawaited(_teardownCapture());
            }
          }
        },
        onDone: () => _finalizeZipformer(
          controller,
          recognizer,
          stream,
          lastText,
          utterancePcm.takeBytes(),
        ),
        cancelOnError: false,
      );
    } catch (e, s) {
      AppLog.error('stt', 'sherpa Zipformer listen failed', e, s);
      if (!controller.isClosed) {
        controller.add(
          SttError('sherpa STT failed: $e', permanent: true, cause: e),
        );
        await controller.close();
      }
    }
  }

  Future<void> _finalizeZipformer(
    StreamController<SttEvent> controller,
    sherpa_onnx.OnlineRecognizer recognizer,
    sherpa_onnx.OnlineStream stream,
    String lastText,
    Uint8List pcm16k,
  ) async {
    try {
      // Flush any tail audio, then drain the decoder.
      final tail = Float32List(4000); // ~0.25s of silence to force endpointing
      stream.acceptWaveform(samples: tail, sampleRate: 16000);
      while (recognizer.isReady(stream)) {
        recognizer.decode(stream);
      }
      final res = recognizer.getResult(stream);
      final text = res.text;
      final finalText = text.isNotEmpty ? text : lastText;
      final n = res.tokens.length < res.timestamps.length
          ? res.tokens.length
          : res.timestamps.length;
      final stamps = [
        for (var i = 0; i < n; i++) SttToken(res.tokens[i], res.timestamps[i]),
      ];
      if (!controller.isClosed) {
        controller.add(SttFinal(finalText, tokens: stamps, pcm16k: pcm16k));
        controller.add(const SttStateChanged(SttListenState.done));
        await controller.close();
      }
    } catch (e, s) {
      AppLog.error('stt', 'sherpa Zipformer finalize failed', e, s);
      if (!controller.isClosed) {
        // Decoder finalization failed, not microphone capture. Preserve the
        // audio so replay and pronunciation review still work from lastText.
        controller.add(SttFinal(lastText, pcm16k: pcm16k));
        controller.add(const SttStateChanged(SttListenState.done));
        await controller.close();
      }
    } finally {
      stream.free();
      if (identical(_controller, controller)) _controller = null;
      await _teardownCapture();
    }
  }

  Future<sherpa_onnx.OnlineRecognizer?> _ensureOnlineRecognizer() async {
    if (_online != null) return _online;
    final t = await _transducerFiles();
    final tokens = await _tokensPath();
    if (t == null || tokens == null) return null;
    await Future<void>.delayed(Duration.zero);
    final model = sherpa_onnx.OnlineModelConfig(
      transducer: sherpa_onnx.OnlineTransducerModelConfig(
        encoder: t.encoder,
        decoder: t.decoder,
        joiner: t.joiner,
      ),
      tokens: tokens,
      numThreads: numThreads,
      provider: provider,
      debug: false,
    );
    _online = sherpa_onnx.OnlineRecognizer(
      sherpa_onnx.OnlineRecognizerConfig(model: model),
    );
    return _online;
  }

  // ----------------------------- PCM conversion ---------------------------

  /// Converts a chunk of 16-bit little-endian PCM into a normalized Float32List.
  Float32List _pcmToFloat32(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final n = bytes.length ~/ 2;
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  // ----------------------------- File resolution --------------------------

  /// Finds the SenseVoice ONNX model file (prefers the quantized int8 variant).
  Future<String?> _findModelFile() async {
    for (final name in const ['model.int8.onnx', 'model.onnx']) {
      final f = File('$modelDir/$name');
      if (await f.exists()) return f.path;
    }
    // Fall back to the first *.onnx that isn't an encoder/decoder/joiner part.
    final onnx = await _listOnnx();
    for (final path in onnx) {
      final base = path.split('/').last.toLowerCase();
      if (!base.contains('encoder') &&
          !base.contains('decoder') &&
          !base.contains('joiner')) {
        return path;
      }
    }
    return null;
  }

  Future<String?> _tokensPath() async {
    final f = File('$modelDir/tokens.txt');
    return await f.exists() ? f.path : null;
  }

  Future<_TransducerFiles?> _transducerFiles() async {
    final onnx = await _listOnnx();
    String? encoder, decoder, joiner;
    for (final path in onnx) {
      final base = path.split('/').last.toLowerCase();
      if (base.contains('encoder')) {
        encoder ??= path;
      } else if (base.contains('decoder')) {
        decoder ??= path;
      } else if (base.contains('joiner')) {
        joiner ??= path;
      }
    }
    // Prefer int8 variants when both exist.
    encoder = _preferInt8(onnx, 'encoder') ?? encoder;
    decoder = _preferInt8(onnx, 'decoder') ?? decoder;
    joiner = _preferInt8(onnx, 'joiner') ?? joiner;
    if (encoder == null || decoder == null || joiner == null) return null;
    return _TransducerFiles(encoder: encoder, decoder: decoder, joiner: joiner);
  }

  String? _preferInt8(List<String> onnx, String part) {
    for (final path in onnx) {
      final base = path.split('/').last.toLowerCase();
      if (base.contains(part) && base.contains('int8')) return path;
    }
    return null;
  }

  Future<List<String>> _listOnnx() async {
    final dir = Directory(modelDir);
    if (!await dir.exists()) return const [];
    final out = <String>[];
    await for (final e in dir.list()) {
      if (e is File && e.path.toLowerCase().endsWith('.onnx')) {
        out.add(e.path);
      }
    }
    out.sort();
    return out;
  }

  // ----------------------------- Lifecycle --------------------------------

  Future<void> _teardownCapture() async {
    _sttClient?.reset(_sessionId);
    final sub = _pcmSub;
    _pcmSub = null;
    final src = _audioSource;
    _audioSource = null;
    final eventsSub = _sttEventsSub;
    _sttEventsSub = null;
    await sub?.cancel();
    try {
      await src?.stop();
    } catch (e) {
      AppLog.error('stt', 'audio source stop failed', e);
    }
    // Drop this turn's event relay, but KEEP the isolate/recognizer resident.
    // Reset also discards cancelled audio, so the next turn
    // reuses the warm client (isReady == true) with a ~0ms load instead of a
    // ~2s cold reload that let the first second of speech slip past the mic.
    // The client is only freed in [dispose] when the backend is discarded.
    await eventsSub?.cancel();
  }

  /// Re-decoded transcripts, independent of any listen stream.
  @override
  Stream<SttRescored> get rescoredStream => _rescored.stream;
  final _rescored = StreamController<SttRescored>.broadcast();

  /// Hands the finished utterance back to the SAME loaded recognizer for a
  /// single-pass decode. See [SttRescored].
  @override
  bool rescore(Uint8List pcm16, int requestId) {
    try {
      return _sttClient?.rescore(pcm16, requestId) ?? false;
    } on Object {
      // Best-effort: the streamed transcript stands.
      return false;
    }
  }

  @override
  Future<void> stop() async {
    // Stopping the mic ends the PCM stream, which fires onDone → finalize +
    // emit the final transcript. For SenseVoice that triggers the single
    // decode; for Zipformer it flushes the tail.
    final src = _audioSource;
    try {
      await src?.stop();
    } catch (e) {
      AppLog.error('stt', 'stop: audio source stop failed', e);
    }
  }

  @override
  Future<void> cancel() async {
    // Discard any pending transcript: tear down capture and close the stream
    // WITHOUT emitting a final result.
    final c = _controller;
    _controller = null;
    final teardown = _teardownCapture();
    ++_sessionId;
    await teardown;
    if (c != null && !c.isClosed) {
      c.add(const SttStateChanged(SttListenState.done));
      await c.close();
    }
  }

  /// Re-pins the recognition language mid-session (empty = auto-detect). Updates
  /// the live isolate so subsequent audio uses the new language (SenseVoice's
  /// recognizer takes it into its config in place); already-decoded phrases
  /// keep their text.
  @override
  void setLanguage(String language) {
    _sessionLanguage = language;
    if (_sttClient case final client?) {
      client.setLanguage(language);
      _clientLanguage = language;
    }
  }

  /// Frees the loaded native recognizers. Call when the backend is discarded.
  Future<void> dispose() async {
    _online?.free();
    _online = null;
    // Free the warm decode isolate kept resident across turns (see
    // _teardownCapture). This is the only place it is torn down now.
    final client = _sttClient;
    _sttClient = null;
    await client?.dispose();
    await _rescoreEventsSub?.cancel();
    _rescoreEventsSub = null;
    _rescoreClient = null;
  }
}

/// Resolved encoder/decoder/joiner paths for a streaming transducer model.
class _TransducerFiles {
  const _TransducerFiles({
    required this.encoder,
    required this.decoder,
    required this.joiner,
  });
  final String encoder;
  final String decoder;
  final String joiner;
}

class _Qwen3Files {
  const _Qwen3Files({
    required this.convFrontend,
    required this.encoder,
    required this.decoder,
    required this.tokenizer,
  });
  final String convFrontend;
  final String encoder;
  final String decoder;

  /// Path to the `tokenizer/` DIR (merges.txt + vocab.json + config).
  final String tokenizer;
}
