import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../domain/entities/provider.dart' show ModelCapabilities;
import '../../../domain/llm/llm.dart';
import '../api_client.dart';
import '../dio_error_body.dart';
import '../reasoning_profile.dart';
import '../rejected_parameter.dart';
import '../sse_parser.dart';
import '../tool_schema.dart';
import 'deepseek_reasoning.dart';
import 'openai_mapper.dart';
import 'openai_responses_encoder.dart';
import 'openai_responses_mapper.dart';

class OpenAiAdapter extends APIClient {
  OpenAiAdapter({Dio? dio, this.kind = ProviderKind.openai})
    : _dio = dio ?? buildLlmDio();

  final Dio _dio;
  final _completionTokenParameters = <String, String>{};

  @override
  final ProviderKind kind;

  Map<String, String> _headers(ProviderCredentials creds) => {
    if (creds.hasKey) 'Authorization': 'Bearer ${creds.apiKey}',
    'Content-Type': 'application/json',
    ...creds.extraHeaders,
  };

  static String _effortName(ReasoningEffort effort) => effort.name;

  // GPT-6+ requires Responses for native tools. Older/specialty models and
  // explicitly compatible providers retain their Chat Completions contract.
  bool _usesResponses(String model) {
    if (kind != ProviderKind.openai) return false;
    final name = model.toLowerCase().split('/').last;
    final match = RegExp(r'^gpt-(\d+)(?:\.|-|$)').firstMatch(name);
    return match != null && int.parse(match.group(1)!) >= 6;
  }

  @override
  bool preservesTextFileAttachments(String modelApiName) =>
      _usesResponses(modelApiName);

  Map<String, dynamic> _body(
    LlmRequest req,
    ProviderCredentials creds, {
    required bool stream,
  }) {
    requireLlmBaseUrl(creds.baseUrl, withKey: creds.hasKey);
    final reasoning = req.reasoning == null
        ? null
        : ReasoningProfile.forOpenAiWire(req.modelApiName, req.reasoning!);
    final mode = ReasoningProfile.effectiveOpenAiMode(
      req.modelApiName,
      req.reasoningEnabled,
      req.reasoning,
    );
    final temperatureAllowed = ReasoningProfile.allowsOpenAiSampling(
      req.modelApiName,
      mode,
    );
    // Reasoning off on a model that takes no reasoning control: none is
    // sent, not a `none` it refuses first (LLM-49).
    final noControl =
        !req.reasoningEnabled &&
        ReasoningProfile.takesNoOpenAiReasoningEffort(req.modelApiName);
    if (_usesResponses(req.modelApiName)) {
      return buildOpenAiResponsesBody(
        req,
        effectiveReasoning: reasoning,
        temperatureAllowed: temperatureAllowed,
      );
    }
    final body = <String, dynamic>{
      'model': req.modelApiName,
      'messages': _mergeUsers(req.messages).map((m) {
        final encoded = _encodeMessage(m);
        final reasoning = m.parts
            .whereType<ThinkingPart>()
            .map((p) => p.thinking)
            .join();
        if (replaysReasoningContent(creds.baseUrl, req.modelApiName) &&
            m.role == Role.assistant &&
            reasoning.isNotEmpty) {
          encoded['reasoning_content'] = reasoning;
        }
        return encoded;
      }).toList(),
      'stream': stream,
      if (req.temperature != null && temperatureAllowed)
        'temperature': req.temperature,
      // https://developers.openai.com/api/reference/resources/chat
      if (req.maxOutputTokens != null)
        (_completionTokenParameters['${creds.baseUrl}\n${req.modelApiName}'] ??
                (kind == ProviderKind.openai
                    ? 'max_completion_tokens'
                    : 'max_tokens')):
            req.maxOutputTokens,
      if (reasoning != null && !noControl)
        'reasoning_effort': _effortName(reasoning),
      if (!req.reasoningEnabled &&
          !noControl &&
          !replaysDeepSeekReasoning(creds.baseUrl, req.modelApiName))
        'reasoning_effort': mode,
      if (!req.reasoningEnabled &&
          replaysDeepSeekReasoning(creds.baseUrl, req.modelApiName))
        'thinking': {'type': 'disabled'},
      if (!req.toolCallsAllowed) 'tool_choice': 'none',
      if (stream) 'stream_options': {'include_usage': true},
      if (req.tools.isNotEmpty)
        'tools': req.tools
            .map(
              (t) => {
                'type': 'function',
                'function': {
                  'name': t.name,
                  'description': t.description,
                  'parameters': toolParameters(
                    t.parameters,
                    ToolSchemaDialect.jsonSchema,
                  ),
                },
              },
            )
            .toList(),
    };
    final raw = req.options.raw;
    if (raw != null) body.addAll(raw);
    return body;
  }

  // An omitted empty reply must not wedge strict alternating chat templates.
  // Tool results keep their own ids and are never folded into another turn.
  Iterable<Message> _mergeUsers(List<Message> messages) sync* {
    Message? pending;
    for (final message in messages) {
      if (pending != null &&
          pending.role == Role.user &&
          message.role == Role.user) {
        pending = Message(
          role: Role.user,
          parts: [...pending.parts, const TextPart('\n\n'), ...message.parts],
        );
      } else {
        if (pending != null) yield pending;
        pending = message;
      }
    }
    if (pending != null) yield pending;
  }

  Map<String, dynamic> _encodeMessage(Message m) {
    // Tool result → a `tool` role message keyed by the originating call id.
    final toolResults = m.parts.whereType<ToolResultPart>().toList();
    if (toolResults.isNotEmpty) {
      final r = toolResults.first;
      return {'role': 'tool', 'tool_call_id': r.callId, 'content': r.result};
    }

    // Assistant message that made tool calls → content + `tool_calls` array.
    final toolCalls = m.parts.whereType<ToolCallPart>().toList();
    if (toolCalls.isNotEmpty) {
      final text = m.parts.whereType<TextPart>().map((p) => p.text).join();
      return {
        'role': 'assistant',
        if (text.isNotEmpty) 'content': text else 'content': null,
        'tool_calls': [
          for (final c in toolCalls)
            {
              'id': c.id,
              'type': 'function',
              'function': {'name': c.name, 'arguments': jsonEncode(c.args)},
              // The provider's own field, back as it came (LLM-57).
              'extra_content': ?c.extraContent,
            },
        ],
      };
    }

    if (!m.parts.any(
      (part) =>
          part is InlineImagePart ||
          part is InlineFilePart ||
          part is InlineAudioPart,
    )) {
      return {
        'role': m.role.name,
        'content': m.parts.whereType<TextPart>().map((p) => p.text).join(),
      };
    }
    // Preserve each prompt's position beside its attachment, including folded
    // user turns separated by an omitted empty assistant reply.
    final content = <Map<String, dynamic>>[];
    for (final part in m.parts) {
      switch (part) {
        case TextPart(:final text):
          if (text.isNotEmpty) content.add({'type': 'text', 'text': text});
        case InlineImagePart(:final mime, :final bytes):
          content.add({
            'type': 'image_url',
            'image_url': {'url': 'data:$mime;base64,${base64Encode(bytes)}'},
          });
        case InlineFilePart(:final name, :final mime, :final bytes):
          content.add({
            'type': 'file',
            'file': {
              'filename': name.isEmpty ? 'file' : name,
              'file_data': 'data:$mime;base64,${base64Encode(bytes)}',
            },
          });
        case InlineAudioPart(:final bytes, :final format):
          // Audio uses a bare format rather than a file/data-URL block.
          content.add({
            'type': 'input_audio',
            'input_audio': {'data': base64Encode(bytes), 'format': format},
          });
        default:
          break;
      }
    }
    return {'role': m.role.name, 'content': content};
  }

  /// Normalizes the base URL to a versioned API root. Auto-detects whether the
  /// user's base URL already contains a version segment (e.g. `/v1`, `/v1/`,
  /// `/v1beta`, `/v2`) and only appends `/v1` when none is present — so we never
  /// produce a duplicated `/v1/v1` path. Examples:
  ///   https://api.openai.com            -> https://api.openai.com/v1
  ///   https://gateway.example.com/v1/ -> https://gateway.example.com/v1
  ///   https://host/openai/v1            -> https://host/openai/v1
  String _apiBase(ProviderCredentials creds) {
    final trimmed = requireLlmBaseUrl(
      creds.baseUrl,
      withKey: creds.hasKey,
    ).replaceAll(RegExp(r'/+$'), '');
    final path = Uri.parse(trimmed).path;
    return path.isNotEmpty && path != '/' ? trimmed : '$trimmed/v1';
  }

  String _chatUrl(ProviderCredentials creds) =>
      '${_apiBase(creds)}/chat/completions';

  String _responsesUrl(ProviderCredentials creds) =>
      '${_apiBase(creds)}/responses';

  String _modelsUrl(ProviderCredentials creds) => '${_apiBase(creds)}/models';

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final Response<ResponseBody> response;
    final Map<String, dynamic> body;
    try {
      body = _body(request, creds, stream: true);
    } on LlmError catch (error) {
      yield StreamError(error);
      return;
    }
    try {
      response = await _dio.post<ResponseBody>(
        _usesResponses(request.modelApiName)
            ? _responsesUrl(creds)
            : _chatUrl(creds),
        data: jsonEncode(body),
        cancelToken: cancelToken,
        options: Options(
          headers: _headers(creds),
          responseType: ResponseType.stream,
        ),
      );
    } on LlmError catch (e) {
      yield StreamError(e);
      return;
    } on DioException catch (e) {
      final error = await _mapDioError(e, keySent: creds.hasKey);
      final parameter = body.containsKey('max_tokens')
          ? 'max_tokens'
          : 'max_completion_tokens';
      final key = '${creds.baseUrl}\n${request.modelApiName}';
      if (kind == ProviderKind.openAiCompatible &&
          request.maxOutputTokens != null &&
          !_completionTokenParameters.containsKey(key) &&
          error.httpStatus == 400 &&
          rejectsOptionalParameter(error, parameter) &&
          !cancelToken.isCancelled) {
        final alternate = parameter == 'max_tokens'
            ? 'max_completion_tokens'
            : 'max_tokens';
        _completionTokenParameters[key] = alternate;
        var failed = false;
        await for (final event in streamChat(
          request,
          creds,
          cancelToken: cancelToken,
        )) {
          if (event is StreamError ||
              event is StreamDone && event.reason == FinishReason.error) {
            failed = true;
          }
          yield event;
        }
        if (failed) _completionTokenParameters.remove(key);
        return;
      }
      yield StreamError(error);
      return;
    }

    // A web page where the API should answer: said, never parsed as an
    // empty reply (owner, 2026-11-30, LLM-58.2 A).
    if (webPageAnswer(response) case final page?) {
      yield StreamError(page);
      return;
    }

    // A single stateful decoder across the whole byte stream: a per-chunk
    // `utf8.decode` would corrupt a multi-byte character whose bytes straddle
    // a network chunk boundary (real HTTP chunking does this), because each
    // chunk would be decoded independently with no carry-over state for the
    // dangling partial sequence.
    final lines = const Utf8Decoder(
      allowMalformed: true,
    ).bind(_responseBytes(response.data!, cancelToken));
    final payloads = parseSseData(lines);
    try {
      final mapped = _usesResponses(request.modelApiName)
          ? mapOpenAiResponsesSse(payloads)
          : mapOpenAiSse(payloads);
      await for (final event in mapped) {
        yield event;
      }
    } on DioException catch (error) {
      yield StreamError(await _mapDioError(error, keySent: creds.hasKey));
    } on IOException catch (error) {
      yield StreamDone(FinishReason.error, cutOffBy: error);
    }
  }

  Stream<Uint8List> _responseBytes(ResponseBody body, CancelToken token) =>
      Stream<Uint8List>.multi((controller) {
        var cancelled = false;
        final subscription = body.stream.listen(
          controller.addSync,
          onError: controller.addErrorSync,
          onDone: controller.closeSync,
        );
        controller.onCancel = () {
          cancelled = true;
          return subscription.cancel();
        };
        controller.onPause = subscription.pause;
        controller.onResume = subscription.resume;
        token.whenCancel.then((error) {
          if (!cancelled && !controller.isClosed) {
            controller.addErrorSync(error);
            controller.closeSync();
          }
        });
      });

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await _dio.get<Object?>(
        _modelsUrl(creds),
        cancelToken: cancelToken,
        options: Options(headers: _headers(creds)),
      );
      if (webPageAnswer(response) case final page?) {
        return FailedProviderProbe(page);
      }
      final list = response.data;
      if (list != null && list is! Map<String, dynamic>) {
        // Not the model list's JSON object: a failure, as it was.
        return const FailedProviderProbe(
          LlmError(LlmErrorKind.unknown, 'unreadable model list'),
        );
      }
      final data = (list as Map<String, dynamic>?)?['data'] as List?;
      return ProviderProbeResult(
        ok: true,
        models: data
            ?.map((m) => (m as Map<String, dynamic>)['id'] as String)
            .toList(),
      );
    } on DioException catch (e) {
      return FailedProviderProbe(await _mapDioError(e, keySent: creds.hasKey));
    }
  }

  /// [keySent] is whether the request carried the provider's API key: a
  /// key-less OpenAI-compatible provider (LAN-HTTP C) sends none.
  Future<LlmError> _mapDioError(DioException e, {required bool keySent}) async {
    if (proxyLlmError(e) case final proxy?) return proxy;
    final redirect = providerRedirectError(e);
    if (redirect != null) return redirect;
    // A certificate this device doesn't trust: named, not "Something went
    // wrong." (owner, 2026-11-30, LLM-58.1 A).
    if (untrustedCertificateError(e) case final certificate?) {
      return certificate;
    }
    // A local cancellation (e.g. `stop()`) is control flow, not a provider
    // failure — checked before the status/type switch below so it can never
    // be misread as an "unknown" error regardless of what (if anything) the
    // half-open request had received.
    if (e.type == DioExceptionType.cancel) {
      return LlmError(LlmErrorKind.cancelled, await extractDioErrorBody(e));
    }
    final status = e.response?.statusCode;
    final body = await extractDioErrorBody(e, preserveDetails: true);
    final code = providerErrorCode(body);
    final message = providerErrorMessage(body);
    final error = providerErrorObject(body);
    final kind = switch (status) {
      // Refused for a key the request never carried: the key is missing,
      // not wrong (owner, 2026-11-30, SET-57.9 A).
      401 || 403 when !keySent => LlmErrorKind.authMissing,
      401 || 403 => LlmErrorKind.authInvalid,
      402 => LlmErrorKind.quotaExceeded,
      429 when error != null && openAiQuotaExceeded(error) =>
        LlmErrorKind.quotaExceeded,
      429 => LlmErrorKind.rateLimited,
      400 || 413 when error != null && openAiContextLengthExceeded(error) =>
        LlmErrorKind.contextLengthExceeded,
      400 || 404 || 413 => LlmErrorKind.badRequest,
      final int s when s >= 500 => LlmErrorKind.server,
      _ => switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout => LlmErrorKind.timeout,
        DioExceptionType.connectionError => LlmErrorKind.network,
        _ => LlmErrorKind.unknown,
      },
    };
    return LlmError(
      kind,
      message,
      httpStatus: status,
      providerCode: code,
      retryAfter: dioRetryAfter(e),
    );
  }

  /// OpenAI / OpenAI-compatible reasoning knob (also what gateways expect for
  /// o-series and many routed reasoning models).
  @override
  Map<String, dynamic>? reasoningProbeRaw() => {'reasoning_effort': 'high'};

  @override
  Map<String, dynamic>? reasoningProbeRawForLevel(ReasoningEffort level) => {
    'reasoning_effort': _effortName(
      ReasoningProfile.forOpenAiWire('generic', level) ?? level,
    ),
  };

  @override
  Map<String, dynamic>? reasoningProbeRawForModelLevel(
    String modelApiName,
    ReasoningEffort level,
  ) {
    if (ReasoningProfile.forOpenAiWire(modelApiName, level) == null) {
      return null;
    }
    // A probe measures the advertised value, never its coerced neighbour.
    return _usesResponses(modelApiName)
        ? {
            'reasoning': {'effort': level.name},
          }
        : {'reasoning_effort': level.name};
  }

  @override
  Future<ReasoningLevelProbe?> probeReasoningLevels(
    ProviderCredentials creds,
    String modelApiName, {
    void Function(ReasoningEffort level, int completed, int total)? onLevel,
  }) async {
    final documented = ReasoningProfile.supportedOpenAiLevels(modelApiName);
    final result = await probeReasoningLevelsWith(
      creds,
      modelApiName,
      onLevel: onLevel,
      levels: documented?.toList() ?? ReasoningEffort.values,
      rawForLevel: (level) =>
          reasoningProbeRawForModelLevel(modelApiName, level),
    );
    if (result == null || documented == null) return result;
    return ReasoningLevelProbe(
      parameterSupported: result.parameterSupported,
      supported: result.supported,
      unsupported: [
        ...result.unsupported,
        ...ReasoningEffort.values.where((level) => !documented.contains(level)),
      ],
    );
  }

  String _imagesGenUrl(ProviderCredentials creds) =>
      '${_apiBase(creds)}/images/generations';
  String _imagesEditUrl(ProviderCredentials creds) =>
      '${_apiBase(creds)}/images/edits';

  /// Probes image generation **without billing** by POSTing an intentionally
  /// invalid body (empty prompt) to `POST /v1/images/generations`. The endpoint
  /// validates auth → route → model → params, so the response tells us whether
  /// the model passed the model-gate — see [classifyImagesError]:
  ///   - no image route / model-not-found / explicit rejection / 404 → false
  ///   - an explicit prompt-field rejection → true (the only reliable positive)
  ///   - ambiguous (Vertex "input cannot be empty" collision, etc.) → null
  ///
  /// On this gateway the error body CANNOT separate a real Gemini image model
  /// from a Gemini chat model (both emit "model input cannot be empty"), so as a
  /// final cheap, non-billing signal we promote a NULL result to TRUE when the
  /// model id itself advertises image output (e.g. `*-image-*`, `gpt-image-2`).
  @override
  Future<bool?> probeImageGen(
    ProviderCredentials creds,
    String modelApiName,
  ) async {
    final verdict = await _probeImagesEndpoint(
      _imagesGenUrl(creds),
      creds,
      // invalid: empty prompt so a capable model fails at PARAM validation
      // (never produces a billed image).
      {'model': modelApiName, 'prompt': '', 'n': 1},
    );
    if (verdict == null && modelIdSuggestsImage(modelApiName)) {
      lastProbeNote = '${lastProbeNote ?? ''}; model id suggests image -> yes';
      return true;
    }
    return verdict;
  }

  /// Probes image editing **without billing** via `POST /v1/images/edits`
  /// (multipart) with an EMPTY prompt (so no real edit is produced). On a
  /// LiteLLM proxy the edit endpoint is an unreliable POSITIVE signal — it
  /// emits a generic "streaming request content / without having called read()"
  /// artifact for BOTH capable and non-capable models — so we only trust its
  /// NEGATIVES and otherwise DERIVE edit support from the generation verdict
  /// (no model on this gateway edits but cannot generate):
  ///   - explicit model/edit rejection → false
  ///   - no edits route (404), or one that can't take the picture form (405,
  ///     415) → false (LLM-47 line 3)
  ///   - a 2xx accept of the empty-prompt form → true (real edit route)
  ///   - everything else (incl. the streaming-read artifact) → false for a
  ///     family Buddy already guesses can't edit
  ///     ([ModelCapabilities.generationOnlyImageFamily]; LLM-47.3 A), else
  ///     defer to [imageGen]; a generation-capable model also edits, else
  ///     null.
  @override
  Future<bool?> probeImageEdit(
    ProviderCredentials creds,
    String modelApiName, {
    bool? imageGen,
  }) async {
    final form = FormData.fromMap({
      'model': modelApiName,
      'prompt': '', // invalid → never generates (no bill)
      'image': MultipartFile.fromBytes(
        _probeEditPng,
        filename: 'probe.png',
        contentType: DioMediaType('image', 'png'),
      ),
    });
    String body;
    int? status;
    try {
      await _dio.post<dynamic>(
        _imagesEditUrl(creds),
        cancelToken: probeRequestCancelToken,
        data: form,
        options: Options(
          headers: {
            if (creds.hasKey) 'Authorization': 'Bearer ${creds.apiKey}',
            ...creds.extraHeaders,
          },
        ),
      );
      // A 2xx accept of the (invalid) empty-prompt form is the only reliable
      // POSITIVE: only a real edit route gets this far. (Gemini image models.)
      lastProbeNote = '/images/edits accepted empty-prompt form -> yes';
      return true;
    } on DioException catch (e) {
      status = e.response?.statusCode;
      body = (await extractDioErrorBody(e)).toLowerCase();
    }

    // Explicit model/edit rejection is checked FIRST and wins even if the body
    // also contains the streaming-read artifact: a non-image model's litellm
    // body carries BOTH the artifact (primary route) AND the real fallback
    // verdict, e.g. "Model ... is not supported for Azure AI image editing".
    if (_editModelRejected(body)) {
      lastProbeNote = '/images/edits model-not-supported -> no: ${_note(body)}';
      return false;
    }
    // A model-not-found / no-route negative is also definitive.
    final classified = classifyImagesError(body);
    if (classified == false) {
      lastProbeNote = '/images/edits model-rejected -> no: ${_note(body)}';
      return false;
    }
    // No edits route (404), or one that can't take the picture form (405,
    // 415, as xAI's JSON-only route): nothing here edits, whatever it
    // generates (LLM-47 line 3).
    if (status == 404 || status == 405 || status == 415) {
      lastProbeNote =
          '/images/edits $status (no usable route) -> no: ${_note(body)}';
      return false;
    }
    // Everything else — including the streaming-read artifact, which BOTH
    // capable and non-capable models emit (so it is NOT a positive) — is
    // inconclusive. A family Buddy already guesses can't edit keeps that
    // guess, so Draw doesn't offer edits it can't make (owner, 2026-11-18,
    // LLM-47.3 A); any other model derives edit from the generation verdict.
    if (ModelCapabilities.generationOnlyImageFamily(
      modelApiName.toLowerCase(),
    )) {
      lastProbeNote =
          '/images/edits ${status ?? '?'} inconclusive, generation-only '
          'family -> no: ${_note(body)}';
      return false;
    }
    lastProbeNote =
        '/images/edits ${status ?? '?'} inconclusive '
        '(artifact/ambiguous) -> derive from imageGen($imageGen): ${_note(body)}';
    return _fallbackToGen(imageGen);
  }

  /// True when an /images/edits body explicitly says the MODEL is not an
  /// image-editing model — checked before the streaming-read artifact because a
  /// non-image model's litellm body contains both. [body] must be lower-cased.
  static bool _editModelRejected(String body) {
    final m = body.replaceAll('invalid_request_error', ' ');
    return (m.contains('not supported for') && m.contains('image edit')) ||
        m.contains('does not support image edit') ||
        m.contains('not an image') ||
        (m.contains('model') &&
            (m.contains('not found') ||
                m.contains('does not exist') ||
                m.contains('no such model')));
  }

  /// On this gateway a generation-capable image model also edits, so an
  /// inconclusive edit probe defers to the generation verdict.
  bool? _fallbackToGen(bool? imageGen) => imageGen;

  /// POSTs an intentionally-invalid [body] to an images endpoint and classifies
  /// the response WITHOUT ever billing a real generation:
  ///   true  = model passed the gate (named-param error, or an unexpected 200)
  ///   false = model/endpoint explicitly unsupported, or route missing (404)
  ///   null  = inconclusive (ambiguous 400, auth, rate, server, network)
  Future<bool?> _probeImagesEndpoint(
    String url,
    ProviderCredentials creds,
    Map<String, dynamic> body,
  ) async {
    try {
      await _dio.post<dynamic>(
        url,
        cancelToken: probeRequestCancelToken,
        data: jsonEncode(body),
        options: Options(headers: _headers(creds)),
      );
      lastProbeNote = '$url accepted invalid body -> yes';
      return true;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final bodyText = await extractDioErrorBody(e);
      if (status == 404) {
        lastProbeNote = '404 (no images route) -> no';
        return false;
      }
      if (status == 401 || status == 403) {
        lastProbeNote = '$status (auth) -> inconclusive';
        return null;
      }
      if (status == 429) {
        lastProbeNote = '429 (rate) -> inconclusive';
        return null;
      }
      if (status != null && status >= 500) {
        lastProbeNote = '$status (server) -> inconclusive';
        return null;
      }
      if (status == 400 || status == 422) {
        final verdict = classifyImagesError(bodyText.toLowerCase());
        lastProbeNote =
            '$status ${switch (verdict) {
              false => 'model-rejected -> no',
              true => 'param-error (model passed gate) -> yes',
              null => 'ambiguous invalid-argument -> inconclusive',
            }}: ${_note(bodyText)}';
        return verdict;
      }
      lastProbeNote =
          '${status ?? e.type.name} -> inconclusive: ${_note(bodyText)}';
      return null;
    }
  }

  /// Three-way classification of a 400/422 from an images endpoint — the core of
  /// the robust empty-prompt probe:
  ///   false = the MODEL is explicitly unsupported for images (no capability)
  ///   true  = a genuine PARAM error that names a real field (prompt/input/n/…),
  ///           which means the model passed the model-gate → it can draw
  ///   null  = AMBIGUOUS — a generic "invalid argument" with no field named.
  ///
  /// The null case is essential: a LiteLLM proxy in front of Vertex returns the SAME
  /// generic `INVALID_ARGUMENT` ("Request contains an invalid argument") both
  /// when a param is bad AND when the model has no image route at all (e.g.
  /// `gemini-3.5-flash`). Reading that as "param error -> capable" is the false
  /// Three-way classification of a 400/422 from an images endpoint —
  /// see [classifyImagesError] in dio_error_body.dart.
  static String _note(String s) {
    // Each line break (CRLF, CR or LF) becomes one space (LLM-44 line 5).
    final note = s.replaceAll(RegExp(r'\r\n?|\n'), ' ').trim();
    return note.length > 160 ? note.substring(0, 160) : note;
  }

  // Valid 16x16 opaque RGB PNG used as the multipart edit-probe input image.
  static final Uint8List _probeEditPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
  );
}
