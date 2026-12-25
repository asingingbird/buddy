enum LlmErrorKind {
  contextLengthExceeded,
  authMissing,
  authInvalid,
  rateLimited,
  quotaExceeded,
  contentFiltered,
  badRequest,
  network,
  timeout,
  server,

  /// The request was cancelled locally (e.g. the user hit Stop) before a
  /// response arrived — CONTROL FLOW, not a provider failure. Distinct from
  /// [unknown] so a caller can recognize "this stream ended because we asked
  /// it to" and skip presenting it as an error, instead of surfacing an
  /// opaque "unknown provider error" for what was actually an intentional
  /// cancellation.
  cancelled,
  unknown,
}

class LlmError implements Exception {
  const LlmError(
    this.kind,
    this.message, {
    this.httpStatus,
    this.retryAfter,
    this.providerCode,
  });

  final LlmErrorKind kind;
  final String message;
  final int? httpStatus;
  final Duration? retryAfter;
  final String? providerCode;

  /// Only provider throttling/overload failures qualify for automatic replay;
  /// used-up credit or quota (often a 429 too) never comes back by retrying.
  bool get isOverloaded =>
      kind != LlmErrorKind.contextLengthExceeded &&
      kind != LlmErrorKind.cancelled &&
      kind != LlmErrorKind.quotaExceeded &&
      (httpStatus == 429 ||
          httpStatus == 529 ||
          const {
            'overloaded_error',
            'overloaded',
            'server_overloaded',
            'rate_limit_exceeded',
            'rate_limit_error',
            'RESOURCE_EXHAUSTED',
            'UNAVAILABLE',
          }.contains(providerCode));

  bool get isRetriable => switch (kind) {
    LlmErrorKind.rateLimited ||
    LlmErrorKind.server ||
    LlmErrorKind.timeout ||
    LlmErrorKind.network => true,
    _ => false,
  };

  @override
  String toString() => 'LlmError(${kind.name}, $message, http: $httpStatus)';
}
