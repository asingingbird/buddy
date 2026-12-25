import 'dart:convert';

import '../../../domain/llm/llm.dart';
import '../sse_parser.dart';

// A provider-private preservation event, carried by the existing opaque-block
// event family so ordinary consumers do not mistake it for visible output.
class GeminiPartDelta extends ThinkingBlockDone {
  const GeminiPartDelta(this.part) : super(thinking: '');
  final Map<String, dynamic> part;
}

class GeminiReplayPart extends TextPart {
  const GeminiReplayPart(this.wireParts) : super('');
  final List<Map<String, dynamic>> wireParts;
}

int _streamSequence = 0;

/// Transforms Google Gemini `streamGenerateContent?alt=sse` `data:` payloads
/// (as produced by [parseSseData]) into normalized [LlmStreamEvent]s.
///
/// Each frame is a `GenerateContentResponse` JSON object with `candidates`,
/// each candidate carrying `content.parts` (text, thought, functionCall,
/// inlineData) plus an optional `finishReason`, and a top-level `usageMetadata`.
///
/// Every nested field is narrowed with [asJsonMap]/[asJsonString]/[asJsonNum]
/// rather than a raw `as` cast, so a frame whose shape doesn't match what we
/// expect (an in-flight API change, a gateway wrapping/rewriting the body) is
/// skipped instead of throwing a [TypeError] that would kill the rest of the
/// stream — including whatever valid text already arrived.
Stream<LlmStreamEvent> mapGeminiSse(Stream<String> dataPayloads) async* {
  var usagePrompt = 0;
  var usageCompletion = 0;
  var finish = FinishReason.error;
  // The finish reason Gemini gave, as it named it; null until one comes.
  String? finishName;
  var toolIndex = 0;
  final givenIds = <String>{};
  final streamId = _streamSequence++;

  await for (final payload in dataPayloads) {
    if (payload == '[DONE]') {
      // A gateway's end marker ends a reply Gemini gave no reason for; one
      // it ended early (OTHER and the like) stays so.
      if (finishName == null && finish == FinishReason.error) {
        finish = FinishReason.stop;
      }
      break;
    }

    Map<String, dynamic>? json;
    try {
      json = asJsonMap(jsonDecode(payload));
    } on FormatException {
      json = null;
    }
    if (json == null) continue;
    if (asJsonString(asJsonMap(json['promptFeedback'])?['blockReason']) !=
        null) {
      finish = FinishReason.contentFilter;
    }

    final error = asJsonMap(json['error']);
    if (error != null) {
      yield StreamError(_mapError(error));
      return;
    }

    final usage = asJsonMap(json['usageMetadata']);
    if (usage != null) {
      usagePrompt =
          asJsonNum(usage['promptTokenCount'])?.toInt() ?? usagePrompt;
      if (usage.containsKey('candidatesTokenCount') ||
          usage.containsKey('thoughtsTokenCount')) {
        usageCompletion =
            (asJsonNum(usage['candidatesTokenCount'])?.toInt() ?? 0) +
            (asJsonNum(usage['thoughtsTokenCount'])?.toInt() ?? 0);
      }
    }

    final candidates = json['candidates'];
    if (candidates is! List || candidates.isEmpty) continue;
    final candidate = asJsonMap(candidates.first);
    if (candidate == null) continue;

    final reason = asJsonString(candidate['finishReason']);
    if (reason != null) {
      finish = _mapFinish(reason);
      finishName = reason;
    }

    final content = asJsonMap(candidate['content']);
    final parts = content?['parts'];
    if (parts is! List) continue;

    for (final raw in parts) {
      final part = asJsonMap(raw);
      if (part == null) continue;
      // Signed parts must stay in their original order and shape:
      // https://ai.google.dev/gemini-api/docs/thought-signatures
      yield GeminiPartDelta(part);
      final fnCall = asJsonMap(part['functionCall']);
      if (fnCall != null) {
        // Gemini 3 and later give every call a unique id and ask for it
        // back in its functionResponse (LLM-58 line 5): it is the call's id
        // here, so the adapter can send it. A call without one gets Buddy's.
        final given = asJsonString(fnCall['id']);
        final id = given != null && given.isNotEmpty && givenIds.add(given)
            ? given
            : 'gemini_tool_${streamId}_$toolIndex';
        toolIndex++;
        yield ToolCallStart(id, asJsonString(fnCall['name']) ?? '');
        final args = fnCall['args'];
        if (args != null) yield ToolCallArgsDelta(id, jsonEncode(args));
        yield ToolCallEnd(id);
        continue;
      }

      // Gemini image-output models (responseModalities:['IMAGE']) return
      // generated image bytes as an `inlineData` part — camelCase over SSE,
      // but some gateways rewrite it to `inline_data`, so both are read.
      final inline =
          asJsonMap(part['inlineData']) ?? asJsonMap(part['inline_data']);
      if (inline != null) {
        // Interim thinking images are replayed (including their signatures),
        // but are not final images for the UI or capability probes.
        if (part['thought'] == true) continue;
        final b64 = asJsonString(inline['data']);
        final mime =
            asJsonString(inline['mimeType']) ??
            asJsonString(inline['mime_type']);
        if (b64 != null) {
          try {
            yield ImageDelta(base64Decode(b64), mime ?? 'image/png');
          } on FormatException {
            // Malformed base64 — skip this part rather than kill the stream.
          }
        }
        continue;
      }

      final text = asJsonString(part['text']);
      if (text == null || text.isEmpty) continue;
      // Gemini marks reasoning parts with "thought": true.
      if (part['thought'] == true) {
        yield ReasoningDelta(text);
      } else {
        yield TextDelta(text);
      }
    }
  }

  if (usagePrompt > 0 || usageCompletion > 0) {
    yield UsageReport(usagePrompt, usageCompletion);
  }
  // A reply Gemini ended early with no error (OTHER, LANGUAGE,
  // MALFORMED_RESPONSE and the like) is cut off, and so is a stream that
  // closed before any finish reason: Chat's and the Workshop's replies end
  // Stopped, and every other reader gets the provider's server error, or
  // the network error for the early close (owner, 2026-11-30, TR-51 A).
  yield StreamDone(
    finish,
    cutOffBy: finish != FinishReason.error
        ? null
        : finishName == null
        ? const LlmError(
            LlmErrorKind.network,
            'Gemini stream ended before its finish reason.',
          )
        : LlmError(
            LlmErrorKind.server,
            'Gemini ended the reply early: $finishName.',
            providerCode: finishName,
          ),
  );
}

FinishReason _mapFinish(String reason) => switch (reason) {
  'STOP' => FinishReason.stop,
  'MAX_TOKENS' || 'CONTINUATION' => FinishReason.length,
  'SAFETY' ||
  'BLOCKLIST' ||
  'PROHIBITED_CONTENT' ||
  'RECITATION' ||
  'SPII' ||
  'IMAGE_SAFETY' ||
  'IMAGE_PROHIBITED_CONTENT' ||
  'IMAGE_RECITATION' ||
  'ESCALATION' => FinishReason.contentFilter,
  'MALFORMED_FUNCTION_CALL' ||
  'PUP_LIMITED_DISABLED' ||
  'LANGUAGE' ||
  'UNEXPECTED_TOOL_CALL' ||
  'MISSING_THOUGHT_SIGNATURE' ||
  'TOO_MANY_TOOL_CALLS' ||
  'MALFORMED_RESPONSE' ||
  'IMAGE_OTHER' ||
  'NO_IMAGE' ||
  'OTHER' => FinishReason.error,
  _ => FinishReason.unknown,
};

/// Google's invalid-key HTTP 400 uses ErrorInfo, not the display message.
bool geminiInvalidApiKey(Map<String, dynamic> error) {
  final details = error['details'];
  return (details is List &&
          details.any(
            (detail) => asJsonMap(detail)?['reason'] == 'API_KEY_INVALID',
          )) ||
      (asJsonString(error['message'])?.contains('API_KEY_INVALID') ?? false);
}

/// Whether an INVALID_ARGUMENT [message] says the request is over the
/// model's context: it names tokens ("The input token count (…) exceeds the
/// maximum number of tokens allowed (…)"). One that names the output limit
/// ("…has a maxOutputTokens value of 100000 but the supported range is…")
/// is not: a smaller Max output is its remedy, not a shorter chat, as for
/// vLLM's (LLM-21, LLM-51 line 1). Shared by the HTTP error and the stream's
/// error frame.
bool geminiContextLengthExceeded(String message) {
  final lower = message.toLowerCase();
  if (!lower.contains('token')) return false;
  return !lower.replaceAll(RegExp(r'[\s_]'), '').contains('outputtoken');
}

LlmError _mapError(Map<String, dynamic> err) {
  final status = err['status']?.toString() ?? '';
  final code = (err['code'] as num?)?.toInt();
  final message = err['message']?.toString() ?? 'Gemini error';
  if (geminiInvalidApiKey(err)) {
    return LlmError(LlmErrorKind.authInvalid, message, httpStatus: code);
  }
  final kind = switch (status) {
    'UNAUTHENTICATED' => LlmErrorKind.authInvalid,
    'PERMISSION_DENIED' => LlmErrorKind.authInvalid,
    'RESOURCE_EXHAUSTED' => LlmErrorKind.rateLimited,
    'INVALID_ARGUMENT' when geminiContextLengthExceeded(message) =>
      LlmErrorKind.contextLengthExceeded,
    'INVALID_ARGUMENT' => LlmErrorKind.badRequest,
    'UNAVAILABLE' => LlmErrorKind.server,
    _ => switch (code) {
      401 || 403 => LlmErrorKind.authInvalid,
      429 => LlmErrorKind.rateLimited,
      final int c when c >= 500 => LlmErrorKind.server,
      _ => LlmErrorKind.unknown,
    },
  };
  return LlmError(kind, message, httpStatus: code, providerCode: status);
}
