import 'dart:convert';

import '../../../domain/llm/llm.dart';
import '../sse_parser.dart';

/// Maps Responses SSE data payloads. A terminal response event, not [DONE] or
/// connection EOF, establishes success. Completed reasoning items are preserved
/// for stateless replay; provisional encrypted content is never reused.
/// https://developers.openai.com/api/docs/guides/streaming-responses
Stream<LlmStreamEvent> mapOpenAiResponsesSse(
  Stream<String> dataPayloads,
) async* {
  final calls = <String, _ResponseCall>{};
  final text = <String, StringBuffer>{};
  final reasoningIds = <String>{};
  var refused = false;
  String? responseId;

  Iterable<LlmStreamEvent> emitText(
    String key,
    String value, {
    bool full = false,
    bool reasoning = false,
  }) sync* {
    final buffer = text[key] ??= StringBuffer();
    final delta = full
        ? value.startsWith(buffer.toString())
              ? value.substring(buffer.length)
              : ''
        : value;
    if (delta.isEmpty) return;
    buffer.write(delta);
    yield reasoning ? ReasoningDelta(delta) : TextDelta(delta);
  }

  Iterable<LlmStreamEvent> emitCall(
    String itemId, {
    Map<String, dynamic>? item,
    String? delta,
    String? fullArguments,
    bool done = false,
  }) sync* {
    final call = calls.putIfAbsent(itemId, _ResponseCall.new);
    call.callId ??= asJsonString(item?['call_id']);
    call.name ??= asJsonString(item?['name']);
    if (!call.started && call.callId != null && call.name != null) {
      call.started = true;
      yield ToolCallStart(call.callId!, call.name!, responseItemId: itemId);
      if (call.arguments.isNotEmpty) {
        yield ToolCallArgsDelta(call.callId!, call.arguments.toString());
      }
    }
    final full = fullArguments ?? asJsonString(item?['arguments']);
    final chunk =
        delta ??
        (full != null && full.startsWith(call.arguments.toString())
            ? full.substring(call.arguments.length)
            : '');
    if (chunk.isNotEmpty && !call.ended) {
      call.arguments.write(chunk);
      if (call.started) yield ToolCallArgsDelta(call.callId!, chunk);
    }
    if (done && call.started && !call.ended) {
      call.ended = true;
      yield ToolCallEnd(call.callId!);
    }
  }

  Iterable<LlmStreamEvent> emitItem(Map<String, dynamic> item) sync* {
    final itemId = asJsonString(item['id']);
    if (itemId == null) return;
    switch (asJsonString(item['type'])) {
      case 'reasoning':
        if (reasoningIds.add(itemId)) yield OpenAiReasoningDone(item);
        final summary = item['summary'];
        if (summary is List) {
          for (var i = 0; i < summary.length; i++) {
            final part = asJsonMap(summary[i]);
            final value = asJsonString(part?['text']);
            if (value != null) {
              yield* emitText(
                '$itemId:summary:$i',
                value,
                full: true,
                reasoning: true,
              );
            }
          }
        }
      case 'function_call':
        yield* emitCall(itemId, item: item, done: true);
      case 'message':
        final content = item['content'];
        if (content is! List) return;
        for (var i = 0; i < content.length; i++) {
          final part = asJsonMap(content[i]);
          final refusal = asJsonString(part?['refusal']);
          if (refusal != null) {
            refused = true;
            yield* emitText('$itemId:refusal:$i', refusal, full: true);
          }
          final value = asJsonString(part?['text']);
          if (value != null) {
            yield* emitText('$itemId:text:$i', value, full: true);
          }
        }
    }
  }

  await for (final payload in dataPayloads) {
    if (payload == '[DONE]') break;
    Map<String, dynamic>? event;
    try {
      event = asJsonMap(jsonDecode(payload));
    } on FormatException {
      continue;
    }
    if (event == null) continue;
    final type = asJsonString(event['type']);
    final nestedError = asJsonMap(event['error']);
    if (type == 'error' || (nestedError != null && type == null)) {
      yield StreamError(_responseError(nestedError ?? event));
      yield StreamDone(
        FinishReason.error,
        responseId: responseId,
        responseStatus: 'failed',
      );
      return;
    }
    final response = asJsonMap(event['response']);
    responseId = asJsonString(response?['id']) ?? responseId;
    final itemId = asJsonString(event['item_id']);
    switch (type) {
      case 'response.output_text.delta':
      case 'response.refusal.delta':
      case 'response.reasoning_summary_text.delta':
        final delta = asJsonString(event['delta']);
        if (delta == null || itemId == null) continue;
        final summary = type == 'response.reasoning_summary_text.delta';
        final refusal = type == 'response.refusal.delta';
        final index =
            asJsonNum(
              event[summary ? 'summary_index' : 'content_index'],
            )?.toInt() ??
            0;
        refused |= refusal;
        for (final mapped in emitText(
          '$itemId:${summary
              ? 'summary'
              : refusal
              ? 'refusal'
              : 'text'}:$index',
          delta,
          reasoning: summary,
        )) {
          yield mapped;
        }
      case 'response.output_text.done':
      case 'response.refusal.done':
      case 'response.reasoning_summary_text.done':
        final summary = type == 'response.reasoning_summary_text.done';
        final refusal = type == 'response.refusal.done';
        final value = asJsonString(event[refusal ? 'refusal' : 'text']);
        if (value == null || itemId == null) continue;
        final index =
            asJsonNum(
              event[summary ? 'summary_index' : 'content_index'],
            )?.toInt() ??
            0;
        refused |= refusal;
        for (final mapped in emitText(
          '$itemId:${summary
              ? 'summary'
              : refusal
              ? 'refusal'
              : 'text'}:$index',
          value,
          full: true,
          reasoning: summary,
        )) {
          yield mapped;
        }
      case 'response.output_item.added':
      case 'response.output_item.done':
        final item = asJsonMap(event['item']);
        if (item == null) continue;
        if (type == 'response.output_item.done') {
          for (final mapped in emitItem(item)) {
            yield mapped;
          }
        } else if (asJsonString(item['type']) == 'function_call') {
          final id = asJsonString(item['id']);
          if (id != null) {
            for (final mapped in emitCall(id, item: item)) {
              yield mapped;
            }
          }
        }
      case 'response.function_call_arguments.delta':
        final delta = asJsonString(event['delta']);
        if (itemId != null && delta != null) {
          for (final mapped in emitCall(itemId, delta: delta)) {
            yield mapped;
          }
        }
      case 'response.function_call_arguments.done':
        if (itemId != null) {
          for (final mapped in emitCall(
            itemId,
            fullArguments: asJsonString(event['arguments']),
          )) {
            yield mapped;
          }
        }
      case 'response.completed':
      case 'response.incomplete':
      case 'response.failed':
        if (response == null) {
          yield const StreamError(
            LlmError(
              LlmErrorKind.server,
              'Responses terminal event has no response.',
            ),
          );
          yield StreamDone(FinishReason.error, responseId: responseId);
          return;
        }
        final status =
            asJsonString(response['status']) ??
            (type == 'response.completed'
                ? 'completed'
                : type == 'response.incomplete'
                ? 'incomplete'
                : 'failed');
        final output = response['output'];
        if (output is List) {
          for (final raw in output) {
            final item = asJsonMap(raw);
            if (item != null) {
              for (final mapped in emitItem(item)) {
                yield mapped;
              }
            }
          }
          yield OpenAiOutputDone([
            for (final raw in output)
              if (asJsonMap(raw) case final Map<String, dynamic> item) item,
          ]);
        }
        final usage = asJsonMap(response['usage']);
        if (usage != null) {
          yield UsageReport(
            asJsonNum(usage['input_tokens'])?.toInt() ?? 0,
            asJsonNum(usage['output_tokens'])?.toInt() ?? 0,
          );
        }
        final incomplete = asJsonMap(response['incomplete_details']);
        final error = asJsonMap(response['error']);
        FinishReason finish;
        if (type == 'response.failed' || status == 'failed' || error != null) {
          yield StreamError(
            _responseError(
              error ??
                  const {
                    'code': 'server_error',
                    'message': 'Responses generation failed.',
                  },
            ),
          );
          finish = FinishReason.error;
        } else if (type == 'response.incomplete' || status == 'incomplete') {
          finish = switch (asJsonString(incomplete?['reason'])) {
            'max_output_tokens' || 'max_messages' => FinishReason.length,
            'content_filter' => FinishReason.contentFilter,
            _ => FinishReason.unknown,
          };
        } else if (status != 'completed') {
          yield StreamError(
            LlmError(
              LlmErrorKind.server,
              'Responses ended with status $status.',
            ),
          );
          finish = FinishReason.error;
        } else if (calls.values.any((call) => !call.started || !call.ended)) {
          yield const StreamError(
            LlmError(
              LlmErrorKind.server,
              'Responses ended with an unfinished function call.',
            ),
          );
          finish = FinishReason.error;
        } else {
          finish = refused
              ? FinishReason.contentFilter
              : calls.isNotEmpty
              ? FinishReason.toolCalls
              : FinishReason.stop;
        }
        yield StreamDone(
          finish,
          responseId: responseId,
          responseStatus: status,
          incompleteDetails: incomplete,
        );
        return;
    }
  }
  // Ended before a terminal response event: cut off. Chat's and the
  // Workshop's replies end Stopped (LLM-46 line 2); every other reader gets
  // this network error, as before round 80 (REG-296).
  yield StreamDone(
    FinishReason.error,
    responseId: responseId,
    cutOffBy: const LlmError(
      LlmErrorKind.network,
      'Responses stream ended before a terminal response event.',
    ),
  );
}

class _ResponseCall {
  String? callId;
  String? name;
  final arguments = StringBuffer();
  bool started = false;
  bool ended = false;
}

LlmError _responseError(Map<String, dynamic> error) {
  final code = asJsonString(error['code']) ?? asJsonString(error['type']);
  final kind = switch (code) {
    'context_length_exceeded' => LlmErrorKind.contextLengthExceeded,
    'invalid_api_key' => LlmErrorKind.authInvalid,
    'rate_limit_exceeded' => LlmErrorKind.rateLimited,
    'insufficient_quota' => LlmErrorKind.quotaExceeded,
    'content_filter' => LlmErrorKind.contentFiltered,
    'invalid_request_error' ||
    'invalid_value' ||
    'unsupported_parameter' => LlmErrorKind.badRequest,
    'server_error' ||
    'overloaded_error' ||
    'overloaded' ||
    'server_overloaded' => LlmErrorKind.server,
    _ => LlmErrorKind.unknown,
  };
  return LlmError(
    kind,
    asJsonString(error['message']) ?? 'Responses generation failed.',
    providerCode: code,
  );
}
