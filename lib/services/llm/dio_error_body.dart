import 'dart:convert';
import 'dart:io' show HttpDate, HttpException;

import 'package:dio/dio.dart';

const _aDay = 24 * 60 * 60;

/// Retry-After, delta-seconds or an HTTP date, as the provider asks: never
/// below zero, and not capped here, so a caller sees a long wait for what it
/// is (Translate fails a batch asked to wait over a minute; LLM-48 line 2).
/// LlmService caps its own one replay's wait.
Duration? dioRetryAfter(DioException error) {
  final value = error.response?.headers.value('retry-after');
  if (value == null) return null;
  Duration delay;
  final seconds = int.tryParse(value.trim());
  if (seconds != null) {
    // A day at most, which no rule tells from longer: a wildly large value
    // would overflow Duration.
    delay = Duration(seconds: seconds > _aDay ? _aDay : seconds);
  } else {
    try {
      delay = HttpDate.parse(value).difference(DateTime.now().toUtc());
    } on HttpException {
      return null;
    }
  }
  return delay < Duration.zero ? Duration.zero : delay;
}

/// The error object of a provider's JSON error body: `{"error":{…}}`, or the
/// body itself when it is flat (`{"message":…,"code":…}`). Null if not JSON.
Map<Object?, Object?>? providerErrorObject(String body) {
  try {
    final envelope = jsonDecode(body);
    if (envelope is! Map) return null;
    final error = envelope['error'];
    return error is Map ? error : envelope;
  } on FormatException {
    return null;
  }
}

/// Preserve machine-readable failure identity while displaying only its message.
String? providerErrorCode(String body) {
  final error = providerErrorObject(body);
  return (error?['status'] ?? error?['code'] ?? error?['type'])?.toString();
}

String providerErrorMessage(String body) => _extractMessageField(body) ?? body;

/// Extracts the human-readable error body from a [DioException].
///
/// For non-streaming requests dio has already decoded `response.data` (a Map or
/// String). For streaming requests (`ResponseType.stream`) a non-2xx response
/// arrives as an unread [ResponseBody]; its bytes must be drained to recover the
/// provider's JSON error (which carries details like the real `max_tokens` cap).
///
/// Returns the most specific message found, falling back to `e.message`. Never
/// throws — body extraction is best-effort.
/// Set [preserveDetails] when classification needs structured fields before
/// choosing a human-readable message (for example Gemini's ErrorInfo reason).
Future<String> extractDioErrorBody(
  DioException e, {
  bool preserveDetails = false,
}) async {
  final data = e.response?.data;
  String? body;
  if (data is ResponseBody) {
    try {
      final chunks = <int>[];
      await for (final c in data.stream) {
        chunks.addAll(c);
      }
      body = utf8.decode(chunks, allowMalformed: true);
    } catch (_) {
      body = null;
    }
  } else if (data is String) {
    body = data;
  } else if (data is Map || data is List) {
    body = jsonEncode(data);
  }
  if (body != null && body.trim().isNotEmpty) {
    if (preserveDetails) return body;
    final parsed = _extractMessageField(body);
    return parsed ?? body;
  }
  return e.message ?? 'network error';
}

/// Pulls the message out of common provider error envelopes, e.g.
/// `{"error":{"message":"..."}}` (OpenAI/Anthropic) or
/// `{"error":{"message":"...","status":"..."}}` (Gemini). Returns null if the
/// body isn't JSON or has no recognizable message field, so the caller can fall
/// back to the raw body.
String? _extractMessageField(String body) {
  try {
    final json = jsonDecode(body);
    if (json is Map<String, dynamic>) {
      final error = json['error'];
      if (error is Map<String, dynamic>) {
        final msg = error['message'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
      if (error is String && error.isNotEmpty) return error;
      final msg = json['message'];
      if (msg is String && msg.isNotEmpty) return msg;
    }
  } catch (_) {
    // not JSON
  }
  return null;
}

/// Three-way classification of a 400/422 from an images endpoint — the core of
/// the robust empty-prompt image-capability probe. [msg] must be lower-cased.
/// Only reaches here for 400/422 (404/auth/rate/server are handled upstream).
///   false = no image route / does not exist / a bare INVALID_ARGUMENT that
///           names no field (e.g. gemini-3.5-flash — not image-capable)
///   true  = an explicit PROMPT-field rejection — the ONLY reliable positive on
///           this gateway (the backend parsed far enough to validate `prompt`)
///   null  = AMBIGUOUS — the Vertex "input cannot be empty" that names the
///           `input` field, which gemini CHAT (gemini-2.5-pro) and gemini IMAGE
///           (gemini-3-pro-image) models BOTH return identically. Resolved by a
///           higher layer (model-id heuristic / the /images/edits 2xx signal).
///
/// Designed to MINIMIZE false positives: a wrong "true" enables an image button
/// that then fails, which is the worst outcome.
bool? classifyImagesError(String msg) {
  final m = msg.replaceAll('invalid_request_error', ' ');

  // 1. No image route at all. litellm couldn't resolve a provider for this
  //    model id (e.g. an open model a gateway routes to its own backend). Both
  //    substrings required so it can't collide with a legitimate param error.
  if (m.contains('llm provider not provided') &&
      m.contains('you passed model=')) {
    return false;
  }

  // 2. Model unknown to the backend that owns the images route.
  if (m.contains('does not exist') || m.contains('no such model')) {
    return false;
  }

  // 3. Explicitly says the model/modality is unsupported for images.
  if (m.contains('does not support') ||
      m.contains('not support') ||
      m.contains('unsupported') ||
      m.contains('not an image') ||
      m.contains('not capable') ||
      m.contains('multi-modal output is not supported')) {
    return false;
  }

  // 4. The ONLY reliable positive: an explicit PROMPT-field rejection. A real
  //    image-generation route parses the request far enough to validate the
  //    `prompt` field specifically. Crucially this does NOT include the generic
  //    Vertex "input cannot be empty", which gemini CHAT models also return.
  if (m.contains("invalid 'prompt'") ||
      m.contains("'prompt': empty string") ||
      m.contains('expected a string with minimum length 1')) {
    return true;
  }

  // 5. The Vertex "model input cannot be empty" names the `input` field but is
  //    returned IDENTICALLY by gemini chat (gemini-2.5-pro, NOT image) and
  //    gemini image models — genuinely ambiguous, so undetermined. Resolved by
  //    the model-id heuristic / the /images/edits 2xx accept signal.
  if (m.contains('input cannot be empty') || m.contains('input is empty')) {
    return null;
  }

  // 6. A bare INVALID_ARGUMENT / "invalid argument" that names NO recognizable
  //    field is what a NON-image model returns on these endpoints (verified:
  //    gemini-3.5-flash 400s with exactly this on both empty AND valid prompts,
  //    while a real image model returns either an image or a field-specific
  //    error). Treat it as a definite "no" — not undetermined.
  if (m.contains('invalid argument') || m.contains('invalid_argument')) {
    return false;
  }

  // 7. Anything else unrecognized → undetermined. Never asserts capability.
  return null;
}

/// True when a model id itself advertises image OUTPUT, used as a last-resort
/// cheap signal to promote an ambiguous (null) image-gen probe to true. The
/// gateway's error bodies cannot separate a Gemini image model from a Gemini
/// chat model, but their ids can (`gemini-3-pro-image-preview`, `gpt-image-2`).
///
/// Matches the token `image` only at a word/segment boundary so it never fires
/// on unrelated ids (e.g. a vision-INPUT model like `llama-3.2-90b-vision` has
/// no "image" token; "imagen" is matched explicitly for Google Imagen).
bool modelIdSuggestsImage(String modelApiName) {
  final id = modelApiName.toLowerCase();
  return RegExp(r'(^|[-_/])image([-_/]|$)').hasMatch(id) ||
      id.contains('imagen') ||
      id.contains('nano-banana');
}
