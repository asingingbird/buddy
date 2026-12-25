import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocketException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../../../core/log.dart';
import '../../../../domain/llm/llm_enums.dart';
import '../../../../domain/llm/llm_error.dart';
import '../../../../domain/llm/provider_credentials.dart';
import '../../../../domain/speech/speech.dart';
import '../../../llm/api_client.dart'
    show
        buildLlmDio,
        FailedProviderProbe,
        LimitedProviderProbe,
        providerRedirectError,
        proxyLlmError,
        redirectOrigin;
import '../../../no_redirect_http_client.dart';
import '../cloud_cancel_token.dart';
import '../cloud_speech_adapter.dart';

/// Deepgram speech adapter: streaming speech-to-text over a websocket to
/// `wss://api.deepgram.com/v1/listen`, and text-to-speech over
/// `POST https://api.deepgram.com/v1/speak`.
///
/// STT streams the mic's 16 kHz mono PCM16 as binary frames and turns Deepgram
/// `Results` messages into cumulative [SttPartial]s. On the mic stream closing it
/// sends the `{"type":"CloseStream"}` control message and awaits the trailing
/// final before emitting [SttListenState.done].
///
/// TTS has NO voice parameter: for Deepgram the voice IS the model id
/// (`aura-2-zeus-en` = Zeus/English), so [CloudSpeechConfig.voice] is ignored
/// and [CloudTtsAdapter.listVoices] keeps its empty default.
///
/// Pure wire code: the [CloudStt]/[CloudTts] backends own the mic, player and
/// permission — this adapter only transforms bytes↔events.
class DeepgramSpeechAdapter implements CloudSttAdapter, CloudTtsAdapter {
  DeepgramSpeechAdapter({
    Dio? dio,
    Future<WebSocketChannel> Function(Uri, Map<String, String>)? connect,
  }) : _dio = dio ?? buildLlmDio(),
       _connect = connect ?? openSocket;

  final Future<WebSocketChannel> Function(Uri, Map<String, String>) _connect;

  /// How long the listen socket may take to open.
  static const socketTimeout = Duration(seconds: 10);

  /// Opens the listen socket at [uri]. The client's connection timeout is
  /// the socket's, so a proxy that never answers fails naming the proxy
  /// within it, not as a time-out (owner, 2026-11-27, SET-51.7 A).
  @visibleForTesting
  static Future<WebSocketChannel> openSocket(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final client = NoRedirectHttpClient(connectionTimeout: socketTimeout);
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: headers,
      connectTimeout: socketTimeout,
      customClient: client,
    );
    try {
      await channel.ready;
      return channel;
    } on WebSocketChannelException {
      // A refused redirect fails the upgrade; name where it led, as an HTTP
      // route's redirect is named, never the token-bearing URL.
      final location = client.redirectLocation;
      final address = location == null ? '' : redirectOrigin(uri, location);
      if (address.isEmpty) rethrow;
      throw LlmError(
        LlmErrorKind.network,
        address,
        providerCode: 'endpoint_redirect',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Used for the REST model catalog and for TTS; transcription runs over a
  /// websocket.
  final Dio _dio;

  /// How often a listen stream with no audio since sends KeepAlive: inside
  /// Deepgram's advised 3-5 s, so its 10 s idle close never comes.
  static const _keepAliveEvery = Duration(seconds: 3);

  @override
  String get id => 'deepgram';

  /// Streaming: emits interim partials before finals.
  @override
  bool get streaming => true;

  /// Deepgram's `language` defaults to `en` and its detection doesn't run on
  /// streams, so a session that pins no language asks for `multi`, its
  /// multilingual mode: 55 languages on nova-3, English and Spanish on nova-2.
  /// An older model without it refuses the stream when it opens.
  @override
  String get autoDetectLanguage => 'multi';

  /// The address of [route] (`listen`, `models`, …): the Base URL's scheme,
  /// host, port and path prefix, then `/v1/<route>`. Test, Browse, read-aloud
  /// and dictation all build their address here, so "Connected" vouches for
  /// the address the app then uses: a relay at
  /// `https://relay.example:9443/deepgram` gets `…/deepgram/v1/listen`. A
  /// prefix that already ends in `v1` is not repeated.
  Uri _endpoint(
    CloudSpeechConfig cfg,
    String route, {
    bool socket = false,
    Map<String, String>? query,
  }) {
    final base = Uri.parse(cfg.endpointOrDefault('https://api.deepgram.com'));
    final plain = base.scheme == 'http' || base.scheme == 'ws';
    final prefix = base.pathSegments.where((s) => s.isNotEmpty).toList();
    if (prefix.lastOrNull == 'v1') prefix.removeLast();
    return base.replace(
      scheme: socket ? (plain ? 'ws' : 'wss') : (plain ? 'http' : 'https'),
      pathSegments: [...prefix, 'v1', ...route.split('/')],
      queryParameters: query == null
          ? null
          : {...base.queryParameters, ...query},
    );
  }

  /// Deepgram's documented credential test, unlike the public model catalog.
  /// https://developers.deepgram.com/guides/fundamentals/authenticating
  Future<ProviderProbeResult> probeCredentials(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async {
    try {
      await _dio.getUri<Map<String, dynamic>>(
        _endpoint(cfg, 'auth/token'),
        options: Options(
          headers: {
            ...cfg.requestHeaders,
            'Authorization': 'Token ${cfg.apiKey}',
          },
        ),
        cancelToken: cancelToken,
      );
      return const ProviderProbeResult(ok: true);
    } on DioException catch (error) {
      if (proxyLlmError(error) case final proxy?) {
        return FailedProviderProbe(proxy);
      }
      if (providerRedirectError(error) case final redirect?) {
        return FailedProviderProbe(redirect);
      }
      final status = error.response?.statusCode;
      final data = error.response?.data;
      final code = data is Map ? data['err_code'] : null;
      // Deepgram explicitly distinguishes missing scope from invalid auth,
      // including INSUFFICIENT_PERMISSIONS responses with status 401.
      if ((status == 401 || status == 403) &&
          code == 'INSUFFICIENT_PERMISSIONS') {
        return const LimitedProviderProbe();
      }
      if (status == 401 || code == 'INVALID_AUTH') {
        return const FailedProviderProbe(
          LlmError(LlmErrorKind.authInvalid, ''),
        );
      }
      rethrow;
    }
  }

  /// Builds the listen websocket URI from [_endpoint] (wss, or ws for a
  /// loopback `http://` Base URL) with the fixed `/v1/listen` path and query.
  Uri _listenUri(CloudSpeechConfig cfg) {
    final lang = cfg.language ?? '';
    return _endpoint(
      cfg,
      'listen',
      socket: true,
      query: {
        'encoding': 'linear16',
        'sample_rate': '16000',
        'channels': '1',
        'interim_results': 'true',
        if (cfg.apiName.isNotEmpty) 'model': cfg.apiName,
        if (lang.isNotEmpty) 'language': lang,
      },
    );
  }

  /// `GET <base>/v1/models` with `Authorization: Token <key>`
  /// → an OBJECT holding two arrays, `stt[]` and `tts[]` (NOT an OpenAI-shaped
  /// `data[]`). The usable id is `canonical_name` (`nova-3`, `aura-2-zeus-en`);
  /// `name` is the short label. Outdated models are excluded (we omit
  /// `include_outdated`).
  @override
  Future<List<CloudModelInfo>> listModels(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async {
    final url = _endpoint(cfg, 'models');
    try {
      final resp = await _dio.getUri<Map<String, dynamic>>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: {
            'Authorization': 'Token ${cfg.apiKey}',
            ...cfg.requestHeaders,
          },
        ),
      );
      final data = resp.data;
      if (data == null) return const [];
      return [
        ..._entries(data['stt'], ModelKind.stt),
        ..._entries(data['tts'], ModelKind.tts),
      ];
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      AppLog.log(
        'speech',
        'Deepgram model list failed: ${code != null ? 'HTTP $code' : e.message ?? e.type.name}',
      );
      throw cloudModelListError('Deepgram', e);
    } on Object catch (e) {
      AppLog.log('speech', 'Deepgram model list failed: $e');
      throw cloudModelListUnreadable('Deepgram');
    }
  }

  /// Maps one Deepgram catalog array into [CloudModelInfo]s of [kind].
  static List<CloudModelInfo> _entries(dynamic list, ModelKind kind) {
    if (list is! List) return const [];
    // DEDUPE by canonical_name. Deepgram lists one entry per (model, language)
    // AND per model version — e.g. `general` appears 32 times (en, de, es-419,
    // nl, …) and `nova-2-atc` twice with different uuid/version, out of 410 STT
    // entries for only 41 distinct models. canonical_name is the only part we
    // send to the API (language is a separate request parameter), so the extra
    // rows are pure noise in the browse list. First occurrence wins.
    final seen = <String>{};
    final out = <CloudModelInfo>[];
    for (final entry in list) {
      if (entry is! Map) continue;
      final canonical = entry['canonical_name'];
      final name = entry['name'];
      // canonical_name is what the listen/speak APIs accept; fall back to name
      // only when the vendor omits it.
      final apiName = canonical is String && canonical.isNotEmpty
          ? canonical
          : (name is String && name.isNotEmpty ? name : null);
      if (apiName == null) continue;
      if (!seen.add(apiName)) continue;
      // Label with canonical_name, NOT `name`: Deepgram's `name` is a truncated
      // suffix that loses the family and collides — `nova-2-atc` reports name
      // `2-atc`, and both `general` and `enhanced-general` report `general`.
      // For TTS `name` is a distinct voice label (`zeus`), so keep it there.
      out.add(
        CloudModelInfo(
          apiName: apiName,
          displayName:
              kind == ModelKind.tts && name is String && name.isNotEmpty
              ? '$name ($apiName)'
              : apiName,
          kind: kind,
          // Deepgram reports which modes each STT model supports, and they really
          // differ: `nova-2-general` is batch-only, `nova-2-medical` is
          // streaming-only. The pickers filter on these so a model that can't
          // serve the chosen use-case is never offered.
          batch: entry['batch'] is bool ? entry['batch'] as bool : null,
          streaming: entry['streaming'] is bool
              ? entry['streaming'] as bool
              : null,
        ),
      );
    }
    return out;
  }

  // ------------------------------- TTS -----------------------------------

  @override
  Future<void> preconnect(CloudSpeechConfig cfg, {CancelSignal? cancel}) async {
    try {
      final token = CancelToken();
      unawaited(cancel?.whenCancelled.then((_) => token.cancel()));
      await _dio.getUri<void>(
        _endpoint(cfg, 'models'),
        options: Options(
          headers: {
            'Authorization': 'Token ${cfg.apiKey}',
            ...cfg.requestHeaders,
          },
          connectTimeout: const Duration(seconds: 3),
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 3),
        ),
        cancelToken: token,
      );
    } catch (_) {}
  }

  /// `POST <base>/v1/speak?model=<canonical_name>` with
  /// `Authorization: Token <key>` and body `{"text": "..."}` → encoded audio
  /// bytes.
  ///
  /// WAV is requested by default (`encoding=linear16&sample_rate=24000&
  /// container=wav`) because the [CloudTts] backend's gapless playback prefers
  /// it; the vendor default without those params is mp3.
  ///
  /// [CloudSpeechConfig.voice] is deliberately IGNORED: Deepgram has no voice
  /// parameter — the voice is part of the model id (`aura-2-zeus-en`).
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    // Fixed speaker embeddings: the voice is chosen by voiceId/model, so a
    // free-form delivery hint has nothing to steer here.
    String? instruct,
  }) async {
    final wav = cfg.format.isEmpty || cfg.format == 'wav';
    final resp = await _dio.post<List<int>>(
      _endpoint(cfg, 'speak').toString(),
      queryParameters: {
        if (cfg.apiName.isNotEmpty) 'model': cfg.apiName,
        if (wav) ...{
          'encoding': 'linear16',
          'sample_rate': '24000',
          'container': 'wav',
        },
      },
      data: {'text': text},
      options: Options(
        headers: {
          'Authorization': 'Token ${cfg.apiKey}',
          'Content-Type': 'application/json',
          ...cfg.requestHeaders,
        },
        responseType: ResponseType.bytes,
      ),
      cancelToken: dioCancelToken(cancel),
    );
    if (cancel?.isCancelled ?? false) {
      throw StateError('cancelled');
    }
    final bytes = Uint8List.fromList(resp.data ?? const []);
    if (bytes.isEmpty) throw StateError('Deepgram TTS returned no audio');
    return CloudAudioClip(bytes, wav ? 'audio/wav' : 'audio/mpeg');
  }

  /// No voice list: Deepgram has no voice parameter — each Aura entry in the
  /// model catalog IS a voice (`aura-2-zeus-en`), so the Speakers UI is hidden
  /// for this vendor. Mirrors [CloudTtsAdapter.listVoices]'s empty default,
  /// spelled out because `implements` does not inherit method bodies.
  @override
  Future<List<CloudVoiceInfo>> listVoices(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) async => const [];

  // ------------------------------- STT -----------------------------------

  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) async* {
    final WebSocketChannel channel;
    try {
      final connecting =
          _connect(_listenUri(cfg), {
            'Authorization': 'Token ${cfg.apiKey}',
            ...cfg.requestHeaders,
          }).then((socket) async {
            if (cancel?.isCancelled ?? false) {
              await socket.sink.close();
              return null;
            }
            await socket.ready;
            return socket;
          });
      final connected = await Future.any<WebSocketChannel?>([
        connecting,
        if (cancel != null) cancel.whenCancelled.then((_) => null),
      ]);
      if (connected == null || (cancel?.isCancelled ?? false)) return;
      channel = connected;
    } catch (e, s) {
      AppLog.error('stt', 'Deepgram connect failed', e, s);
      // A 400 here is almost always an invalid model+language PAIR, not a bad
      // URL: Deepgram rejects the upgrade when the chosen model doesn't cover
      // the requested language (verified — `enhanced-general` + `language=zh`
      // returns 400, while the same model with no language, or `nova-2-general`
      // with zh, upgrades fine). The raw WebSocketChannelException is
      // unreadable, so say what to change.
      final lang = cfg.language ?? '';
      // Only the handshake's status counts: the failure's text also holds the
      // listen address with its port, a refused connection's local port, or a
      // refused redirect's origin, any of which can contain "400".
      final rejected = switch (e) {
        WebSocketChannelException(
          inner: WebSocketException(httpStatusCode: 400),
        ) =>
          true,
        _ => false,
      };
      final message = rejected && lang.isNotEmpty
          ? 'Deepgram rejected "${cfg.apiName}" for language "$lang" — that '
                'model may not support it. Pick a different STT model or '
                'change the voice-input language.'
          : 'Cloud STT failed: $e';
      yield SttError(
        message,
        permanent: true,
        // Only the older models (base, enhanced-general) lack the
        // multilingual mode, so a refused `multi` names its own remedy on
        // every screen: pick a language or a newer model.
        cause: rejected && lang == autoDetectLanguage
            ? LlmError(
                LlmErrorKind.badRequest,
                message,
                httpStatus: 400,
                providerCode: 'stt_auto_detect_unsupported',
              )
            : e,
      );
      yield const SttFinal('');
      yield const SttStateChanged(SttListenState.done);
      return;
    }

    yield const SttStateChanged(SttListenState.listening);

    // Buffer all PCM so the trailing SttFinal can carry pcm16k (parity with the
    // batch adapter, whose SttFinal exposes the captured audio for replay).
    final buf = BytesBuilder();

    // Pump mic frames to the socket as they arrive; when the mic closes (stop),
    // send Deepgram's CloseStream control message so it flushes a final result.
    final events = StreamController<SttEvent>();
    final finalized = <String>[];
    // The words of the window still being heard, not final yet.
    var interim = '';
    String cumulative(String interim) =>
        [...finalized, if (interim.isNotEmpty) interim].join(' ');
    var failed = false;
    var closed = false;
    // Set once Buddy ends the stream: a close before that is Deepgram's own.
    var ending = false;
    // Deepgram closes a stream that gets no audio for 10 s (NET-0001), and a
    // paused mic (Pause, the language list, a Call clip) sends none. A
    // KeepAlive every few seconds of silence holds it open.
    // https://developers.deepgram.com/docs/audio-keep-alive
    var audioSent = true;
    final keepAlive = Timer.periodic(_keepAliveEvery, (_) {
      if (ending || closed || (cancel?.isCancelled ?? false)) return;
      if (audioSent) {
        audioSent = false;
        return;
      }
      try {
        channel.sink.add(jsonEncode({'type': 'KeepAlive'}));
      } catch (_) {}
    });
    Future<void> closeSocket() async {
      ending = true;
      keepAlive.cancel();
      if (closed) return;
      closed = true;
      try {
        await channel.sink.close();
      } catch (_) {}
    }

    final pcmSub = pcm.listen(
      (chunk) {
        if (cancel?.isCancelled ?? false) return;
        buf.add(chunk);
        audioSent = true;
        try {
          channel.sink.add(chunk);
        } catch (_) {}
      },
      onDone: () {
        if (cancel?.isCancelled ?? false) {
          unawaited(closeSocket());
          return;
        }
        ending = true;
        keepAlive.cancel();
        // Signal end-of-audio; Deepgram replies with the trailing final then
        // closes the socket, which completes the message stream below.
        try {
          channel.sink.add(jsonEncode({'type': 'CloseStream'}));
        } catch (_) {
          unawaited(closeSocket());
        }
      },
      onError: (Object error, StackTrace stack) {
        AppLog.error('stt', 'Deepgram audio capture failed', error, stack);
        if (!events.isClosed) {
          events.add(SttError('Audio capture failed: $error', cause: error));
        }
        unawaited(closeSocket());
      },
      cancelOnError: false,
    );

    // Translate incoming Deepgram messages into STT events on [events].
    final msgSub = channel.stream.listen(
      (data) {
        if (cancel?.isCancelled ?? false) return;
        final parsed = _parse(data);
        if (parsed == null) return;
        // is_final commits one audio window; speech_final only marks a pause.
        // Dictation spans pauses until CloseStream flushes the remaining audio.
        // https://developers.deepgram.com/docs/understand-endpointing-interim-results
        if (parsed.isFinal) {
          interim = '';
          if (parsed.text.isNotEmpty) finalized.add(parsed.text);
          if (finalized.isNotEmpty) events.add(SttPartial(cumulative('')));
        } else {
          interim = parsed.text;
          final text = cumulative(parsed.text);
          if (text.isNotEmpty) events.add(SttPartial(text));
        }
      },
      onError: (Object e, StackTrace s) {
        AppLog.error('stt', 'Deepgram socket error', e, s);
        failed = true;
        if (!events.isClosed) {
          events.add(SttError('Cloud STT failed: $e', cause: e));
        }
        if (!events.isClosed) events.close();
      },
      onDone: () {
        if (!events.isClosed) events.close();
      },
      cancelOnError: false,
    );

    try {
      await for (final ev in events.stream) {
        if (cancel?.isCancelled ?? false) break;
        yield ev;
      }
      if (!(cancel?.isCancelled ?? false) && !failed) {
        if (!ending) {
          // Deepgram closed the stream itself (a quota running out, a server
          // error): dictation says so with the voice-input error, and the
          // final below keeps what was heard (owner, 2026-11-18, SPEECH-40
          // A). Not permanent, so Call sends the turn as it is.
          final why = 'Deepgram closed the stream: ${channel.closeCode}';
          AppLog.log('stt', why);
          yield SttError(why, cause: LlmError(LlmErrorKind.network, why));
        }
        // One consolidated final carrying the captured audio for replay. A
        // stream Deepgram closed itself keeps the words still on screen as
        // heard: no final for them is coming.
        yield SttFinal(
          cumulative(ending ? '' : interim),
          pcm16k: buf.toBytes(),
        );
      }
    } finally {
      keepAlive.cancel();
      await pcmSub.cancel();
      await msgSub.cancel();
      await closeSocket();
      yield const SttStateChanged(SttListenState.done);
    }
  }

  /// Extracts `is_final` + the top transcript from a Deepgram `Results` message.
  /// Returns null for non-transcript messages (Metadata, UtteranceEnd, etc.).
  static _DgResult? _parse(dynamic data) {
    if (data is! String) return null;
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map<String, dynamic>) return null;
      json = decoded;
    } catch (_) {
      return null;
    }
    if (json['type'] != 'Results') return null;
    final channel = json['channel'];
    if (channel is! Map<String, dynamic>) return null;
    final alts = channel['alternatives'];
    if (alts is! List || alts.isEmpty) return null;
    final first = alts.first;
    if (first is! Map<String, dynamic>) return null;
    final text = (first['transcript'] as String?)?.trim() ?? '';
    final isFinal = json['is_final'] == true;
    return _DgResult(text, isFinal);
  }
}

/// One parsed Deepgram transcript result: the top-alternative text and whether
/// Deepgram marked it final (vs. an interim partial).
class _DgResult {
  const _DgResult(this.text, this.isFinal);
  final String text;
  final bool isFinal;
}
