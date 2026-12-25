import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/remote_endpoint.dart';
import '../../../domain/llm/llm_enums.dart';
import '../../../domain/llm/llm_error.dart';
import '../../../domain/speech/speech.dart';
import '../../llm/api_client.dart'
    show providerRedirectError, proxyLlmError, untrustedCertificateError;
import '../../llm/dio_error_body.dart' show dioRetryAfter, providerErrorObject;
import '../../llm/openai/openai_mapper.dart' show openAiQuotaExceeded;

/// The `Provider.extraHeaders` key that marks a provider as a voice vendor's
/// (`deepgram`, `openai`, `elevenlabs`; Settings › Voice saves it). Buddy's
/// own tag: it picks the speech adapter and endpoint and is never sent
/// ([CloudSpeechConfig.requestHeaders]).
const kVoiceVendorTag = 'x-voice-vendor';

/// Immutable per-request wire config for a cloud speech call, resolved by the
/// [SpeechBackendResolver] from a `Model` row + its `Provider` row (+ the API
/// key from `SecureKeyStore` and voice/language prefs).
///
/// Adapters are pure wire transforms: they take this config + input and return
/// bytes/events. They own NO microphone, player, or permission — that
/// asymmetry (backend owns audio, adapter owns bytes) is what keeps each vendor
/// a clean slot-in.
class CloudSpeechConfig {
  const CloudSpeechConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.apiName,
    this.providerKind = ProviderKind.openai,
    this.extraHeaders = const {},
    this.voice,
    this.language,
    this.format = 'wav',
    this.speed,
  });

  /// Provider destination; first-party speech vendors may use their default.
  final String baseUrl;

  /// Compatible providers without a selected speech vendor have no default
  /// destination. Keep that distinction when cloning per-request config.
  final ProviderKind providerKind;

  String endpointOrDefault(String officialEndpoint) {
    if (baseUrl.trim().isEmpty &&
        (providerKind != ProviderKind.openAiCompatible ||
            const {
              'openai',
              'deepgram',
              'elevenlabs',
            }.contains(extraHeaders[kVoiceVendorTag]?.toLowerCase()))) {
      return officialEndpoint;
    }
    return requireConfiguredRemoteEndpoint(baseUrl, withKey: apiKey.isNotEmpty);
  }

  /// Resolved API key for the provider.
  final String apiKey;

  /// The API model id, from `Model.apiName` (e.g. `whisper-1`, `tts-1`,
  /// `nova-2`, `eleven_multilingual_v2`).
  final String apiName;

  /// Extra headers from `Provider.extraHeaders`, Buddy's own
  /// [kVoiceVendorTag] among them on a provider Settings › Voice saved. Read
  /// it here; what a request sends is [requestHeaders].
  final Map<String, String> extraHeaders;

  /// The extra headers a request to the speech service carries:
  /// [extraHeaders] without [kVoiceVendorTag], which only picks the adapter
  /// and the endpoint here. A tag no other client sends would mark every
  /// speech request as this app's (SPEECH-52 line 2).
  Map<String, String> get requestHeaders => {
    for (final header in extraHeaders.entries)
      if (header.key.toLowerCase() != kVoiceVendorTag) header.key: header.value,
  };

  /// TTS voice id (e.g. OpenAI `alloy`, an ElevenLabs voice id). Null → adapter
  /// default.
  final String? voice;

  /// BCP-47 language hint, or '' / null for auto.
  final String? language;

  /// Audio container the TTS request should ask for (`wav` preferred for
  /// gapless playback; `mp3` for vendors that only offer it).
  final String format;

  /// Speaking speed multiplier (e.g. 1.0, clamped by vendor adapter).
  final double? speed;

  CloudSpeechConfig copyWith({
    String? baseUrl,
    ProviderKind? providerKind,
    String? apiKey,
    String? apiName,
    Map<String, String>? extraHeaders,
    String? voice,
    String? language,
    String? format,
    double? speed,
  }) => CloudSpeechConfig(
    baseUrl: baseUrl ?? this.baseUrl,
    providerKind: providerKind ?? this.providerKind,
    apiKey: apiKey ?? this.apiKey,
    apiName: apiName ?? this.apiName,
    extraHeaders: extraHeaders ?? this.extraHeaders,
    voice: voice ?? this.voice,
    language: language ?? this.language,
    format: format ?? this.format,
    speed: speed ?? this.speed,
  );
}

/// A cooperative cancellation flag threaded into in-flight adapter calls so a
/// backend `stop()` aborts network work instead of buffering a doomed result.
/// Deliberately independent of dio's `CancelToken` to keep vendor plumbing out
/// of the speech domain.
class CancelSignal {
  bool _cancelled = false;
  final Completer<void> _cancelledCompleter = Completer<void>();
  bool get isCancelled => _cancelled;
  Future<void> get whenCancelled => _cancelledCompleter.future;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledCompleter.complete();
  }
}

/// An encoded audio clip returned by a TTS adapter (never raw samples — the
/// backend writes these bytes to a temp file and plays them).
class CloudAudioClip {
  const CloudAudioClip(this.bytes, this.mime);
  final Uint8List bytes;

  /// MIME type of [bytes], e.g. `audio/wav` or `audio/mpeg`; the backend uses
  /// it to choose the temp-file extension.
  final String mime;
}

/// One model a cloud speech vendor advertises, as returned by
/// [CloudSpeechAdapter.listModels].
///
/// Carries the [kind] straight from the vendor's own catalog so the settings UI
/// never has to guess it from the id — guessing is what silently persisted
/// speech models as `chat` and made them vanish from the Voice pickers.
class CloudModelInfo {
  const CloudModelInfo({
    required this.apiName,
    required this.displayName,
    required this.kind,
    this.looksLikeSpeech = true,
    this.batch,
    this.streaming,
  });

  /// The vendor's model id, to store as `Model.apiName` (e.g. `nova-3`,
  /// `aura-2-zeus-en`, `eleven_multilingual_v2`, `tts-1`).
  final String apiName;

  /// Human label for the browse list; falls back to [apiName] when the vendor
  /// offers no friendlier name.
  final String displayName;

  /// [ModelKind.stt] or [ModelKind.tts], per the vendor's catalog.
  final ModelKind kind;

  /// Whether this entry was positively identified as a speech model.
  ///
  /// Vendors with a dedicated speech catalog (Deepgram, ElevenLabs) always set
  /// true. For an OpenAI-COMPATIBLE `/models` route — which mixes chat, image
  /// and speech models under arbitrary names — entries whose id matches no known
  /// speech marker are still returned with false, so the browse UI can hide them
  /// by default yet reveal them via "Show all". Nothing is permanently hidden by
  /// a heuristic that guessed wrong.
  final bool looksLikeSpeech;

  /// For STT models: which transcription MODES the vendor supports, when it
  /// reports them (null = unknown/not reported).
  ///
  /// This is not cosmetic — the two Buddy use-cases need different modes, and
  /// choosing wrong fails silently. Deepgram's catalog shows e.g. that
  /// `nova-2-general` is batch-only while `nova-2-medical` is streaming-only, so
  /// picking the former for Live STT (or the latter for Dictation) would never
  /// produce a transcript. The browse list badges these so the choice is visible.
  ///
  ///  * [batch] → usable for Dictation (VAD-delimited chunks, each uploaded
  ///    on its own).
  ///  * [streaming] → usable for Live STT (interim results over a socket).
  final bool? batch;
  final bool? streaming;
}

/// One TTS voice a vendor offers, as returned by [CloudTtsAdapter.listVoices].
///
/// Distinct from [CloudModelInfo] because voice and model are INDEPENDENT
/// parameters for the vendors that have both: ElevenLabs pairs one model with N
/// account-specific voices (premade + the user's cloned ones, hence fetched not
/// hardcoded), OpenAI pairs one model with 6 fixed voices. Deepgram has no voice
/// parameter at all — the voice is fused into the model id — so it keeps the
/// empty [CloudTtsAdapter.listVoices] default.
class CloudVoiceInfo {
  const CloudVoiceInfo({
    required this.voiceId,
    required this.name,
    this.gender,
    this.description,
    this.category,
    this.recordingQuality,
    this.likedByCount,
    this.isOwner,
  });

  /// The vendor's voice id, i.e. what [CloudSpeechConfig.voice] must carry
  /// (ElevenLabs `voice_id`, OpenAI `alloy`).
  final String voiceId;

  /// Human label for the voice (e.g. `Rachel`, `alloy`).
  final String name;

  /// Vendor-reported gender string when available (`female`/`male`/`neutral`),
  /// else null — the UI maps it to its own enum.
  final String? gender;

  /// Vendor blurb for the voice, when it publishes one.
  final String? description;

  /// Vendor voice category (ElevenLabs `premade` / `cloned` / `professional` /
  /// `high_quality` / `famous` / `generated`), or null when unreported.
  ///
  /// The settings UI ranks by this and treats `cloned`/`professional` as "the
  /// user's own voice" — always worth importing.
  final String? category;

  /// Vendor recording-quality tier (`studio` / `good` / `ok` / `poor` / `bad`),
  /// or null — the field is nullable upstream and often absent, so consumers
  /// MUST degrade to the other signals rather than filtering on it.
  final String? recordingQuality;

  /// Popularity signal (ElevenLabs `sharing.liked_by_count`), or null when the
  /// voice is not shared / the vendor reports none.
  final int? likedByCount;

  /// Whether the authenticated account owns this voice (ElevenLabs `is_owner`),
  /// or null when unreported.
  final bool? isOwner;
}

/// What every cloud speech adapter shares: its vendor id and the ability to
/// list the models that vendor offers (each vendor's catalog route and shape
/// differ, which is exactly why this lives with the rest of the wire logic).
abstract class CloudSpeechAdapter {
  /// Stable vendor id (`openai`, `elevenlabs`, `deepgram`).
  String get id;

  /// Lists the speech models this vendor exposes for [cfg]'s base URL + key.
  ///
  /// An empty list means the vendor answered with no models. A request that
  /// failed (bad key, network, wrong URL) throws an [LlmError] instead, so
  /// Browse can say what went wrong and offer Retry (SET-05) rather than
  /// claiming the provider has no models. Adapters with no catalog route keep
  /// this default.
  Future<List<CloudModelInfo>> listModels(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async => const [];
}

/// The [LlmError] Browse shows when a speech vendor's model list request
/// failed: the HTTP status picks the kind (and so the remedy), the message
/// names the vendor and the status, never a response body.
LlmError cloudModelListError(String vendor, DioException e) {
  if (proxyLlmError(e) case final proxy?) return proxy;
  final redirect = providerRedirectError(e);
  if (redirect != null) return redirect;
  // A certificate this device doesn't trust (owner, 2026-11-30, LLM-58.1 A).
  if (untrustedCertificateError(e) case final certificate?) return certificate;
  if (CancelToken.isCancel(e)) {
    return const LlmError(LlmErrorKind.cancelled, '');
  }
  final status = e.response?.statusCode;
  final kind = switch (status) {
    401 || 403 => LlmErrorKind.authInvalid,
    404 => LlmErrorKind.badRequest,
    429 => LlmErrorKind.rateLimited,
    final s? when s >= 500 => LlmErrorKind.server,
    null
        when e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout =>
      LlmErrorKind.timeout,
    null => LlmErrorKind.network,
    _ => LlmErrorKind.unknown,
  };
  return LlmError(
    kind,
    status == null
        ? '$vendor model list failed: ${e.type.name}'
        : '$vendor model list failed: HTTP $status',
    httpStatus: status,
  );
}

/// The [LlmError] for a model list reply that couldn't be read (an
/// unexpected shape): a failure, not an empty catalog.
LlmError cloudModelListUnreadable(String vendor) => LlmError(
  LlmErrorKind.unknown,
  '$vendor model list failed: unexpected response',
);

/// Text → audio clip bytes. One request per call; the [CloudTts] backend
/// segments text and calls this per sentence, queueing clips for sequential
/// playback. Adapters do NOT play audio.
abstract class CloudTtsAdapter extends CloudSpeechAdapter {
  /// Best-effort non-synthesis request that opens/authenticates a keep-alive
  /// connection to the same TTS origin.
  Future<void> preconnect(
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) async {}

  /// Synthesizes [text] to an encoded audio clip. Throws on failure (the
  /// backend maps that to a [TtsError] and skips the clip).
  ///
  /// [instruct] is a free-form delivery hint describing WHAT is being spoken and
  /// how it should sound (e.g. "Reading a document aloud…"). It's passed to
  /// vendors that accept a style prompt — notably `gpt-4o-mini-tts`, an
  /// LLM-based voice that re-interprets `voice` per request and otherwise drifts
  /// in pitch/gender between segments. Vendors with fixed speaker embeddings
  /// (ElevenLabs, Deepgram Aura) ignore it.
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  });

  /// Lists the voices this vendor offers for [cfg]'s base URL + key, so the
  /// settings UI can SEED its Speakers list instead of making the user type
  /// opaque voice ids.
  ///
  /// Never throws: network/auth/shape failures return an empty list (logged via
  /// AppLog). Adapters whose voice is not a separate parameter (Deepgram) keep
  /// this default.
  Future<List<CloudVoiceInfo>> listVoices(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async => const [];
}

/// 16 kHz mono PCM16 audio stream → transcript events. Two families under one
/// interface, distinguished by [streaming]:
///   * batch (OpenAI-compatible, ElevenLabs): uploads each VAD-delimited chunk
///     on its own and emits the cumulative transcript as an [SttPartial] after
///     each, then an [SttFinal] when capture ends.
///   * streaming (Deepgram): opens a websocket, emits [SttPartial]s then
///     [SttFinal]s as the server endpoints.
/// The [CloudStt] backend is identical regardless of family.
abstract class CloudSttAdapter extends CloudSpeechAdapter {
  /// Whether this adapter streams partials (true) or is batch upload (false).
  bool get streaming;

  /// The [CloudSpeechConfig.language] that asks this vendor to detect the
  /// spoken language, for Auto-detect or a session that pins none: '' sends
  /// none, for vendors that detect it when no language is given.
  String get autoDetectLanguage => '';

  /// Consumes a 16 kHz mono PCM16 [pcm] stream and emits [SttEvent]s. Ends when
  /// [pcm] closes (batch) or the server signals end (streaming).
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  });
}

/// Whether a batch recognizer's failed chunk upload was refused in a way the
/// next chunk will meet too: the key (401, 403), billing (402), the model or
/// route (404), or used-up quota (OpenAI's 429 `insufficient_quota`). Riding
/// over those only hides the failure until the mic closes (SPEECH-37);
/// throttling, timeouts, connection errors and 5xx are worth riding over.
bool cloudSttUploadRefused(DioException error) {
  final status = error.response?.statusCode;
  if (status == 401 || status == 402 || status == 403 || status == 404) {
    return true;
  }
  if (status != 429) return false;
  final data = error.response?.data;
  final body = data is Map
      ? (data['error'] is Map ? data['error'] as Map : data)
      : data is String
      ? providerErrorObject(data)
      : null;
  return body != null && openAiQuotaExceeded(body.cast<Object?, Object?>());
}

/// The wait before a speech request is sent once more when it may pass
/// ([sendSpeechRequestOnceMore]), unless the provider asks for longer.
const kSpeechRetryPause = Duration(seconds: 1);

/// The longest a 429's Retry-After holds the second request back: a read or
/// a dictation waits on it, so a provider asking for minutes gets its error.
const kSpeechRetryAfterCap = Duration(seconds: 5);

/// Sends a cloud speech request, and once more after a short wait when it
/// fails in a way that may pass: anything but a Stop (a cancel) and a
/// refusal the next request would meet too ([cloudSttUploadRefused]: the
/// key, billing, the model or used-up quota). A 429 waits its Retry-After,
/// at most [kSpeechRetryAfterCap]; otherwise [kSpeechRetryPause]. A Stop
/// during the wait sends nothing more and throws the first failure; a
/// second failure is thrown.
///
/// Used for each dictation phrase (owner, 2026-11-30, SPEECH-53 A) and each
/// read-aloud sentence (SPEECH-56 A) of a cloud voice, so a passing blip or a
/// short throttle loses nothing.
Future<T> sendSpeechRequestOnceMore<T>(
  Future<T> Function() request, {
  CancelSignal? cancel,
  void Function(Object error, Duration wait)? onRetry,
}) async {
  try {
    return await request();
  } catch (error) {
    if ((cancel?.isCancelled ?? false) || !_mayPass(error)) rethrow;
    final wait = _retryWait(error);
    onRetry?.call(error, wait);
    await _waitUnlessCancelled(wait, cancel);
    if (cancel?.isCancelled ?? false) rethrow;
    return request();
  }
}

bool _mayPass(Object error) =>
    error is! DioException ||
    (error.type != DioExceptionType.cancel && !cloudSttUploadRefused(error));

Duration _retryWait(Object error) {
  if (error is DioException && error.response?.statusCode == 429) {
    final asked = dioRetryAfter(error);
    if (asked != null) {
      return asked > kSpeechRetryAfterCap ? kSpeechRetryAfterCap : asked;
    }
  }
  return kSpeechRetryPause;
}

Future<void> _waitUnlessCancelled(Duration wait, CancelSignal? cancel) {
  if (cancel == null) return Future<void>.delayed(wait);
  if (cancel.isCancelled) return Future<void>.value();
  final done = Completer<void>();
  final timer = Timer(wait, () {
    if (!done.isCompleted) done.complete();
  });
  unawaited(
    cancel.whenCancelled.then((_) {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    }),
  );
  return done.future;
}
