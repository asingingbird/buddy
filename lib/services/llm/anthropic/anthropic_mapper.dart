import 'dart:convert';

import '../../../domain/llm/llm.dart';
import '../sse_parser.dart';

/// A parsed Anthropic SSE frame: an `event:` type plus its `data:` JSON.
class AnthropicFrame {
  const AnthropicFrame(this.event, this.data);
  final String event;
  final Map<String, dynamic> data;
}

/// Parses Anthropic's typed SSE stream (`event:` + `data:` line pairs) into
/// frames, buffering partial lines across chunks.
///
/// A `data:` line that isn't valid JSON, or decodes to something other than a
/// JSON object (a bare array/number/string — never expected on this wire, but
/// not impossible from a misbehaving proxy), is skipped rather than thrown:
/// one unreadable frame should not abort an otherwise-good stream.
Stream<AnthropicFrame> parseAnthropicSse(Stream<String> chunks) async* {
  final lines = SseLineBuffer();
  String? event;

  await for (final chunk in chunks) {
    for (final raw in lines.add(chunk)) {
      final line = raw.trimRight();
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        final payload = line.substring(5).trim();
        Map<String, dynamic>? json;
        try {
          json = asJsonMap(jsonDecode(payload));
        } on FormatException {
          json = null;
        }
        if (json != null) {
          yield AnthropicFrame(
            event ?? (asJsonString(json['type']) ?? ''),
            json,
          );
        }
      }
    }
  }
  final line = lines.close().trimRight();
  if (line.startsWith('data:')) {
    final payload = line.substring(5).trim();
    try {
      final json = asJsonMap(jsonDecode(payload));
      if (json != null) {
        yield AnthropicFrame(event ?? (asJsonString(json['type']) ?? ''), json);
      }
    } on FormatException {
      // One malformed trailing frame must not abort an otherwise-valid stream.
    }
  }
}

/// Transforms Anthropic Messages SSE frames into normalized [LlmStreamEvent]s.
///
/// Nested fields are narrowed with [asJsonMap]/[asJsonString]/[asJsonNum]
/// rather than a raw `as` cast — a shape mismatch inside an otherwise-decodable
/// frame (proxy rewriting, an in-flight API change) yields the field's default
/// instead of throwing a [TypeError] and killing the rest of the stream.
Stream<LlmStreamEvent> mapAnthropicSse(Stream<AnthropicFrame> frames) async* {
  final blockTypes = <int, String>{};
  final toolIds = <int, String>{};
  // Accumulated per-index state for an in-progress thinking/redacted_thinking
  // block, so the full text + signature (or the redacted opaque data) can be
  // emitted together once `content_block_stop` closes it out. Anthropic
  // requires this block be echoed back VERBATIM ahead of a tool_use block in
  // a continuation — see [ThinkingBlockDone] / [ThinkingPart].
  final thinkingText = <int, StringBuffer>{};
  final thinkingSignature = <int, String>{};
  final thinkingRedactedData = <int, String>{};
  var usagePrompt = 0;
  var usageCompletion = 0;
  var finish = FinishReason.stop;

  await for (final frame in frames) {
    switch (frame.event) {
      case 'message_start':
        final usage = asJsonMap(asJsonMap(frame.data['message'])?['usage']);
        usagePrompt = asJsonNum(usage?['input_tokens'])?.toInt() ?? usagePrompt;

      case 'content_block_start':
        final index = asJsonNum(frame.data['index'])?.toInt() ?? 0;
        final block = asJsonMap(frame.data['content_block']);
        final type = asJsonString(block?['type']) ?? '';
        blockTypes[index] = type;
        if (type == 'tool_use') {
          final id = asJsonString(block?['id']) ?? '$index';
          final name = asJsonString(block?['name']) ?? '';
          toolIds[index] = id;
          yield ToolCallStart(id, name);
        } else if (type == 'thinking') {
          thinkingText[index] = StringBuffer(
            asJsonString(block?['thinking']) ?? '',
          );
          final sig = asJsonString(block?['signature']);
          if (sig != null) thinkingSignature[index] = sig;
        } else if (type == 'redacted_thinking') {
          thinkingRedactedData[index] = asJsonString(block?['data']) ?? '';
        }

      case 'content_block_delta':
        final index = asJsonNum(frame.data['index'])?.toInt() ?? 0;
        final delta = asJsonMap(frame.data['delta']);
        final type = asJsonString(delta?['type']);
        switch (type) {
          case 'text_delta':
            yield TextDelta(asJsonString(delta?['text']) ?? '');
          case 'thinking_delta':
            final chunk = asJsonString(delta?['thinking']) ?? '';
            (thinkingText[index] ??= StringBuffer()).write(chunk);
            yield ReasoningDelta(chunk);
          case 'signature_delta':
            // Arrives just before content_block_stop for a thinking block —
            // may itself be chunked, so append rather than overwrite.
            final sig = asJsonString(delta?['signature']) ?? '';
            thinkingSignature[index] = (thinkingSignature[index] ?? '') + sig;
          case 'input_json_delta':
            yield ToolCallArgsDelta(
              toolIds[index] ?? '$index',
              asJsonString(delta?['partial_json']) ?? '',
            );
        }

      case 'content_block_stop':
        final index = asJsonNum(frame.data['index'])?.toInt() ?? 0;
        final id = toolIds[index];
        if (id != null) yield ToolCallEnd(id);
        if (blockTypes[index] == 'thinking') {
          yield ThinkingBlockDone(
            thinking: (thinkingText[index] ?? StringBuffer()).toString(),
            signature: thinkingSignature[index],
          );
        } else if (blockTypes[index] == 'redacted_thinking') {
          yield ThinkingBlockDone(
            thinking: '',
            redactedData: thinkingRedactedData[index] ?? '',
          );
        }

      case 'message_delta':
        final delta = asJsonMap(frame.data['delta']);
        final reason = asJsonString(delta?['stop_reason']);
        if (reason != null) finish = _mapFinish(reason);
        final usage = asJsonMap(frame.data['usage']);
        usageCompletion =
            asJsonNum(usage?['output_tokens'])?.toInt() ?? usageCompletion;

      case 'message_stop':
        if (usagePrompt > 0 || usageCompletion > 0) {
          yield UsageReport(usagePrompt, usageCompletion);
        }
        yield StreamDone(finish);
        return;

      case 'error':
        final err = asJsonMap(frame.data['error']);
        yield StreamError(_mapError(err ?? const {}));
        return;
    }
  }
  // Closed before message_stop: cut off. Chat's and the Workshop's replies
  // end Stopped; every other reader gets this network error (owner,
  // 2026-11-30, TR-51 A).
  yield const StreamDone(
    FinishReason.error,
    cutOffBy: LlmError(
      LlmErrorKind.network,
      'Stream ended before message_stop.',
    ),
  );
}

FinishReason _mapFinish(String reason) => switch (reason) {
  'end_turn' || 'stop_sequence' => FinishReason.stop,
  'max_tokens' || 'model_context_window_exceeded' => FinishReason.length,
  'refusal' => FinishReason.contentFilter,
  'tool_use' => FinishReason.toolCalls,
  _ => FinishReason.unknown,
};

/// Anthropic's prompt-overflow error names the prompt, not the context window.
/// Keep the same recognition for HTTP rejection and an in-stream error frame.
bool anthropicContextLengthExceeded(String message) {
  final lower = message.toLowerCase();
  return lower.startsWith('prompt is too long:') || lower.contains('context');
}

/// Used-up spend limits do not recover by replaying the same request, nor
/// does Kimi's empty balance or token quota on its Anthropic-shaped endpoint
/// (`exceeded_current_quota_error`, LLM-47 line 2).
bool anthropicQuotaExceeded(Map<dynamic, dynamic> error) {
  final details = error['details'];
  return error['type'] == 'exceeded_current_quota_error' ||
      (details is Map &&
          details['error_code'] == 'enforced_spend_limit_reached') ||
      (error['type'] == 'invalid_request_error' &&
          (error['message']?.toString().startsWith(
                'You have reached your specified',
              ) ??
              false));
}

LlmError _mapError(Map<String, dynamic> err) {
  final type = err['type']?.toString() ?? '';
  final message = err['message']?.toString() ?? 'Anthropic error';
  final kind = switch (type) {
    'authentication_error' => LlmErrorKind.authInvalid,
    _ when anthropicQuotaExceeded(err) => LlmErrorKind.quotaExceeded,
    'rate_limit_error' => LlmErrorKind.rateLimited,
    'billing_error' => LlmErrorKind.quotaExceeded,
    'overloaded_error' => LlmErrorKind.server,
    'invalid_request_error' when anthropicContextLengthExceeded(message) =>
      LlmErrorKind.contextLengthExceeded,
    'invalid_request_error' => LlmErrorKind.badRequest,
    _ => LlmErrorKind.unknown,
  };
  return LlmError(kind, message, providerCode: type);
}
