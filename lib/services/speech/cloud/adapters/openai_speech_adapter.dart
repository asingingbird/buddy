import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../../core/log.dart';
import '../../../../domain/llm/llm_enums.dart';
import '../../../../domain/speech/speech.dart';
import '../../../llm/api_client.dart' show buildLlmDio;
import '../../dictation_join.dart';
import '../cloud_cancel_token.dart';
import '../cloud_speech_adapter.dart';
import '../pcm_wav.dart';
import '../vad_chunker.dart';
import '../wav_sanitize.dart';

/// OpenAI-compatible speech adapter: TTS via `POST /audio/speech`, STT (batch)
/// via `POST /audio/transcriptions` (Whisper). Works with OpenAI proper and any
/// server exposing the same routes (set the provider baseUrl accordingly).
///
/// VAD-delimited mic PCM chunks are wrapped as WAV and uploaded separately.
/// Results accumulate into partials and a final; this is not a websocket stream.
class OpenAiSpeechAdapter implements CloudTtsAdapter, CloudSttAdapter {
  OpenAiSpeechAdapter({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  @override
  String get id => 'openai';

  /// Chunked batch uploads, not a stream: a partial comes after each VAD
  /// chunk's transcript, none while a chunk is being spoken.
  @override
  bool get streaming => false;

  /// Transcription detects the language when no `language` is sent.
  @override
  String get autoDetectLanguage => '';

  /// Same base-URL normalization as the LLM OpenAI adapter: keep an explicit
  /// `/vN` suffix, otherwise append `/v1`.
  String _apiBase(CloudSpeechConfig cfg) {
    final trimmed = cfg
        .endpointOrDefault('https://api.openai.com/v1')
        .replaceAll(RegExp(r'/+$'), '');
    final hasVersion = RegExp(r'/v\d+\w*$').hasMatch(trimmed);
    return hasVersion ? trimmed : '$trimmed/v1';
  }

  Map<String, String> _headers(CloudSpeechConfig cfg) => {
    'Authorization': 'Bearer ${cfg.apiKey}',
    ...cfg.requestHeaders,
  };

  // ---------------------------- Model list -------------------------------

  /// `GET {base}/models` → `{"data":[{"id":"tts-1"}, ...]}`.
  ///
  /// One OpenAI endpoint serves chat, image AND speech, so each id is returned
  /// once with its kind inferred from the id; ids that name no speech route
  /// (chat/embedding/image models) are skipped — adding them as a speech model
  /// would only produce a 4xx at synthesis time.
  @override
  Future<List<CloudModelInfo>> listModels(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '${_apiBase(cfg)}/models',
        cancelToken: cancelToken,
        options: Options(headers: _headers(cfg)),
      );
      final data = resp.data?['data'];
      if (data is! List) return const [];
      final out = <CloudModelInfo>[];
      for (final entry in data) {
        if (entry is! Map) continue;
        final id = entry['id'];
        if (id is! String || id.isEmpty) continue;
        // A speech-to-speech model is neither STT nor TTS, so it reads as
        // "not speech" (below): out of the STT and TTS tabs, but still listed
        // under "Show all" with the provider's every other model.
        final kind = _speechKindOf(id);
        // Return EVERY model, flagging whether it looks like a speech model.
        // Dropping unrecognised ids here would make a speech model on a
        // self-hosted/gateway endpoint invisible with no way to reach it; the
        // browse UI hides non-speech entries by default but can "Show all".
        // Unknown ids default to TTS purely as the edit-dialog's starting kind.
        out.add(
          CloudModelInfo(
            apiName: id,
            displayName: id,
            kind: kind ?? ModelKind.tts,
            looksLikeSpeech: kind != null,
          ),
        );
      }
      return out;
    } on DioException catch (e) {
      AppLog.log('speech', 'OpenAI model list failed: ${_dioMsg(e)}');
      throw cloudModelListError('OpenAI', e);
    } on Object catch (e) {
      AppLog.log('speech', 'OpenAI model list failed: $e');
      throw cloudModelListUnreadable('OpenAI');
    }
  }

  /// The speech kind an OpenAI-compatible model id implies, or null when the id
  /// names no speech route.
  ///
  /// This is a GENERAL heuristic, not tuned to any one provider: an
  /// "OpenAI-compatible" endpoint may be OpenAI itself, a gateway (OpenRouter,
  /// LiteLLM, ...), or a self-hosted server, and each names its speech
  /// models differently. So it matches the well-known engine families as well as
  /// the generic `tts`/`stt`/`asr`/`speech` markers.
  ///
  /// It is intentionally conservative in only ONE direction: an id it doesn't
  /// recognise is reported as null, and the browse UI offers a "Show all"
  /// toggle so nothing is permanently hidden by a bad guess.
  /// The heuristic, exposed for tests: it decides whether a model appears in
  /// the voice browser at all, so it is worth pinning against real ids.
  static ModelKind? speechKindOf(String id) => _speechKindOf(id);

  /// Whether [id] names a speech-to-speech model, which Buddy does not use:
  /// OpenAI's `*realtime*`, xAI's `grok-voice*`, Gemini's `*live*` and
  /// `*native-audio*`, Amazon's `nova-sonic`, and the `*audio-preview*`
  /// chat-with-audio models. They never land in the STT or TTS tab; "Show all"
  /// still lists them.
  static bool isSpeechToSpeechModelId(String id) {
    final l = id.toLowerCase();
    return l.contains('realtime') ||
        l.contains('grok-voice') ||
        l.contains('native-audio') ||
        l.contains('nova-sonic') ||
        l.contains('audio-preview') ||
        RegExp(r'(^|[^a-z0-9])live([^a-z0-9]|$)').hasMatch(l);
  }

  static ModelKind? _speechKindOf(String id) {
    final l = id.toLowerCase();

    // Non-speech models whose names would otherwise false-positive, e.g.
    // `riva-translate-*` (text translation) or `*-speech-to-text-eval` datasets.
    if (l.contains('translate') || l.contains('embed')) return null;

    // Speech-to-speech models are not STT/TTS: one session carries both
    // directions, so neither a one-way recogniser nor a synthesiser can drive
    // one. Their names would otherwise match the markers below
    // (`grok-voice-realtime` → `voice` → TTS, `nova-sonic` → `nova-` → STT),
    // listing them in both tabs.
    if (isSpeechToSpeechModelId(l)) return null;

    // --- Speech-to-text ---
    //
    // Checked BEFORE text-to-speech, and that order is load-bearing: the TTS
    // list carries a bare `speech` marker, which matches plenty of recogniser
    // ids too (`speech-recognition-v2`, `*-speech-to-text`). Whichever list
    // runs first therefore claims them, so the more SPECIFIC direction has to
    // go first.
    const sttMarkers = [
      'whisper', 'transcribe', 'transcription', // OpenAI + generic
      'asr', 'stt', 'speech-to-text', 'speech2text',
      'parakeet', 'canary', 'conformer', // NVIDIA Riva
      'nova-', 'enhanced-', // Deepgram (when proxied)
      'sensevoice', 'paraformer', // FunASR / Alibaba
      'moonshine', 'wav2vec', 'hubert', 'seamless',
      'scribe', 'gigaam',
      // Recognition-side words a provider may use instead of an `asr` tag.
      'recognition', 'recognize', 'recogniser', 'recognizer',
      'dictation', 'voice-to-text', 'voice2text', 'audio-to-text',
      'listen', 'caption', 'subtitle',
      // Families seen on gateways and self-hosted servers.
      'zipformer', 'nemo-asr', 'riva-asr', 'funasr', 'firered',
      'distil-whisper', 'faster-whisper', 'owsm', 'granite-speech',
    ];
    for (final m in sttMarkers) {
      if (l.contains(m)) return ModelKind.stt;
    }

    // --- Text-to-speech ---
    const ttsMarkers = [
      // `speech` is deliberately LAST-RESORT: it appears in recogniser ids as
      // well, so it may only be consulted after every STT marker has missed.
      'tts', 'text-to-speech', 'text2speech', 'speech', // generic
      'magpie', 'fastpitch', 'radtts', 'hifigan', // NVIDIA Riva
      'aura', // Deepgram
      'eleven_', // ElevenLabs
      'kokoro', 'piper', 'xtts', 'bark', 'vall-e', 'valle',
      'orpheus', 'sonic', 'cosyvoice', 'chattts', 'melo',
      'voice', 'speaker',
      'synthesis', 'synthesize', 'synthesiser', 'synthesizer',
      'vits', 'glow-tts', 'styletts', 'f5-tts', 'indextts', 'spark-tts',
      'audiogen', 'musicgen', 'higgs',
    ];
    for (final m in ttsMarkers) {
      if (l.contains(m)) return ModelKind.tts;
    }

    // Markers too SHORT to test as bare substrings: `dia` (nari-labs/dia) is a
    // real TTS family, but it also sits inside ordinary words and vendor names
    // ("media", "india"), which would flag unrelated models. Matched on a word
    // boundary instead — separators in a model id, or the ends of the string.
    const shortMarkers = ['dia', 'vall-e', 'bark'];
    for (final m in shortMarkers) {
      if (RegExp(
        '(^|[^a-z0-9])${RegExp.escape(m)}([^a-z0-9]|\$)',
      ).hasMatch(l)) {
        return ModelKind.tts;
      }
    }
    return null;
  }

  // ------------------------------- Voices --------------------------------

  /// OpenAI's TTS voices are a FIXED set with no catalog route (`/models` lists
  /// models only, never voices), so they're returned as a static list rather
  /// than fetched. Genders are left null: OpenAI publishes none.
  static const _voices = <String>[
    'alloy',
    'echo',
    'fable',
    'onyx',
    'nova',
    'shimmer',
  ];

  /// Gemini TTS served over this route (a gateway in front of Vertex) takes
  /// Gemini's own prebuilt voice names and rejects OpenAI's with a 400, so a
  /// Gemini model gets this list instead. Name → Google's published style.
  static const _geminiVoices = <String, String>{
    'Zephyr': 'Bright',
    'Puck': 'Upbeat',
    'Charon': 'Informative',
    'Kore': 'Firm',
    'Fenrir': 'Excitable',
    'Leda': 'Youthful',
    'Orus': 'Firm',
    'Aoede': 'Breezy',
    'Callirrhoe': 'Easy-going',
    'Autonoe': 'Bright',
    'Enceladus': 'Breathy',
    'Iapetus': 'Clear',
    'Umbriel': 'Easy-going',
    'Algieba': 'Smooth',
    'Despina': 'Smooth',
    'Erinome': 'Clear',
    'Algenib': 'Gravelly',
    'Rasalgethi': 'Informative',
    'Laomedeia': 'Upbeat',
    'Achernar': 'Soft',
    'Alnilam': 'Firm',
    'Schedar': 'Even',
    'Gacrux': 'Mature',
    'Pulcherrima': 'Forward',
    'Achird': 'Friendly',
    'Zubenelgenubi': 'Casual',
    'Vindemiatrix': 'Gentle',
    'Sadachbia': 'Lively',
    'Sadaltager': 'Knowledgeable',
    'Sulafat': 'Warm',
  };

  /// True for a Gemini TTS model id, bare or gateway-prefixed
  /// (`gemini-3.8-flash-tts`, `gateway/google/gemini-3.8-flash-lite-tts`). The two
  /// families on this route take different voices and reject each other's.
  static bool isGeminiTts(String apiName) {
    final l = apiName.toLowerCase();
    return l.contains('gemini') &&
        RegExp(r'(^|[^a-z0-9])tts([^a-z0-9]|$)').hasMatch(l);
  }

  /// The voice sent when none is chosen: one the model actually accepts.
  static String _defaultVoice(String apiName) =>
      isGeminiTts(apiName) ? 'Kore' : 'alloy';

  @override
  Future<List<CloudVoiceInfo>> listVoices(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async => isGeminiTts(cfg.apiName)
      ? [
          for (final MapEntry(key: name, value: style) in _geminiVoices.entries)
            CloudVoiceInfo(voiceId: name, name: name, description: style),
        ]
      : [for (final v in _voices) CloudVoiceInfo(voiceId: v, name: v)];

  // ------------------------------- TTS -----------------------------------

  @override
  Future<void> preconnect(CloudSpeechConfig cfg, {CancelSignal? cancel}) async {
    try {
      final token = CancelToken();
      unawaited(cancel?.whenCancelled.then((_) => token.cancel()));
      await _dio.get<void>(
        '${_apiBase(cfg)}/models',
        options: Options(
          headers: _headers(cfg),
          connectTimeout: const Duration(seconds: 3),
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 3),
        ),
        cancelToken: token,
      );
    } catch (_) {}
  }

  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async {
    // Request the caller's format; raw PCM is wrapped for the encoded-clip
    // player (OpenAI PCM is 24 kHz, mono, signed 16-bit little-endian).
    final fmt = cfg.format.isEmpty ? 'wav' : cfg.format;
    final hint = instruct?.trim();
    final resp = await _dio.post<List<int>>(
      '${_apiBase(cfg)}/audio/speech',
      data: {
        'model': cfg.apiName,
        'input': text,
        'voice': cfg.voice ?? _defaultVoice(cfg.apiName),
        'response_format': fmt,
        if (cfg.speed != null) 'speed': cfg.speed!.clamp(0.25, 4.0),
        // Only the gpt-4o-*-tts family accepts `instructions`; older tts-1 models
        // ignore unknown fields, so sending it when present is safe. It matters
        // because gpt-4o-mini-tts treats `voice` as a style hint and re-rolls the
        // speaker per request — measured drifting 106→191 Hz across segments of
        // one reply. A stable delivery hint anchors it.
        if (hint != null && hint.isNotEmpty) 'instructions': hint,
      },
      options: Options(
        headers: _headers(cfg),
        responseType: ResponseType.bytes,
      ),
      cancelToken: dioCancelToken(cancel),
    );
    if (cancel?.isCancelled ?? false) {
      throw StateError('cancelled');
    }
    final bytes = Uint8List.fromList(resp.data ?? const []);
    if (bytes.isEmpty) throw StateError('OpenAI TTS returned no audio');
    if (fmt == 'pcm') {
      // A proxy may answer `pcm` with a complete WAV file (LiteLLM passes
      // Gemini TTS's own RIFF file through as audio/pcm): wrapping it again
      // would play its header and trailing C2PA chunk as noise. It is a WAV
      // clip, sanitized at playback like any other.
      if (isRiffWave(bytes)) return CloudAudioClip(bytes, 'audio/wav');
      return CloudAudioClip(encodeWavFromPcm16(bytes, 24000), 'audio/wav');
    }
    return CloudAudioClip(bytes, _mimeFor(fmt));
  }

  static String _mimeFor(String fmt) => switch (fmt) {
    'mp3' => 'audio/mpeg',
    'aac' => 'audio/aac',
    'opus' => 'audio/opus',
    'flac' => 'audio/flac',
    _ => 'audio/wav',
  };

  // ------------------------------- STT -----------------------------------

  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) async* {
    final String apiBase;
    try {
      apiBase = _apiBase(cfg);
    } catch (error) {
      yield SttError('Cloud STT failed: $error', permanent: true, cause: error);
      yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    yield const SttStateChanged(SttListenState.listening);

    // This route has no streaming API, so real-time feel comes from CHUNKING the
    // audio at pauses: each chunk is uploaded as soon as its trailing gap is
    // detected, instead of buffering the whole utterance and only uploading when
    // the user stops (which left them with no feedback at all until then).
    //
    // Each chunk's audio is uploaded once, and once more only when that
    // upload fails in a way that may pass (owner, 2026-11-30, SPEECH-53 A);
    // its words are added once. The transcript is accumulated locally and
    // emitted cumulatively, because every SttEvent consumer treats a partial
    // as the full utterance; emitting deltas here would silently break all of
    // them (and the on-device backends are cumulative too).
    final parts = <String>[];
    final allPcm = BytesBuilder();
    // Bound retained PCM memory to ten minutes of speech; silence is dropped.
    const maxBytes = 16000 * 2 * 600;
    var failed = false;
    Object? lastError;

    await for (final chunkPcm in VadChunker().chunk(pcm)) {
      if (cancel?.isCancelled ?? false) return;
      if (allPcm.length >= maxBytes) {
        AppLog.log('stt', 'cloud batch STT hit the 10min cap — dropping audio');
        continue;
      }
      final remaining = maxBytes - allPcm.length;
      final uploadPcm = chunkPcm.length <= remaining
          ? chunkPcm
          : Uint8List.sublistView(chunkPcm, 0, remaining);
      allPcm.add(uploadPcm);
      try {
        final text = await sendSpeechRequestOnceMore(
          () => _transcribeOnce(uploadPcm, cfg, apiBase, cancel: cancel),
          cancel: cancel,
          onRetry: (e, wait) => AppLog.log(
            'stt',
            'cloud STT chunk failed: ${_reason(e)}; '
                'uploading it again in ${wait.inMilliseconds} ms',
          ),
        );
        if (cancel?.isCancelled ?? false) return;
        if (text.isNotEmpty) {
          parts.add(text);
          // Interim result so the text appears while the user keeps talking.
          yield SttPartial(joinDictation(parts));
        }
      } catch (e) {
        // A user stop aborts the in-flight upload: that is the cancel path
        // ending the utterance, not a chunk failure.
        if ((e is DioException && e.type == DioExceptionType.cancel) ||
            (cancel?.isCancelled ?? false)) {
          return;
        }
        // A refusal, or a phrase whose second upload failed too, ends
        // listening at once, retaining heard text before reporting its error
        // (SPEECH-38.12 B): no phrase is dropped in silence (owner,
        // 2026-11-30, SPEECH-53 A).
        failed = true;
        lastError = e;
        AppLog.log('stt', 'cloud STT chunk failed: ${_reason(e)}');
        if (parts.isNotEmpty) {
          yield SttFinal(
            joinDictation(parts).trim(),
            pcm16k: allPcm.toBytes(),
            terminalErrorFollows: true,
          );
          yield SttError('Cloud STT failed', permanent: true, cause: e);
          yield const SttStateChanged(SttListenState.done);
          return;
        }
        break;
      }
    }
    if (cancel?.isCancelled ?? false) return;

    final joined = joinDictation(parts).trim();
    if (joined.isEmpty && failed) {
      yield SttError('Cloud STT failed', permanent: true, cause: lastError);
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    yield SttFinal(joined, pcm16k: allPcm.toBytes());
    yield const SttStateChanged(SttListenState.done);
  }

  /// Uploads one chunk of 16 kHz mono PCM16 and returns its transcript.
  Future<String> _transcribeOnce(
    Uint8List pcm16,
    CloudSpeechConfig cfg,
    String apiBase, {
    CancelSignal? cancel,
  }) async {
    final form = FormData.fromMap({
      'model': cfg.apiName,
      if ((cfg.language ?? '').isNotEmpty) 'language': cfg.language,
      'response_format': 'json',
      'file': MultipartFile.fromBytes(
        encodeWavFromPcm16(pcm16, 16000),
        filename: 'audio.wav',
      ),
    });
    final resp = await _dio.post<Map<String, dynamic>>(
      '$apiBase/audio/transcriptions',
      data: form,
      options: Options(headers: _headers(cfg)),
      cancelToken: dioCancelToken(cancel),
    );
    return (resp.data?['text'] as String?)?.trim() ?? '';
  }

  static String _reason(Object e) => e is DioException ? _dioMsg(e) : '$e';

  static String _dioMsg(DioException e) {
    final code = e.response?.statusCode;
    final body = e.response?.data;
    if (code != null) return 'HTTP $code${body != null ? ': $body' : ''}';
    return e.message ?? e.type.name;
  }
}
