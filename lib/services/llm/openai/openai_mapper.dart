import 'dart:convert';

import '../../../domain/llm/llm.dart';
import '../sse_parser.dart';

/// Transforms OpenAI Chat Completions SSE `data:` payloads (as produced by
/// [parseSseData]) into normalized [LlmStreamEvent]s. Pure + synchronous-friendly
/// so it can be tested against recorded fixtures without HTTP.
///
/// Every nested field is narrowed with the [asJsonMap]/[asJsonString]/
/// [asJsonNum] helpers rather than a raw `as` cast: a gateway quirk, an
/// in-flight API change, or a genuinely malformed frame can put an unexpected
/// shape (a string, a list, `null`) where an object was expected, and a hard
/// cast there throws mid-stream and kills the whole turn. A frame this mapper
/// cannot make sense of is skipped instead — the rest of the stream still gets
/// a chance to produce a usable reply.
Stream<LlmStreamEvent> mapOpenAiSse(Stream<String> dataPayloads) async* {
  // Per-index accumulated tool-call state, keyed by the streaming `index`
  // field. Vanilla OpenAI always puts a call's `id` AND `function.name` in
  // the SAME delta that first introduces it, but some OpenAI-compatible
  // gateways/proxies split them across separate deltas for the same index —
  // treating "id and name both present in one delta" as the only trigger for
  // [ToolCallStart] silently drops the call name (or the whole call) when a
  // backend splits them differently. So each field is buffered by index
  // until BOTH are known; any argument chunks that arrive before that point
  // are buffered too and flushed the moment [ToolCallStart] fires, instead of
  // being dropped.
  final pendingId = <Object, String>{};
  final pendingName = <Object, String>{};
  final startedId = <Object, String>{}; // index -> the id ToolCallStart used
  final argsBuffer = <Object, StringBuffer>{};
  // A call's `extra_content`, from whichever of its deltas carry it, given
  // with its ToolCallEnd to go back on the call (LLM-57).
  final extraContent = <Object, Map<String, dynamic>>{};
  var usagePrompt = 0;
  var usageCompletion = 0;
  var finish = FinishReason.error;
  var refused = false;

  await for (final payload in dataPayloads) {
    if (payload == '[DONE]') {
      if (finish == FinishReason.error) finish = FinishReason.stop;
      break;
    }

    Map<String, dynamic>? json;
    try {
      json = asJsonMap(jsonDecode(payload));
    } on FormatException {
      json = null;
    }
    if (json == null) continue;

    final error = asJsonMap(json['error']);
    if (error != null) {
      yield StreamError(_mapError(error));
      return;
    }

    final usage = asJsonMap(json['usage']);
    if (usage != null) {
      usagePrompt = asJsonNum(usage['prompt_tokens'])?.toInt() ?? usagePrompt;
      usageCompletion =
          asJsonNum(usage['completion_tokens'])?.toInt() ?? usageCompletion;
    }

    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) continue;
    final choice = asJsonMap(choices.first);
    if (choice == null) continue;
    final delta = asJsonMap(choice['delta']);

    final reason = asJsonString(choice['finish_reason']);
    if (reason != null) finish = _mapFinish(reason);

    if (delta == null) continue;

    final reasoning = delta['reasoning'] ?? delta['reasoning_content'];
    if (reasoning is String && reasoning.isNotEmpty) {
      yield ReasoningDelta(reasoning);
    }

    final content = delta['content'];
    if (content is String && content.isNotEmpty) {
      yield TextDelta(content);
    } else if (content is List) {
      // Mistral's reasoning stream sends `content` as a list of chunks while
      // it thinks and in the frame that turns to the answer (a closing
      // ThinkChunk plus the first TextChunk), then plain strings
      // (docs.mistral.ai/capabilities/reasoning, "Streaming").
      for (final chunk in content.map(asJsonMap)) {
        switch (asJsonString(chunk?['type'])) {
          case 'text':
            final text = asJsonString(chunk?['text']);
            if (text != null && text.isNotEmpty) yield TextDelta(text);
          case 'thinking':
            final thinking = chunk?['thinking'];
            for (final inner in thinking is List ? thinking : const []) {
              final text = asJsonString(asJsonMap(inner)?['text']);
              if (text != null && text.isNotEmpty) yield ReasoningDelta(text);
            }
        }
      }
    }
    final refusal = asJsonString(delta['refusal']);
    if (refusal != null && refusal.isNotEmpty) {
      refused = true;
      yield TextDelta(refusal);
    }

    final toolCalls = delta['tool_calls'];
    if (toolCalls is List) {
      for (final raw in toolCalls) {
        final tc = asJsonMap(raw);
        if (tc == null) continue;
        final index =
            asJsonNum(tc['index'])?.toInt() ?? asJsonString(tc['id']) ?? 0;
        final fn = asJsonMap(tc['function']);
        final name = asJsonString(fn?['name']);
        final id = asJsonString(tc['id']);
        if (id != null) pendingId[index] = id;
        if (name != null) pendingName[index] = name;
        final extra = asJsonMap(tc['extra_content']);
        if (extra != null) {
          extraContent[index] = {...?extraContent[index], ...extra};
        }

        final args = asJsonString(fn?['arguments']);
        if (args != null && args.isNotEmpty) {
          final startedIdForIndex = startedId[index];
          if (startedIdForIndex != null) {
            yield ToolCallArgsDelta(startedIdForIndex, args);
          } else {
            // Neither id nor name (or only one) is known yet for this call —
            // buffer the chunk rather than drop it; it is flushed the moment
            // ToolCallStart fires below.
            (argsBuffer[index] ??= StringBuffer()).write(args);
          }
        }

        if (!startedId.containsKey(index)) {
          final resolvedId = pendingId[index];
          final resolvedName = pendingName[index];
          if (resolvedId != null && resolvedName != null) {
            startedId[index] = resolvedId;
            yield ToolCallStart(resolvedId, resolvedName);
            final buffered = argsBuffer.remove(index);
            if (buffered != null && buffered.isNotEmpty) {
              yield ToolCallArgsDelta(resolvedId, buffered.toString());
            }
          }
        }
      }
    }
  }

  // Fallback for a call whose id or name (but not both) never arrived by the
  // time the stream ended: still surface it — with an empty name if that's
  // the only piece missing — rather than silently dropping the whole call
  // and its buffered argument text.
  for (final index in {...pendingId.keys, ...pendingName.keys}) {
    if (startedId.containsKey(index)) continue;
    final id = pendingId[index] ?? '$index';
    startedId[index] = id;
    yield ToolCallStart(id, pendingName[index] ?? '');
    final buffered = argsBuffer.remove(index);
    if (buffered != null && buffered.isNotEmpty) {
      yield ToolCallArgsDelta(id, buffered.toString());
    }
  }

  for (final MapEntry(key: index, value: id) in startedId.entries) {
    yield ToolCallEnd(id, extraContent: extraContent[index]);
  }
  if (usagePrompt > 0 || usageCompletion > 0) {
    yield UsageReport(usagePrompt, usageCompletion);
  }
  final end = refused ? FinishReason.contentFilter : finish;
  // Closed with neither a finish reason nor [DONE]: cut off. Chat's and the
  // Workshop's replies end Stopped; every other reader gets this network
  // error (owner, 2026-11-30, TR-51 A). A finish reason Buddy doesn't know
  // (a local server's own) is a finished reply (UNC-82).
  yield StreamDone(
    end,
    cutOffBy: end == FinishReason.error
        ? const LlmError(
            LlmErrorKind.network,
            'Stream ended before its finish reason.',
          )
        : null,
  );
}

FinishReason _mapFinish(String reason) => switch (reason) {
  'stop' => FinishReason.stop,
  'length' => FinishReason.length,
  'tool_calls' => FinishReason.toolCalls,
  'content_filter' => FinishReason.contentFilter,
  _ => FinishReason.unknown,
};

/// Whether an OpenAI-compatible error object reports a prompt too long for the
/// model's context window. OpenAI sends the `context_length_exceeded` code;
/// local servers send only the numeric code 400, llama.cpp naming the overflow
/// in `type` and vLLM only in its message. vLLM's refusal of an output cap the
/// window can't hold also names the "maximum context length", but a smaller
/// cap is its remedy, so only wordings that blame the prompt match. vLLM
/// 0.18–0.31 words both cases alike ("you requested O output tokens and your
/// prompt contains P input tokens"), and says "at least P" when it stopped
/// counting once the prompt passed the window less O: the prompt alone then
/// fills the window but for the output tokens, so a shorter chat is the remedy.
/// Keep the same recognition for HTTP rejection and an in-stream error frame.
bool openAiContextLengthExceeded(Map<Object?, Object?> error) {
  if (error['code'] == 'context_length_exceeded' ||
      error['type'] == 'context_length_exceeded' ||
      error['type'] == 'exceed_context_size_error') {
    return true;
  }
  final message = error['message'];
  if (message is! String) return false;
  final lower = message.toLowerCase();
  return const [
    // llama.cpp before the `exceed_context_size_error` type.
    'exceeds the available context size',
    // vLLM, newest wording first.
    'however, your prompt contains',
    'your prompt contains at least',
    "exceeds model's maximum context length",
    'please reduce the length of the input messages',
    'tokens in the messages, please reduce the length of the messages',
  ].any(lower.contains);
}

/// Whether an OpenAI-compatible error object reports used-up credit, spend or
/// usage limits rather than throttling. OpenAI sends these as 429 with the
/// umbrella type `insufficient_quota` and one of the billing codes, and says
/// retrying them won't restore access (platform error-codes guide); Kimi
/// sends its 429 `exceeded_current_quota_error` for an empty balance or token
/// quota ("Top up your account", platform.kimi.ai error list; LLM-47 line
/// 2). Keep the same recognition for HTTP rejection and an in-stream error
/// frame.
bool openAiQuotaExceeded(Map<Object?, Object?> error) =>
    error['type'] == 'insufficient_quota' ||
    error['type'] == 'exceeded_current_quota_error' ||
    const {
      'insufficient_quota',
      'credit_balance_exhausted',
      'organization_spend_limit_exceeded',
      'project_spend_limit_exceeded',
      'organization_usage_limit_exceeded',
    }.contains(error['code']);

LlmError _mapError(Map<String, dynamic> err) {
  final code = err['code']?.toString() ?? err['type']?.toString() ?? '';
  final message = err['message']?.toString() ?? 'OpenAI error';
  final kind = switch (code) {
    _ when openAiContextLengthExceeded(err) =>
      LlmErrorKind.contextLengthExceeded,
    'invalid_api_key' || 'invalid_request_error' when code.contains('key') =>
      LlmErrorKind.authInvalid,
    'rate_limit_exceeded' => LlmErrorKind.rateLimited,
    'overloaded_error' ||
    'overloaded' ||
    'server_overloaded' => LlmErrorKind.server,
    _ when openAiQuotaExceeded(err) => LlmErrorKind.quotaExceeded,
    'content_filter' => LlmErrorKind.contentFiltered,
    _ => LlmErrorKind.unknown,
  };
  return LlmError(kind, message, providerCode: code);
}
