import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/log.dart';
import '../../domain/llm/llm.dart';
import '../llm/api_client.dart'
    show
        providerRedirectError,
        proxyLlmError,
        untrustedCertificateError,
        webPageAnswer;
import '../llm/dio_error_body.dart';
import '../llm/google/gemini_mapper.dart' show geminiInvalidApiKey;
import '../llm/openai/openai_mapper.dart' show openAiQuotaExceeded;
import '../llm/rejected_parameter.dart' show namesAccountVerification;

/// Only image HTTP responses can supply the separately identified explanation.
class ImageProviderError extends LlmError {
  const ImageProviderError(
    super.kind,
    super.message, {
    super.httpStatus,
    super.providerCode,
    this.providerDetails,
  });

  final String? providerDetails;
}

enum ImageRefusalKind { moderation, access, size }

/// HTTP status alone cannot distinguish moderation, permissions and bad input.
ImageRefusalKind? imageRefusalKind(LlmError error) {
  // Refused for a key the request never carried: the key is missing, as
  // Chat says (owner, 2026-11-30, SET-57.9 A), not the model's access.
  if (error.kind == LlmErrorKind.authMissing) return null;
  final text = '${error.providerCode ?? ''} ${error.message}'.toLowerCase();
  if (error.kind == LlmErrorKind.contentFiltered ||
      RegExp(
        r'content[_ -]policy|moderation[_ -]blocked|safety[_ -](?:system|filter|block)|prohibited[_ -]content|responsible[_ -]ai|prompt.{0,30}(?:rejected|blocked).{0,30}(?:safety|policy)',
      ).hasMatch(text)) {
    return ImageRefusalKind.moderation;
  }
  if (RegExp(
        r'invalid[_ -](?:api[_ -])?key|api key.{0,20}(?:invalid|incorrect)|unauthenticated',
      ).hasMatch(text) ||
      error.httpStatus == 401) {
    return null;
  }
  if (error.httpStatus == 403 ||
      namesAccountVerification(text) ||
      RegExp(
        r'permission[_ -]denied|access[_ -]denied|(?:no|not have|do not have).{0,20}access.{0,20}model',
      ).hasMatch(text)) {
    return ImageRefusalKind.access;
  }
  if (RegExp(
    r'(?:invalid|unsupported|not supported).{0,25}(?:size|dimension|resolution)|(?:size|dimension|resolution).{0,35}(?:invalid|unsupported|not supported|must be|must match)',
  ).hasMatch(text)) {
    return ImageRefusalKind.size;
  }
  return null;
}

/// Never render an envelope dump. Only recognizable provider prose is eligible.
String? safeImageProviderDetails(
  String input, {
  Iterable<String> secrets = const [],
}) {
  var text = input.trim();
  if (text.isEmpty ||
      text.startsWith('draw:') ||
      text == 'No image in response' ||
      RegExp(
        r'<\s*(?:!doctype|/?[a-z][\w:-]*(?:\s|/?>))',
        caseSensitive: false,
      ).hasMatch(text)) {
    return null;
  }
  text = text.replaceFirst(RegExp(r'^\d{3}:\s*'), '');
  try {
    final json = jsonDecode(text);
    if (json is Map || json is List) {
      final message = providerErrorMessage(text);
      if (message == text) return null;
      text = message.trim();
      // Do not recursively display a second encoded envelope.
      if (text.startsWith('{') || text.startsWith('[')) return null;
    }
  } on FormatException {
    if (text.startsWith('{') || text.startsWith('[')) return null;
  }
  for (final secret in secrets) {
    if (secret.isNotEmpty) text = text.replaceAll(secret, '[redacted]');
  }
  text = text
      .replaceAll(
        RegExp(
          r'\b(?:sk-[A-Za-z0-9_-]+|AIza[A-Za-z0-9_-]+|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)\b',
        ),
        '[redacted]',
      )
      .replaceAll(
        RegExp(r'\bBearer\s+[^\s,;"<>]+', caseSensitive: false),
        'Bearer [redacted]',
      )
      .replaceAllMapped(
        RegExp(
          r'''((?:api[_ -]?key|access[_ -]?token|refresh[_ -]?token|authorization|password|secret)\s*[=:]\s*["']?)[^\s,;"'<>]+''',
          caseSensitive: false,
        ),
        (match) => '${match[1]}[redacted]',
      );
  return text.isEmpty ? null : text.substring(0, text.length.clamp(0, 4096));
}

/// Headers that name a route, model, region or trace, never a credential,
/// although "portkey" contains "key". Any other header whose name holds a
/// credential word stays redacted, so an unlisted Portkey header fails closed.
const _routingHeaders = {
  'x-portkey-provider',
  'x-portkey-azure-model-name',
  'x-portkey-azure-api-version',
  'x-portkey-azure-resource-name',
  'x-portkey-azure-deployment-id',
  'x-portkey-aws-region',
  'x-portkey-vertex-region',
  'x-portkey-vertex-project-id',
  'x-portkey-trace-id',
  'x-debug',
};

Iterable<String> _headerSecrets(Map<String, String> headers) sync* {
  for (final entry in headers.entries) {
    final name = entry.key.toLowerCase();
    if (_routingHeaders.contains(name)) continue;
    if (RegExp(r'authorization|key|token|secret|password').hasMatch(name)) {
      yield entry.value;
      // Authorization may be echoed without its scheme in provider prose.
      if (name.contains('authorization')) {
        yield entry.value.replaceFirst(RegExp(r'^\S+\s+'), '');
      }
    }
  }
}

/// The JSON object a Draw request's [response] holds. Draw asks dio for
/// any answer (`post<Object?>`), not a typed one, whose cast fails without
/// the response, so a web page where the API should answer read "Network
/// error. Check your connection.": a web page fails here keeping its
/// response, for [mapImageProviderError] to read its content type as
/// Chat's adapters do (owner, 2026-12-01, LLM-58.14 A). Any other 2xx
/// answer that isn't a JSON object (plain text such as "OK", a JSON list)
/// keeps it too, so the card says "Something went wrong." with what the
/// server sent under Provider details, as Test connection reads such an
/// answer, not that the connection failed (owner, 2026-12-01, BD2-LLM-58.14
/// B).
Map<String, dynamic>? imageAnswerJson(Response<Object?> response) =>
    switch (response.data) {
      final Map<String, dynamic>? json => json,
      final other => throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: 'not a JSON object (${other.runtimeType})',
      ),
    };

Future<LlmError> mapImageProviderError(
  DioException error,
  ProviderCredentials credentials,
) async {
  if (proxyLlmError(error) case final proxy?) return proxy;
  final redirect = providerRedirectError(error);
  if (redirect != null) return redirect;
  if (error.type == DioExceptionType.cancel) {
    return const LlmError(LlmErrorKind.cancelled, '');
  }
  // The shown error carries no transport text (REG-150), so the debug log
  // records why the request failed: dio's own description and the cause's
  // type only, never the body, headers or URL, which may carry credentials.
  final cause = error.error;
  final message = error.message;
  AppLog.warn(
    'image',
    'request failed: ${error.type.name}'
        '${cause == null ? '' : ' (${cause.runtimeType})'}'
        '${message == null ? '' : ': $message'}',
  );
  // A certificate this device doesn't trust, as Chat names it (owner,
  // 2026-11-30, LLM-58.1 A).
  if (untrustedCertificateError(error) case final certificate?) {
    return certificate;
  }
  final status = error.response?.statusCode;
  // An answer that is a web page, not the provider's API, says so, as in
  // Test connection and Chat ([imageAnswerJson]); a refusal's own page
  // keeps its status's sentence, as there.
  if (error.response case final answer?
      when status != null && status >= 200 && status < 300) {
    if (webPageAnswer(answer) case final page?) return page;
  }
  // Do not let extraction's transport-message fallback acquire body provenance.
  final body = await extractDioErrorBody(
    DioException(
      requestOptions: error.requestOptions,
      response: error.response,
      message: '',
    ),
    preserveDetails: true,
  );
  final details = error.response?.data == null
      ? null
      : safeImageProviderDetails(
          body,
          secrets: [
            credentials.apiKey,
            ..._headerSecrets(credentials.extraHeaders),
          ],
        );
  Map<String, dynamic>? providerError;
  try {
    final envelope = jsonDecode(body);
    if (envelope is Map<String, dynamic>) {
      providerError = envelope['error'] is Map<String, dynamic>
          ? envelope['error'] as Map<String, dynamic>
          : envelope;
    }
  } on FormatException {
    // Plain provider prose is eligible, but has no structured error identity.
  }
  final kind = switch (status) {
    // Refused for a key the request never carried (a key-less provider):
    // the key is missing, not wrong (owner, 2026-11-30, SET-57.9 A).
    401 || 403 when !credentials.hasKey => LlmErrorKind.authMissing,
    _
        when RegExp(
              r'invalid[_ -](?:api[_ -])?key|api key.{0,20}(?:invalid|incorrect)|unauthenticated',
              caseSensitive: false,
            ).hasMatch('${providerErrorCode(body) ?? ''} ${details ?? ''}') ||
            (providerError != null && geminiInvalidApiKey(providerError)) =>
      LlmErrorKind.authInvalid,
    401 => LlmErrorKind.authInvalid,
    // OpenRouter's "Insufficient credits" on the chat route it serves images on.
    402 => LlmErrorKind.quotaExceeded,
    403 || 400 || 404 || 422 => LlmErrorKind.badRequest,
    408 => LlmErrorKind.timeout,
    // A used-up balance or quota, which waiting won't bring back, read as
    // Chat reads the same reply (LLM-42; owner, 2026-11-30, DRAW-50.1 A).
    429 when providerError != null && openAiQuotaExceeded(providerError) =>
      LlmErrorKind.quotaExceeded,
    429 => LlmErrorKind.rateLimited,
    _
        when error.type == DioExceptionType.connectionTimeout ||
            error.type == DioExceptionType.receiveTimeout ||
            error.type == DioExceptionType.sendTimeout =>
      LlmErrorKind.timeout,
    _ when status != null && status >= 500 => LlmErrorKind.server,
    // The server answered, so the connection works: a body limit's 413 (the
    // references go at full size), 405, 409 or 415 refuses this request.
    _ when status != null && status >= 400 => LlmErrorKind.badRequest,
    _ when status != null => LlmErrorKind.unknown,
    _ => LlmErrorKind.network,
  };
  final result = ImageProviderError(
    kind,
    details ?? '',
    httpStatus: status,
    providerCode: providerErrorCode(body),
    providerDetails: details,
  );
  return imageRefusalKind(result) == ImageRefusalKind.moderation
      ? ImageProviderError(
          LlmErrorKind.contentFiltered,
          result.message,
          httpStatus: status,
          providerCode: result.providerCode,
          providerDetails: result.providerDetails,
        )
      : result;
}
