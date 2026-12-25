import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../../domain/llm/llm.dart';
import '../api_client.dart';
import '../dio_error_body.dart';
import '../reasoning_profile.dart';
import '../tool_schema.dart';
import 'anthropic_mapper.dart';

const _anthropicVersion = '2023-06-01';

class AnthropicAdapter extends APIClient {
  AnthropicAdapter({Dio? dio}) : _dio = dio ?? buildLlmDio();

  final Dio _dio;

  @override
  ProviderKind get kind => ProviderKind.anthropic;

  Map<String, String> _headers(ProviderCredentials creds) => {
    'x-api-key': creds.apiKey,
    'anthropic-version': _anthropicVersion,
    'Content-Type': 'application/json',
    ...creds.extraHeaders,
  };

  /// Maps a reasoning-effort level to an Anthropic extended-thinking token
  /// budget (must be >= 1024 and below max_tokens).
  static int _thinkingBudget(ReasoningEffort effort) => switch (effort) {
    ReasoningEffort.minimal || ReasoningEffort.low => 2048,
    ReasoningEffort.medium => 8192,
    ReasoningEffort.high => 16384,
    ReasoningEffort.xhigh || ReasoningEffort.max => 32768,
  };

  static Map<String, dynamic> _adaptiveThinking(ReasoningEffort effort) => {
    'thinking': {'type': 'adaptive', 'display': 'summarized'},
    'output_config': {
      'effort': switch (effort) {
        ReasoningEffort.minimal => 'low',
        ReasoningEffort.xhigh => 'high',
        _ => effort.name,
      },
    },
  };

  Map<String, dynamic> _body(LlmRequest req, {required bool stream}) {
    final system = req.messages
        .where((m) => m.role == Role.system)
        .map((m) => m.text)
        .join('\n');
    // Older Claude requires a numeric budget below the shared output limit.
    // Preserve the selected effort until it reaches that limit; adaptive
    // models receive the effort directly, without a separate budget cap.
    final requestedMaxTokens =
        req.maxOutputTokens ??
        (req.reasoningEnabled && req.reasoning != null ? 8192 : 4096);
    final maxTokens = requestedMaxTokens;
    final int? thinkingBudget;
    if (req.reasoningEnabled &&
        req.reasoning != null &&
        !ReasoningProfile.usesClaudeAdaptiveThinking(req.modelApiName)) {
      // Reserve a quarter of the shared cap for a usable visible answer.
      final ceiling = maxTokens - (maxTokens ~/ 4).clamp(1, 2048);
      if (ceiling < 1024) {
        // There is no valid numeric budget under this ceiling. Reject it
        // instead of silently increasing a detected or user-set output limit.
        throw const LlmError(
          LlmErrorKind.badRequest,
          'Extended thinking requires room for its minimum 1,024-token '
          'thinking budget and a visible answer.',
        );
      }
      thinkingBudget = _thinkingBudget(req.reasoning!).clamp(1024, ceiling);
    } else {
      thinkingBudget = null;
    }
    // Thinking off where the model allows it, else its nearest (LLM-48 line
    // 1): image batches and titles ask for it.
    final off = req.reasoningEnabled
        ? null
        : ReasoningProfile.claudeThinkingOff(req.modelApiName);
    final body = <String, dynamic>{
      'model': req.modelApiName,
      'max_tokens': maxTokens,
      'stream': stream,
      'messages': _mergeConsecutiveRoles(
        req.messages
            .where((m) => m.role != Role.system)
            .map(
              (m) => (
                // Anthropic has no `tool` role: a tool RESULT is a
                // `tool_result` content block inside a `user` message.
                role: m.role == Role.assistant ? 'assistant' : 'user',
                content: _encodeContent(m),
              ),
            )
            .toList(),
      ),
      if (system.isNotEmpty) 'system': system,
      // Anthropic rejects a custom temperature while extended thinking is on,
      // so send temperature only when no reasoning effort is requested.
      if (req.temperature != null &&
          req.reasoning == null &&
          off != ClaudeThinkingOff.lowestEffort)
        'temperature': req.temperature,
      if (thinkingBudget != null)
        'thinking': {'type': 'enabled', 'budget_tokens': thinkingBudget},
      if (req.reasoning != null &&
          ReasoningProfile.usesClaudeAdaptiveThinking(req.modelApiName) &&
          (off == null || off == ClaudeThinkingOff.disabled))
        ..._adaptiveThinking(req.reasoning!),
      ...switch (off) {
        null => const <String, dynamic>{},
        ClaudeThinkingOff.disabled => {
          'thinking': {'type': 'disabled'},
        },
        // It takes no other field, and an effort of high or below: the
        // default is high.
        ClaudeThinkingOff.betweenTools => {
          'thinking': {'type': 'between_tools'},
        },
        ClaudeThinkingOff.lowestEffort => _adaptiveThinking(
          ReasoningEffort.low,
        ),
      },
      if (!req.toolCallsAllowed) 'tool_choice': {'type': 'none'},
      if (req.tools.isNotEmpty)
        'tools': req.tools
            .map(
              (t) => {
                'name': t.name,
                'description': t.description,
                'input_schema': toolParameters(
                  t.parameters,
                  ToolSchemaDialect.jsonSchema,
                ),
              },
            )
            .toList(),
    };
    final raw = req.options.raw;
    if (raw != null) body.addAll(raw);
    return body;
  }

  /// Anthropic message content: a plain string when text-only, otherwise an
  /// array of text + base64 image blocks + document blocks + tool_use/
  /// tool_result blocks.
  ///
  /// A tool CALL (our [ToolCallPart], made by a prior assistant turn) becomes
  /// a `tool_use` block; a tool RESULT ([ToolResultPart], from our synthetic
  /// [Role.tool] turn) becomes a `tool_result` block — Anthropic has no `tool`
  /// role, so the result rides inside the next `user` turn instead. Without
  /// this the wire content was silently empty for both cases (an empty string
  /// falls out of the no-images/no-files branch below), so the model never
  /// saw its own call or the tool's answer.
  Object _encodeContent(Message m) {
    final toolCalls = m.parts.whereType<ToolCallPart>().toList();
    if (toolCalls.isNotEmpty) {
      final thinking = m.parts.whereType<ThinkingPart>().toList();
      final text = m.parts.whereType<TextPart>().map((p) => p.text).join();
      return [
        // Any preserved thinking block(s) MUST lead — Anthropic requires the
        // thinking (or redacted_thinking) block that produced a tool call to
        // precede it, unmodified, in a continuation; omitting it or reordering
        // it is a 400 ("Expected `thinking` or `redacted_thinking`, but found
        // `tool_use`"). See [ThinkingPart].
        for (final t in thinking)
          if (t.isRedacted)
            {'type': 'redacted_thinking', 'data': t.redactedData}
          else
            {
              'type': 'thinking',
              'thinking': t.thinking,
              'signature': t.signature ?? '',
            },
        if (text.isNotEmpty) {'type': 'text', 'text': text},
        for (final c in toolCalls)
          {'type': 'tool_use', 'id': c.id, 'name': c.name, 'input': c.args},
      ];
    }
    final toolResults = m.parts.whereType<ToolResultPart>().toList();
    if (toolResults.isNotEmpty) {
      return [
        for (final r in toolResults)
          {'type': 'tool_result', 'tool_use_id': r.callId, 'content': r.result},
      ];
    }

    final images = m.parts.whereType<InlineImagePart>().toList();
    final files = m.parts.whereType<InlineFilePart>().toList();
    if (images.isEmpty && files.isEmpty) return m.text;
    return [
      if (m.text.isNotEmpty) {'type': 'text', 'text': m.text},
      for (final img in images)
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': img.mime,
            'data': base64Encode(img.bytes),
          },
        },
      for (final f in files)
        {
          'type': 'document',
          'source': {
            'type': 'base64',
            'media_type': f.mime,
            'data': base64Encode(f.bytes),
          },
        },
    ];
  }

  /// Anthropic requires messages to strictly alternate `user`/`assistant` and
  /// rejects two consecutive same-role turns with a 400 ("roles must
  /// alternate"). Our tool loop appends ONE [Role.tool] message per executed
  /// call (see LlmService._chatWithTools), which after the `role` mapping
  /// above become consecutive `user` turns when a round makes more than one
  /// tool call — the multi-tool-call case Anthropic itself explicitly
  /// supports by having the caller merge them into a single turn's content
  /// array. This folds any run of consecutive same-role wire messages into
  /// one, concatenating their content arrays/strings in order.
  List<Map<String, dynamic>> _mergeConsecutiveRoles(
    List<({String role, Object content})> messages,
  ) {
    final merged = <Map<String, dynamic>>[];
    for (final m in messages) {
      if (merged.isNotEmpty && merged.last['role'] == m.role) {
        final prevContent = merged.last['content'];
        final prevBlocks = prevContent is String
            ? (prevContent.isEmpty
                  ? const <Map<String, dynamic>>[]
                  : <Map<String, dynamic>>[
                      {'type': 'text', 'text': prevContent},
                    ])
            : prevContent as List;
        final nextBlocks = m.content is String
            ? ((m.content as String).isEmpty
                  ? const <Map<String, dynamic>>[]
                  : <Map<String, dynamic>>[
                      {'type': 'text', 'text': m.content},
                    ])
            : m.content as List;
        merged.last['content'] = [...prevBlocks, ...nextBlocks];
        continue;
      }
      merged.add({'role': m.role, 'content': m.content});
    }
    return merged;
  }

  String _apiBase(ProviderCredentials creds) {
    final base = requireLlmBaseUrl(
      creds.baseUrl,
      withKey: creds.hasKey,
    ).replaceAll(RegExp(r'/+$'), '');
    return base.endsWith('/v1') ? base : '$base/v1';
  }

  String _url(ProviderCredentials creds) => '${_apiBase(creds)}/messages';

  LlmError? _unsupportedInput(LlmRequest request) {
    // Messages has no audio/video content block or document source:
    // https://platform.claude.com/docs/en/api/messages/create
    for (final message in request.messages) {
      for (final part in message.parts) {
        if (part is InlineAudioPart ||
            (part is InlineFilePart &&
                (part.mime.startsWith('audio/') ||
                    part.mime.startsWith('video/')))) {
          return const LlmError(
            LlmErrorKind.badRequest,
            'Anthropic does not support audio or video input.',
          );
        }
      }
    }
    return null;
  }

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final unsupported = _unsupportedInput(request);
    if (unsupported != null) {
      yield StreamError(unsupported);
      return;
    }
    final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        _url(creds),
        data: jsonEncode(_body(request, stream: true)),
        cancelToken: cancelToken,
        options: Options(
          headers: _headers(creds),
          responseType: ResponseType.stream,
        ),
      );
    } on DioException catch (e) {
      yield StreamError(await _mapDioError(e));
      return;
    } on LlmError catch (e) {
      yield StreamError(e);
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
      await for (final event in mapAnthropicSse(parseAnthropicSse(lines))) {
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
      String? afterId;
      // https://platform.claude.com/docs/en/api/models/list
      for (var pageCount = 0; pageCount < 100; pageCount++) {
        final response = await _dio.get<Object?>(
          '${_apiBase(creds)}/models',
          cancelToken: cancelToken,
          queryParameters: {'after_id': ?afterId},
          options: Options(headers: _headers(creds)),
        );
        if (webPageAnswer(response) case final webPage?) {
          return FailedProviderProbe(webPage);
        }
        final body = response.data;
        if (body != null && body is! Map<String, dynamic>) {
          return const ProviderProbeResult(
            ok: false,
            message: 'Invalid Anthropic model list.',
          );
        }
        final page = body as Map<String, dynamic>?;
        final data = page?['data'];
        if (data is! List) {
          return const ProviderProbeResult(
            ok: false,
            message: 'Invalid Anthropic model list.',
          );
        }
        for (final entry in data) {
          if (entry is! Map || entry['id'] is! String) {
            return const ProviderProbeResult(
              ok: false,
              message: 'Invalid Anthropic model entry.',
            );
          }
          models.add(entry['id'] as String);
        }
        if (page?['has_more'] != true) {
          return ProviderProbeResult(ok: true, models: models);
        }
        final next = page?['last_id'];
        if (data.isEmpty ||
            next is! String ||
            next.isEmpty ||
            !cursors.add(next)) {
          return const ProviderProbeResult(
            ok: false,
            message: 'Anthropic model paging did not advance.',
          );
        }
        afterId = next;
      }
      return const ProviderProbeResult(
        ok: false,
        message: 'Anthropic model list exceeded the page limit.',
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        try {
          await _dio.post<Map<String, dynamic>>(
            _url(creds),
            cancelToken: cancelToken,
            data: jsonEncode({
              'model': _connectionProbeModel(creds),
              'max_tokens': 1,
              'messages': [
                {'role': 'user', 'content': 'Hi'},
              ],
            }),
            options: Options(headers: _headers(creds)),
          );
          return const ProviderProbeResult(ok: true);
        } on DioException catch (probeError) {
          final err = await _mapDioError(probeError);
          return FailedProviderProbe(err);
        }
      }
      final err = await _mapDioError(e);
      return FailedProviderProbe(err);
    }
  }

  String _connectionProbeModel(ProviderCredentials creds) {
    final host = Uri.parse(creds.baseUrl).host.toLowerCase();
    // Kimi's Anthropic-shaped endpoint does not remap Claude model aliases.
    // DeepSeek does, so other endpoints retain the inexpensive Claude probe.
    // https://platform.kimi.ai/docs/api/messages.md
    if (host == 'api.moonshot.ai' || host == 'api.moonshot.cn') {
      return 'kimi-k3.1-pro';
    }
    return 'claude-haiku-4-5';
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
    final code = providerErrorCode(body);
    final message = providerErrorMessage(body);
    final error = providerErrorObject(body);
    final kind = switch (status) {
      401 || 403 => LlmErrorKind.authInvalid,
      402 => LlmErrorKind.quotaExceeded,
      400 || 429 when error != null && anthropicQuotaExceeded(error) =>
        LlmErrorKind.quotaExceeded,
      429 => LlmErrorKind.rateLimited,
      400 || 413
          when code == 'invalid_request_error' &&
              anthropicContextLengthExceeded(message) =>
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

  @override
  Map<String, dynamic>? reasoningProbeRawForLevel(ReasoningEffort level) => {
    'thinking': {'type': 'enabled', 'budget_tokens': _thinkingBudget(level)},
  };

  @override
  Map<String, dynamic>? reasoningProbeRawForModelLevel(
    String modelApiName,
    ReasoningEffort level,
  ) => ReasoningProfile.usesClaudeAdaptiveThinking(modelApiName)
      ? _adaptiveThinking(level)
      : reasoningProbeRawForLevel(level);

  @override
  int reasoningProbeMaxOutputTokens(ReasoningEffort level) =>
      _thinkingBudget(level) + 1;

  /// Claude has no image *output* capability — `/v1/messages` only accepts
  /// images as input (vision) and returns text. There is no images endpoint and
  /// no response-modality for images, so image generation/editing is always
  /// false (no probe needed, no heuristic guess).
  @override
  Future<bool?> probeImageGen(
    ProviderCredentials creds,
    String modelApiName,
  ) async => false;

  @override
  Future<bool?> probeImageEdit(
    ProviderCredentials creds,
    String modelApiName, {
    bool? imageGen,
  }) async => false;
}
