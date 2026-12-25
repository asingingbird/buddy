import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../../core/log.dart';
import '../../../../domain/llm/llm_enums.dart';
import '../../../../domain/speech/speech.dart';
import '../../../llm/api_client.dart'
    show buildLlmDio, providerRedirectError, proxyLlmError;
import '../../dictation_join.dart';
import '../cloud_cancel_token.dart';
import '../cloud_speech_adapter.dart';
import '../pcm_wav.dart';
import '../vad_chunker.dart';

/// ElevenLabs text-to-speech adapter: `POST /v1/text-to-speech/{voice_id}` with
/// the `xi-api-key` header, body `{text, model_id}`, returning encoded audio
/// bytes (mp3 by default → `audio/mpeg`). Scribe STT uses the separate batch
/// `POST /v1/speech-to-text` route below.
///
/// The backend ([CloudTts]) owns playback; this adapter is pure wire code.
class ElevenLabsSpeechAdapter implements CloudTtsAdapter, CloudSttAdapter {
  ElevenLabsSpeechAdapter({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  /// ElevenLabs' documented sample voice ("Rachel"), used when no voice id is
  /// configured so a first-run TTS call still produces audio.
  static const _defaultVoiceId = '21m00Tcm4TlvDq8ikWAM';

  /// Default multilingual model when none is set (empty [CloudSpeechConfig.apiName]).
  static const _defaultModelId = 'eleven_multilingual_v2';

  @override
  String get id => 'elevenlabs';

  /// Uses the configured origin, stripping the path before fixed routes.
  String _origin(CloudSpeechConfig cfg) {
    final trimmed = cfg.endpointOrDefault('https://api.elevenlabs.io');
    final uri = Uri.parse(trimmed);
    return '${uri.scheme.isEmpty ? 'https' : uri.scheme}://${uri.authority}';
  }

  /// The auth + passthrough headers every ElevenLabs call needs.
  Map<String, String> _headers(CloudSpeechConfig cfg) => {
    'xi-api-key': cfg.apiKey,
    ...cfg.requestHeaders,
  };

  /// `GET /v1/models` with `xi-api-key` → a FLAT ARRAY (no `data` envelope) of
  /// `{model_id, name, can_do_text_to_speech, ...}`. TTS-capable entries and
  /// Scribe speech-to-text models are surfaced.
  @override
  Future<List<CloudModelInfo>> listModels(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<List<dynamic>>(
        '${_origin(cfg)}/v1/models',
        cancelToken: cancelToken,
        options: Options(headers: _headers(cfg)),
      );
      final data = resp.data;
      if (data == null) return const [];
      final out = <CloudModelInfo>[];
      for (final entry in data) {
        if (entry is! Map) continue;
        if (entry['can_do_text_to_speech'] != true) continue;
        final modelId = entry['model_id'];
        if (modelId is! String || modelId.isEmpty) continue;
        final name = entry['name'];
        out.add(
          CloudModelInfo(
            apiName: modelId,
            displayName: name is String && name.isNotEmpty ? name : modelId,
            kind: ModelKind.tts,
          ),
        );
      }
      // ElevenLabs' /v1/models lists ONLY TTS + speech-to-speech models — the
      // Scribe speech-to-text models are absent from it (verified against a live
      // account), yet POST /v1/speech-to-text serves them. So they're appended
      // as known constants; without this, browsing an ElevenLabs provider offers
      // no STT model at all.
      out.addAll(_sttModels);
      return out;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      AppLog.log(
        'speech',
        'ElevenLabs model list failed: ${code != null ? 'HTTP $code' : e.message ?? e.type.name}',
      );
      throw cloudModelListError('ElevenLabs', e);
    } on Object catch (e) {
      // A reply we couldn't read (an unexpected shape) is a failure too, not
      // an empty catalog.
      AppLog.log('speech', 'ElevenLabs model list failed: $e');
      throw cloudModelListUnreadable('ElevenLabs');
    }
  }

  /// ElevenLabs' Scribe speech-to-text models. Hardcoded because `/v1/models`
  /// does NOT list them (verified live: it returns only TTS + speech-to-speech),
  /// while `POST /v1/speech-to-text` serves them.
  static const _sttModels = <CloudModelInfo>[
    CloudModelInfo(
      apiName: 'scribe_v1',
      displayName: 'Scribe v1',
      kind: ModelKind.stt,
      // Scribe is an upload-and-transcribe route: usable for Dictation, not for
      // Live STT (no interim results over a socket).
      batch: true,
      streaming: false,
    ),
    CloudModelInfo(
      apiName: 'scribe_v1_experimental',
      displayName: 'Scribe v1 (experimental)',
      kind: ModelKind.stt,
      batch: true,
      streaming: false,
    ),
  ];

  /// Chunked batch uploads, not a stream: Scribe returns each VAD chunk's
  /// transcript at once, so a partial comes after each chunk, none within.
  @override
  bool get streaming => false;

  /// Scribe detects the language when no `language_code` is sent.
  @override
  String get autoDetectLanguage => '';

  /// Uploads VAD-delimited mic PCM chunks as WAV to `POST /v1/speech-to-text`
  /// (multipart: `model_id` + `file`), emitting cumulative partials then a
  /// final. Mirrors the OpenAI-compatible batch path.
  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) async* {
    final String origin;
    try {
      origin = _origin(cfg);
    } catch (error) {
      yield SttError(
        'ElevenLabs STT failed: $error',
        permanent: true,
        cause: error,
      );
      yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    yield const SttStateChanged(SttListenState.listening);

    // Scribe is an upload-and-transcribe route with no streaming API, so the
    // audio is CHUNKED at pauses and each chunk uploaded as soon as its trailing
    // gap is detected — otherwise nothing appears until the user stops talking.
    // Each chunk's audio is uploaded once, and once more only when that
    // upload fails in a way that may pass (owner, 2026-11-30, SPEECH-53 A);
    // the transcript accumulates locally and is emitted cumulatively,
    // matching what every SttEvent consumer expects of a partial.
    final parts = <String>[];
    final allPcm = BytesBuilder();
    // Bound retained PCM memory to ten minutes of speech; silence is dropped.
    const maxBytes = 16000 * 2 * 600;
    var failed = false;
    Object? lastError;

    await for (final chunkPcm in VadChunker().chunk(pcm)) {
      if (cancel?.isCancelled ?? false) return;
      if (allPcm.length >= maxBytes) {
        AppLog.log('stt', 'ElevenLabs STT hit the 10min cap — dropping audio');
        continue;
      }
      final remaining = maxBytes - allPcm.length;
      final uploadPcm = chunkPcm.length <= remaining
          ? chunkPcm
          : Uint8List.sublistView(chunkPcm, 0, remaining);
      allPcm.add(uploadPcm);
      // A fresh form per upload: a sent FormData can't be sent again.
      Future<Response<Map<String, dynamic>>> upload() =>
          _dio.post<Map<String, dynamic>>(
            '$origin/v1/speech-to-text',
            data: FormData.fromMap({
              'model_id': cfg.apiName.isEmpty ? 'scribe_v1' : cfg.apiName,
              if ((cfg.language ?? '').isNotEmpty)
                'language_code': cfg.language,
              'file': MultipartFile.fromBytes(
                encodeWavFromPcm16(uploadPcm, 16000),
                filename: 'audio.wav',
              ),
            }),
            options: Options(headers: _headers(cfg)),
            cancelToken: dioCancelToken(cancel),
          );
      try {
        final resp = await sendSpeechRequestOnceMore(
          upload,
          cancel: cancel,
          onRetry: (e, wait) => AppLog.log(
            'stt',
            'ElevenLabs STT chunk failed: ${_sttReason(e)}; '
                'uploading it again in ${wait.inMilliseconds} ms',
          ),
        );
        if (cancel?.isCancelled ?? false) return;
        final text = (resp.data?['text'] as String?)?.trim() ?? '';
        if (text.isNotEmpty) {
          parts.add(text);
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
        AppLog.log('stt', 'ElevenLabs STT chunk failed: ${_sttReason(e)}');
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
      yield SttError(
        'ElevenLabs STT failed',
        permanent: true,
        cause: lastError,
      );
      yield const SttStateChanged(SttListenState.done);
      return;
    }
    yield SttFinal(joined, pcm16k: allPcm.toBytes());
    yield const SttStateChanged(SttListenState.done);
  }

  /// A failed upload for the log: its status, never its body.
  static String _sttReason(Object e) {
    if (e is! DioException) return '$e';
    final code = e.response?.statusCode;
    return code != null ? 'HTTP $code' : e.message ?? e.type.name;
  }

  /// `GET /v2/voices` with `xi-api-key` → `{voices:[...], has_more: bool,
  /// next_page_token: String?}`, paged via `page_size` (max 100) +
  /// `next_page_token`.
  ///
  /// The voice list is PER-ACCOUNT (ElevenLabs' premade voices plus whatever the
  /// user cloned/saved), which is why it must be fetched rather than hardcoded.
  /// Voices and models are independent parameters, so nothing here is filtered
  /// by model. Never throws: any failure yields whatever pages already loaded.
  ///
  /// `/v2/voices` is used deliberately: the legacy `/v1/voices` stops returning
  /// everything once an account passes 500 voices.
  @override
  Future<List<CloudVoiceInfo>> listVoices(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async {
    final out = <CloudVoiceInfo>[];
    final seen = <String>{};
    String? pageToken;
    // Hard page cap: 5 × 100 voices is far past any realistic account, and
    // bounds the loop even if the server keeps claiming has_more.
    for (var page = 0; page < 5; page++) {
      if (cancelToken?.isCancelled ?? false) return const [];
      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          '${_origin(cfg)}/v2/voices',
          queryParameters: {
            'page_size': 100,
            if (pageToken != null && pageToken.isNotEmpty)
              'next_page_token': pageToken,
          },
          options: Options(headers: _headers(cfg)),
          cancelToken: cancelToken,
        );
        if (cancelToken?.isCancelled ?? false) return const [];
        final data = resp.data;
        if (data == null) break;
        final voices = data['voices'];
        if (voices is! List) break;
        for (final entry in voices) {
          if (entry is! Map) continue;
          final voiceId = entry['voice_id'];
          if (voiceId is! String || voiceId.isEmpty) continue;
          if (!seen.add(voiceId)) continue;
          final name = entry['name'];
          final labels = entry['labels'];
          final gender = labels is Map ? labels['gender'] : null;
          final description = entry['description'];
          final category = entry['category'];
          final quality = entry['recording_quality'];
          final sharing = entry['sharing'];
          final liked = sharing is Map ? sharing['liked_by_count'] : null;
          final isOwner = entry['is_owner'];
          // ElevenLabs packs the descriptor into `name`, e.g.
          // "Bella - Professional, Bright, Warm". Split on the first " - " so the
          // speaker pill gets a short label ("Bella") and the descriptor is kept
          // as description (prepended to any API description, which is longer
          // prose). Verified against a live account: all 21 premade voices use
          // this pattern.
          final rawName = name is String && name.isNotEmpty ? name : voiceId;
          final dash = rawName.indexOf(' - ');
          final shortName = dash > 0
              ? rawName.substring(0, dash).trim()
              : rawName;
          final descriptor = dash > 0 ? rawName.substring(dash + 3).trim() : '';
          final apiDesc = description is String && description.isNotEmpty
              ? description
              : '';
          final mergedDesc = [
            if (descriptor.isNotEmpty) descriptor,
            if (apiDesc.isNotEmpty) apiDesc,
          ].join(' · ');
          out.add(
            CloudVoiceInfo(
              voiceId: voiceId,
              name: shortName,
              gender: gender is String && gender.isNotEmpty ? gender : null,
              description: mergedDesc.isEmpty ? null : mergedDesc,
              // Every ranking field below is nullable upstream (and frequently
              // absent — a live account returned null for ALL of them), so each is
              // passed through as-is; the UI ranks on whatever subset it gets.
              category: category is String && category.isNotEmpty
                  ? category
                  : null,
              recordingQuality: quality is String && quality.isNotEmpty
                  ? quality
                  : null,
              likedByCount: liked is num ? liked.toInt() : null,
              isOwner: isOwner is bool ? isOwner : null,
            ),
          );
        }
        final next = data['next_page_token'];
        if (data['has_more'] != true || next is! String || next.isEmpty) break;
        pageToken = next;
      } on DioException catch (e) {
        if (proxyLlmError(e) case final proxy?) throw proxy;
        final redirect = providerRedirectError(e);
        if (redirect != null) throw redirect;
        if (CancelToken.isCancel(e)) return const [];
        final code = e.response?.statusCode;
        AppLog.log(
          'speech',
          'ElevenLabs voice list failed: ${code != null ? 'HTTP $code' : e.message ?? e.type.name}',
        );
        break;
      } catch (e) {
        AppLog.log('speech', 'ElevenLabs voice list failed: $e');
        break;
      }
    }
    return out;
  }

  @override
  Future<void> preconnect(CloudSpeechConfig cfg, {CancelSignal? cancel}) async {
    try {
      final token = CancelToken();
      unawaited(cancel?.whenCancelled.then((_) => token.cancel()));
      await _dio.get<void>(
        '${_origin(cfg)}/v1/models',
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
    // Fixed speaker embeddings: the voice is chosen by voiceId/model, so a
    // free-form delivery hint has nothing to steer here.
    String? instruct,
  }) async {
    final voiceId = (cfg.voice != null && cfg.voice!.isNotEmpty)
        ? cfg.voice!
        : _defaultVoiceId;
    final modelId = cfg.apiName.isEmpty ? _defaultModelId : cfg.apiName;
    final resp = await _dio.post<List<int>>(
      '${_origin(cfg)}/v1/text-to-speech/$voiceId',
      queryParameters: const {'output_format': 'mp3_44100_128'},
      data: {
        'text': text,
        'model_id': modelId,
        if (cfg.speed != null)
          'voice_settings': {'speed': cfg.speed!.clamp(0.7, 1.2)},
      },
      options: Options(
        headers: {'Content-Type': 'application/json', ..._headers(cfg)},
        responseType: ResponseType.bytes,
      ),
      cancelToken: dioCancelToken(cancel),
    );
    if (cancel?.isCancelled ?? false) {
      throw StateError('cancelled');
    }
    final bytes = Uint8List.fromList(resp.data ?? const []);
    if (bytes.isEmpty) throw StateError('ElevenLabs TTS returned no audio');
    return CloudAudioClip(bytes, 'audio/mpeg');
  }
}
