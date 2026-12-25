import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../domain/llm/llm.dart';
import '../api_client.dart';
import '../dio_error_body.dart';
import '../reasoning_profile.dart';
import '../sse_parser.dart';
import '../tool_schema.dart';
import 'gemini_mapper.dart';

class GoogleGenAiAdapter extends APIClient {
  GoogleGenAiAdapter({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  static bool _usesThinkingLevel(String model) =>
      ReasoningProfile.usesGeminiThinkingLevel(model);

  @override
  ProviderKind get kind => ProviderKind.googleGenAI;

  Map<String, String> _headers(ProviderCredentials creds) => {
    'x-goog-api-key': creds.apiKey,
    'Content-Type': 'application/json',
    ...creds.extraHeaders,
  };

  /// Normalizes to a `.../v1beta` root (Gemini's default), tolerating URLs that
  /// already include a version segment so we never duplicate it.
  String _apiBase(ProviderCredentials creds) {
    final trimmed = requireLlmBaseUrl(
      creds.baseUrl,
      withKey: creds.hasKey,
    ).replaceAll(RegExp(r'/+$'), '');
    final hasVersion = RegExp(r'/v\d+\w*$').hasMatch(trimmed);
    return hasVersion ? trimmed : '$trimmed/v1beta';
  }

  /// Maps a reasoning-effort level to [model]'s Gemini thinking-budget
  /// (tokens), at most the largest the model takes (owner, 2026-11-28,
  /// LLM-52 B): 2.5 Flash and Flash-Lite refuse more than 24,576.
  static int _thinkingBudget(String model, ReasoningEffort effort) {
    final budget = switch (effort) {
      ReasoningEffort.minimal => 512,
      ReasoningEffort.low => 2048,
      ReasoningEffort.medium => 8192,
      ReasoningEffort.high => 24576,
      ReasoningEffort.xhigh || ReasoningEffort.max => 32768,
    };
    return min(budget, ReasoningProfile.geminiHighestThinkingBudget(model));
  }

  static String _thinkingLevel(ReasoningEffort effort) => switch (effort) {
    ReasoningEffort.minimal => 'minimal',
    ReasoningEffort.low => 'low',
    ReasoningEffort.medium => 'medium',
    ReasoningEffort.high ||
    ReasoningEffort.xhigh ||
    ReasoningEffort.max => 'high',
  };

  Map<String, dynamic> _body(LlmRequest req) {
    final thinkingOn =
        req.reasoningEnabled &&
        (req.reasoning != null ||
            _usesThinkingLevel(req.modelApiName) ||
            req.modelApiName
                .toLowerCase()
                .split('/')
                .last
                .startsWith('gemini-2.5'));
    final system = req.messages
        .where((m) => m.role == Role.system)
        .map((m) => m.text)
        .join('\n');
    // Resolves a tool RESULT's originating call name: Gemini's
    // `functionResponse` part requires `name`, but our [ToolResultPart] only
    // carries the call id — the name lives on the matching assistant
    // [ToolCallPart] earlier in the same request.
    final toolNameByCallId = <String, String>{
      for (final m in req.messages)
        for (final c in m.parts.whereType<ToolCallPart>()) c.id: c.name,
    };
    // The ids the model gave its calls, as their replayed parts carry them:
    // "Include this exact `id` in your `functionResponse`" (Google's
    // function-calling guide; LLM-58 line 5). A call without one has an id
    // of Buddy's that the model never saw, and its response goes without.
    final modelCallIds = <String>{
      for (final m in req.messages)
        for (final replay in m.parts.whereType<GeminiReplayPart>())
          for (final part in replay.wireParts)
            if (part['functionCall'] case {'id': final String id}) id,
    };
    final body = <String, dynamic>{
      'contents': [
        for (final m in req.messages.where((m) => m.role != Role.system))
          {
            // A tool RESULT has no dedicated role on this API: it rides in a
            // `user` turn as a `functionResponse` part, same as the REST docs'
            // multi-turn function-calling example.
            'role': m.role == Role.assistant ? 'model' : 'user',
            'parts': [
              if (m.parts.whereType<GeminiReplayPart>().isNotEmpty)
                ...m.parts.whereType<GeminiReplayPart>().single.wireParts
              else ...[
                if (m.text.isNotEmpty) {'text': m.text},
                for (final img in m.parts.whereType<InlineImagePart>())
                  {
                    'inlineData': {
                      'mimeType': img.mime,
                      'data': base64Encode(img.bytes),
                    },
                  },
                for (final f in m.parts.whereType<InlineFilePart>())
                  {
                    'inlineData': {
                      'mimeType': f.mime,
                      'data': base64Encode(f.bytes),
                    },
                  },
                // Google takes audio as ordinary inline data — no special block
                // type, unlike OpenAI's `input_audio`.
                for (final a in m.parts.whereType<InlineAudioPart>())
                  {
                    'inlineData': {
                      'mimeType': a.mime,
                      'data': base64Encode(a.bytes),
                    },
                  },
                // The model's own prior tool call, echoed back so the next turn
                // has the full history (see the migrate-to-interactions REST
                // example: the model's functionCall content is replayed
                // verbatim before the functionResponse).
                for (final c in m.parts.whereType<ToolCallPart>())
                  {
                    'functionCall': {'name': c.name, 'args': c.args},
                  },
              ],
              // A tool RESULT for a prior call.
              for (final r in m.parts.whereType<ToolResultPart>())
                {
                  'functionResponse': {
                    'name': toolNameByCallId[r.callId] ?? '',
                    if (modelCallIds.contains(r.callId)) 'id': r.callId,
                    'response': {'result': r.result},
                  },
                },
            ],
          },
      ],
      if (system.isNotEmpty)
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
      if (req.temperature != null ||
          req.maxOutputTokens != null ||
          thinkingOn ||
          !req.reasoningEnabled)
        'generationConfig': {
          if (req.temperature != null) 'temperature': req.temperature,
          if (req.maxOutputTokens != null)
            'maxOutputTokens': req.maxOutputTokens,
          if (thinkingOn)
            'thinkingConfig': {
              'includeThoughts': true,
              if (req.reasoning != null)
                if (_usesThinkingLevel(req.modelApiName))
                  'thinkingLevel': _thinkingLevel(
                    ReasoningProfile.coerce(req.modelApiName, req.reasoning!),
                  )
                else
                  'thinkingBudget': _thinkingBudget(
                    req.modelApiName,
                    ReasoningProfile.coerce(req.modelApiName, req.reasoning!),
                  ),
            }
          else if (!req.reasoningEnabled)
            // Level-based models cannot fully disable thinking. Use their
            // lowest supported tier instead of the rejected legacy budget.
            'thinkingConfig': _usesThinkingLevel(req.modelApiName)
                ? {
                    'thinkingLevel': _thinkingLevel(
                      ReasoningProfile.coerce(
                        req.modelApiName,
                        ReasoningEffort.minimal,
                      ),
                    ),
                  }
                // 2.5 Pro can't turn thinking off: its lowest budget
                // (LLM-48 line 1).
                : {
                    'thinkingBudget':
                        ReasoningProfile.geminiLowestThinkingBudget(
                          req.modelApiName,
                        ),
                  },
        },
      if (!req.toolCallsAllowed)
        'toolConfig': {
          'functionCallingConfig': {'mode': 'NONE'},
        },
      if (req.tools.isNotEmpty)
        'tools': [
          {
            'functionDeclarations': req.tools
                .map(
                  (t) => {
                    'name': t.name,
                    'description': t.description,
                    // An MCP server's schema can hold open objects and
                    // item-less arrays the OpenAPI subset of `parameters`
                    // refuses; v1beta's FunctionDeclaration takes JSON Schema
                    // in `parametersJsonSchema` (exclusive with `parameters`):
                    // https://ai.google.dev/api/generate-content#FunctionDeclaration
                    if (t.thirdParty)
                      'parametersJsonSchema': toolParameters(
                        t.parameters,
                        ToolSchemaDialect.jsonSchema,
                      )
                    else
                      'parameters': toolParameters(
                        t.parameters,
                        ToolSchemaDialect.gemini,
                      ),
                  },
                )
                .toList(),
          },
        ],
    };
    // Parallel function responses belong to one content, in call order:
    // https://ai.google.dev/gemini-api/docs/function-calling
    final contents = body['contents'] as List<Map<String, dynamic>>;
    for (var index = contents.length - 1; index > 0; index--) {
      final previous = contents[index - 1]['parts'] as List;
      final current = contents[index]['parts'] as List;
      if (contents[index - 1]['role'] == 'user' &&
          contents[index]['role'] == 'user') {
        previous.addAll(current);
        contents.removeAt(index);
      }
    }
    final raw = req.options.raw;
    if (raw != null) body.addAll(raw);
    return body;
  }

  String _streamUrl(LlmRequest req, ProviderCredentials creds) =>
      '${_apiBase(creds)}/models/${req.modelApiName}:streamGenerateContent?alt=sse';

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        _streamUrl(request, creds),
        data: jsonEncode(_body(request)),
        cancelToken: cancelToken,
        options: Options(
          headers: _headers(creds),
          responseType: ResponseType.stream,
        ),
      );
    } on DioException catch (e) {
      yield StreamError(await _mapDioError(e));
      return;
    } on LlmError catch (error) {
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
    ).bind(response.data!.stream);
    // Dio puts a Stop or a receive timeout into the open body stream as a
    // DioException; map it as the OpenAI adapter does, so a Stop reads as
    // cancelled ("Stopped"), never as a thrown, untyped error. (`await for`,
    // not `yield*`: an error forwarded by `yield*` can't be caught here.)
    try {
      await for (final event in mapGeminiSse(parseSseData(lines))) {
        yield event;
      }
    } on DioException catch (error) {
      yield StreamError(await _mapDioError(error));
    } on IOException catch (error) {
      yield StreamDone(FinishReason.error, cutOffBy: error);
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async {
    try {
      final models = <String>[];
      final cursors = <String>{};
      String? token;
      // https://ai.google.dev/api/models#v1beta.models.list
      for (var pageCount = 0; pageCount < 100; pageCount++) {
        final response = await _dio.get<Object?>(
          '${_apiBase(creds)}/models',
          cancelToken: cancelToken,
          queryParameters: {'pageToken': ?token},
          options: Options(headers: _headers(creds)),
        );
        if (webPageAnswer(response) case final webPage?) {
          return FailedProviderProbe(webPage);
        }
        final body = response.data;
        if (body != null && body is! Map<String, dynamic>) {
          return const ProviderProbeResult(
            ok: false,
            message: 'Invalid Gemini model list.',
          );
        }
        final listing = body as Map<String, dynamic>?;
        final page = listing?['models'] as List?;
        models.addAll(
          page?.map(
                (m) => (m as Map<String, dynamic>)['name'] as String? ?? '',
              ) ??
              const <String>[],
        );
        token = listing?['nextPageToken'] as String?;
        if (token == null || token.isEmpty) {
          return ProviderProbeResult(ok: true, models: models);
        }
        if (!cursors.add(token)) {
          return const ProviderProbeResult(
            ok: false,
            message: 'Gemini model paging did not advance.',
          );
        }
      }
      return const ProviderProbeResult(
        ok: false,
        message: 'Gemini model list exceeded the page limit.',
      );
    } on DioException catch (e) {
      return FailedProviderProbe(await _mapDioError(e));
    }
  }

  Future<LlmError> _mapDioError(DioException e) async {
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
    Map<String, dynamic>? error;
    try {
      final envelope = asJsonMap(jsonDecode(body));
      error = asJsonMap(envelope?['error']) ?? envelope;
    } on FormatException {
      // Some gateways return plain text rather than Google's error envelope.
    }
    final message = asJsonString(error?['message']) ?? body;
    final kind = switch (status) {
      401 || 403 => LlmErrorKind.authInvalid,
      402 => LlmErrorKind.quotaExceeded,
      429 => LlmErrorKind.rateLimited,
      400
          when message.contains('API_KEY_INVALID') ||
              (error != null && geminiInvalidApiKey(error)) =>
        LlmErrorKind.authInvalid,
      400
          when error?['status'] == 'INVALID_ARGUMENT' &&
              geminiContextLengthExceeded(message) =>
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
      providerCode: providerErrorCode(body),
      retryAfter: dioRetryAfter(e),
    );
  }

  /// Probes IMAGE output with a one-token cap, without a full generation.
  /// NO_IMAGE proves the model accepted the image-generation modality.
  @override
  Future<bool?> probeImageGen(
    ProviderCredentials creds,
    String modelApiName,
  ) async {
    // Imagen is shut down; there is no supported :predict Draw backend.
    if (modelApiName.toLowerCase().split('/').last.startsWith('imagen')) {
      lastProbeNote = 'Imagen is shut down -> no';
      return false;
    }
    return _probeGeminiImageModality(creds, modelApiName, [
      Message(role: Role.user, parts: [const TextPart('hi')]),
    ]);
  }

  /// Probes image editing with a valid input image and the IMAGE modality.
  /// An ambiguous edit defers to the generation verdict, if known.
  @override
  Future<bool?> probeImageEdit(
    ProviderCredentials creds,
    String modelApiName, {
    bool? imageGen,
  }) async {
    if (modelApiName.toLowerCase().split('/').last.startsWith('imagen')) {
      return false;
    }
    final r = await _probeGeminiImageModality(creds, modelApiName, [
      Message(
        role: Role.user,
        parts: [
          const TextPart('edit'),
          InlineImagePart(_probeEditPng, 'image/png'),
        ],
      ),
    ]);
    return r ?? imageGen; // ambiguous edit → reuse generation verdict
  }

  /// NO_IMAGE with this cap is expected for capable models. Generic
  /// INVALID_ARGUMENT only disproves capability after a text control succeeds.
  Future<bool?> _probeGeminiImageModality(
    ProviderCredentials creds,
    String modelApiName,
    List<Message> messages,
  ) async {
    final request = LlmRequest(
      modelApiName: modelApiName,
      messages: messages,
      options: const ProviderOptions(
        raw: {
          'generationConfig': {
            'responseModalities': ['IMAGE'],
            'maxOutputTokens': 1,
          },
        },
      ),
    );
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '${_apiBase(creds)}/models/$modelApiName:generateContent',
        data: jsonEncode(_body(request)),
        options: Options(headers: _headers(creds)),
        cancelToken: probeRequestCancelToken,
      );
      final candidates = response.data?['candidates'];
      if (candidates is List) {
        for (final candidate in candidates) {
          final map = asJsonMap(candidate);
          if (map?['finishReason'] == 'NO_IMAGE') {
            lastProbeNote = 'IMAGE modality accepted; NO_IMAGE -> yes';
            return true;
          }
          final parts = asJsonMap(map?['content'])?['parts'];
          if (parts is List &&
              parts.any((part) {
                final p = asJsonMap(part);
                final inline =
                    asJsonMap(p?['inlineData']) ?? asJsonMap(p?['inline_data']);
                final data = asJsonString(inline?['data']);
                if (p?['thought'] == true || data == null) return false;
                try {
                  return base64Decode(data).isNotEmpty;
                } on FormatException {
                  return false;
                }
              })) {
            lastProbeNote = 'IMAGE modality returned image bytes -> yes';
            return true;
          }
        }
      }
      lastProbeNote = 'IMAGE modality produced text/empty -> inconclusive';
      return null;
    } on DioException catch (exception) {
      final error = await _mapDioError(exception);
      var verdict = _classifyModalityError(error);
      if (verdict == null &&
          error.kind == LlmErrorKind.badRequest &&
          (error.providerCode == 'INVALID_ARGUMENT' ||
              error.message.toLowerCase().contains('invalid argument'))) {
        // The same generic validation error can reject the model/credentials,
        // so isolate the modality by checking an ordinary text request first.
        var textAccepted = false;
        await for (final event in streamChat(
          LlmRequest(
            modelApiName: modelApiName,
            maxOutputTokens: 1,
            messages: const [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
          ),
          creds,
          cancelToken: probeRequestCancelToken,
        )) {
          if (event is StreamError) break;
          if (event is StreamDone &&
              event.reason != FinishReason.error &&
              event.reason != FinishReason.unknown &&
              event.reason != FinishReason.contentFilter) {
            textAccepted = true;
          }
        }
        if (textAccepted) verdict = false;
      }
      lastProbeNote =
          'IMAGE modality error -> '
          '${verdict == false ? 'no' : 'inconclusive'}: ${_note(error.message)}';
      return verdict;
    }
  }

  /// Classifies a Gemini IMAGE-modality error: an explicit modality/response-
  /// type rejection → false; auth/network/rate/server/generic → null.
  static bool? _classifyModalityError(LlmError e) {
    if (e.kind != LlmErrorKind.badRequest &&
        e.kind != LlmErrorKind.contentFiltered) {
      return null; // auth/network/rate/server → inconclusive
    }
    final m = e.message.toLowerCase();
    final namesModality =
        m.contains('responsemodalities') ||
        m.contains('response_modalities') ||
        m.contains('response modalities') ||
        m.contains('modality') ||
        (m.contains('image') &&
            (m.contains('not support') ||
                m.contains('unsupported') ||
                m.contains('does not support') ||
                m.contains('not allowed') ||
                m.contains('only supports text')));
    return namesModality ? false : null;
  }

  static String _note(String s) {
    // Each line break (CRLF, CR or LF) becomes one space (LLM-44 line 5).
    final note = s.replaceAll(RegExp(r'\r\n?|\n'), ' ').trim();
    return note.length > 160 ? note.substring(0, 160) : note;
  }

  // Valid 16x16 opaque RGB PNG (decodable) used as the edit-probe input image.
  static final Uint8List _probeEditPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
  );

  /// Gemini "thinking" knob. Lives under generationConfig; because the adapter
  /// merges options.raw over the body, we include maxOutputTokens here so it
  /// isn't dropped when generationConfig is replaced.
  @override
  Map<String, dynamic>? reasoningProbeRaw() => {
    'generationConfig': {
      'thinkingConfig': {'includeThoughts': true},
      'maxOutputTokens': 16,
    },
  };

  @override
  Map<String, dynamic>? reasoningProbeRawForLevel(ReasoningEffort level) =>
      throw UnsupportedError('model name required for Gemini reasoning probe');

  @override
  Map<String, dynamic>? reasoningProbeRawForModelLevel(
    String modelApiName,
    ReasoningEffort level,
  ) {
    final wireLevel = ReasoningProfile.coerce(modelApiName, level);
    return {
      'generationConfig': {
        'thinkingConfig': {
          'includeThoughts': true,
          if (_usesThinkingLevel(modelApiName))
            'thinkingLevel': _thinkingLevel(wireLevel)
          else
            'thinkingBudget': _thinkingBudget(modelApiName, wireLevel),
        },
        'maxOutputTokens': 128,
      },
    };
  }

  @override
  Future<ReasoningLevelProbe?> probeReasoningLevels(
    ProviderCredentials creds,
    String modelApiName, {
    void Function(ReasoningEffort level, int completed, int total)? onLevel,
  }) => probeReasoningLevelsWith(
    creds,
    modelApiName,
    onLevel: onLevel,
    rawForLevel: (level) => {
      'generationConfig': {
        'thinkingConfig': _usesThinkingLevel(modelApiName)
            ? {'thinkingLevel': _thinkingLevel(level)}
            : {'thinkingBudget': _thinkingBudget(modelApiName, level)},
        'maxOutputTokens': 16,
      },
    },
  );
}
