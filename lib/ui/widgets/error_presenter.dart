import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../core/storage_full.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/llm_error.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/api_client.dart'
    show
        baseUrlWebPageCode,
        isUntrustedCertificate,
        proxyErrorCodePrefix,
        proxyLlmError,
        untrustedCertificateCode,
        untrustedCertificateError;
import '../../services/llm/rejected_parameter.dart'
    show namesAccountVerification;
import '../../services/models/mirror/mirror_resolver.dart'
    show ChecksumMismatch, DownloadSizeMismatch;
import '../../services/models/model_install_failure.dart';
import '../../services/network/proxy_tunnel.dart';
import '../../services/notification/notification_service.dart' show NoticeText;
import '../../services/ocr/ocr_errors.dart';
import '../../services/weather/tool_service_failure.dart';
import '../app_icons.dart';
import '../tokens.dart';

/// Whose advice an error that says what to do gets: Chat's (start a new
/// chat), a Call or Workshop session's (start a new session, their own New
/// session; owner, 2026-11-18, XC-68.2 A), or a tool's (a model that handles
/// longer text). Every place that shows an error names its own: there is no
/// default, so no place outside Chat gives Chat's advice by omission (owner,
/// 2026-11-19, FAMILY-ADVICE A; test/r86_error_place_test.dart lists them).
enum ErrorContext { chat, session, tool }

/// Whether [error] is the connection failing: a socket error, or the
/// connection closing before a response was whole (Dart's HttpException, as
/// a model download's stream passes it on; SPEECH-45 line 3). A redirect
/// loop is the server's doing, not the connection's.
bool _isConnectionError(Object? error) =>
    error is SocketException ||
    (error is HttpException && error is! RedirectException);

/// The red line of a model's answer that ended early, read by a card that
/// keeps a [FinishReason] (the OCR tool's, a Translate text card's): thinking
/// that used the output limit before any answer, the output limit, or the
/// provider's safety filter; null for any other end. One sentence for one
/// cause in every tool (owner, 2026-11-28, TR-49.5 A).
String? cutOffReplyText(
  AppLocalizations l10n,
  FinishReason? reason, {
  required bool thinkingUsedOutputLimit,
}) => switch (reason) {
  FinishReason.length when thinkingUsedOutputLimit =>
    l10n.chatThinkingUsedOutputLimit,
  FinishReason.length => l10n.chatReplyLimit,
  FinishReason.contentFilter => l10n.chatReplySafety,
  _ => null,
};

/// Turns any error (LlmError, DioException, TimeoutException, SocketException,
/// app exception, or string) into a concise, localized human-friendly sentence.
String describeError(
  AppLocalizations l10n,
  Object? error, {
  required ErrorContext context,
}) => describeErrorNotice(l10n, error, context: context).message;

/// [describeError]'s sentence, with the toast's short text where the sentence
/// is long: a notice raised from [error] saves the sentence and its toast says
/// the short text (owner, 2026-11-13).
NoticeText describeErrorNotice(
  AppLocalizations l10n,
  Object? error, {
  required ErrorContext context,
}) {
  NoticeText whole(String message) => (message: message, summary: null);
  if (error == null) return whole(l10n.errorGeneral);
  // The wrong bytes or the wrong size: either way the download is damaged
  // (SPEECH-38.9 A; owner, 2026-11-25, SPEECH-50 line 2 A). The toast says
  // only that; the copy kept in Notifications names the setting where
  // another mirror is chosen (owner, 2026-12-01, BD-SPEECH-57.1 C).
  if (error is ChecksumMismatch || error is DownloadSizeMismatch) {
    return (
      message: l10n.errorDownloadDamagedMirror,
      summary: l10n.errorDownloadDamaged,
    );
  }
  // Review 2026-11-23: both read as a picture with no text before.
  if (error is OcrUnreadableImageException) {
    return whole(l10n.translateErrorUnreadable);
  }
  if (error is OcrUnavailableException) {
    return whole(l10n.ocrErrorOcrUnavailable);
  }
  if (error is ModelInstallFailure) {
    return whole(switch (error.storageKind) {
      ModelStorageFailureKind.full => l10n.errorStorageFull,
      ModelStorageFailureKind.notWritable => l10n.errorStorageNotWritable,
      null => l10n.errorGeneral,
    });
  }
  // A save that found the storage full, a call's, a chat's or any other:
  // the cause and what to do, where it read "Something went wrong." (owner,
  // 2026-11-30, CALL-58 B).
  if (isStorageFull(error)) return whole(l10n.errorStorageFull);
  if (error is ToolServiceFailure) {
    return describeErrorNotice(l10n, error.cause, context: context);
  }
  if (error is EndpointSecurityException) {
    return switch (error.reason) {
      EndpointSecurityReason.embeddedCredentials => (
        message: l10n.endpointCredentialsRefused,
        summary: l10n.endpointCredentialsRefusedShort,
      ),
      EndpointSecurityReason.insecureTransport => whole(
        l10n.endpointInsecureRefused,
      ),
    };
  }
  AppLog.error('ui', 'request failed', error);
  // A request the user's proxy couldn't make names the proxy, whatever was
  // asked of it: the provider wasn't reached (owner, 2026-11-26).
  if (proxyFailureNotice(l10n, error) case final notice?) return notice;
  if (error is LlmError) {
    if (error.providerCode == 'endpoint_redirect') {
      return (
        message: l10n.endpointRedirectRefused(error.message),
        summary: l10n.endpointRedirectRefusedShort,
      );
    }
    // A certificate this device doesn't trust, in every place alike (owner,
    // 2026-11-30, LLM-58.1 A).
    if (error.providerCode == untrustedCertificateCode) {
      return whole(l10n.errorCertificateUntrusted);
    }
    return switch (error.kind) {
      LlmErrorKind.authMissing => whole(l10n.errorAuthMissing),
      // A 400 or 403 that asks for organization or account verification:
      // the provider account is the fix, not the key or the model's
      // settings, said in Draw's words for it (owner, 2026-11-30, LLM-55 A).
      LlmErrorKind.badRequest || LlmErrorKind.authInvalid
          when (error.httpStatus == 400 || error.httpStatus == 403) &&
              namesAccountVerification(error.message) =>
        whole(l10n.drawAccessDenied),
      // A 403 refuses the request, which a valid key gets too (a model the
      // key can't use, a region the provider doesn't serve, a gateway's
      // block page); a 401 rejects the key (owner, 2026-11-30, LLM-58.3 A).
      LlmErrorKind.authInvalid when error.httpStatus == 403 => whole(
        l10n.errorForbidden,
      ),
      LlmErrorKind.authInvalid => whole(l10n.errorAuth),
      LlmErrorKind.quotaExceeded => whole(l10n.errorQuota),
      LlmErrorKind.rateLimited => whole(l10n.errorRateLimit),
      LlmErrorKind.network => whole(l10n.errorNetwork),
      LlmErrorKind.timeout => whole(l10n.errorTimeout),
      LlmErrorKind.server => whole(l10n.errorServer),
      LlmErrorKind.cancelled => whole(''),
      LlmErrorKind.contextLengthExceeded => whole(switch (context) {
        ErrorContext.chat => l10n.chatErrorContextTooLong,
        ErrorContext.session => l10n.sessionErrorContextTooLong,
        ErrorContext.tool => l10n.toolErrorContextLength,
      }),
      LlmErrorKind.badRequest when error.providerCode == 'invalid_base_url' =>
        whole(l10n.providerBaseUrlInvalid),
      // The address answered with a web page, not the provider's API
      // (owner, 2026-11-30, LLM-58.2 A).
      LlmErrorKind.badRequest when error.providerCode == baseUrlWebPageCode =>
        whole(l10n.providerBaseUrlWebPage),
      LlmErrorKind.badRequest
          when error.providerCode == 'stt_auto_detect_unsupported' =>
        whole(l10n.voiceAutoDetectUnsupported),
      LlmErrorKind.badRequest when error.message == 'provider not found' =>
        whole(l10n.chatProviderNotFound),
      LlmErrorKind.badRequest when error.message == 'model not found' => whole(
        l10n.chatModelNotFound,
      ),
      // LlmService's stop when the model kept asking for tools in the round
      // that allows none: Chat stores it as its own marker; elsewhere (the
      // Workshop) it arrives as this error.
      LlmErrorKind.badRequest when error.message == 'chat.finish:toolLimit' =>
        whole(l10n.chatToolRoundLimit),
      LlmErrorKind.badRequest => whole(l10n.errorBadRequest),
      LlmErrorKind.contentFiltered => whole(l10n.errorContentFiltered),
      _ => whole(l10n.errorGeneral),
    };
  }
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return whole(l10n.errorTimeout);
      case DioExceptionType.connectionError:
        return whole(l10n.errorNetwork);
      case DioExceptionType.badResponse:
        final code = error.response?.statusCode;
        return whole(
          code == null ? l10n.errorGeneral : l10n.errorHttpStatus(code),
        );
      case DioExceptionType.cancel:
        return whole('');
      case DioExceptionType.badCertificate:
      case DioExceptionType.unknown:
        if (isUntrustedCertificate(error)) {
          return whole(l10n.errorCertificateUntrusted);
        }
        if (_isConnectionError(error.error)) return whole(l10n.errorNetwork);
        if (error.error is TimeoutException) return whole(l10n.errorTimeout);
        return whole(l10n.errorGeneral);
    }
  }
  if (isUntrustedCertificate(error)) {
    return whole(l10n.errorCertificateUntrusted);
  }
  if (_isConnectionError(error)) return whole(l10n.errorNetwork);
  if (error is TimeoutException) return whole(l10n.errorTimeout);
  return whole(l10n.errorGeneral);
}

/// What went wrong at the user's proxy, when [error] is a request it
/// couldn't make: a [ProxyException] (bare or wrapped) or the [LlmError] an
/// adapter or a stored error made of one.
({ProxyFailureKind kind, String address})? proxyFailureOf(Object? error) {
  if (error is LlmError) {
    final code = error.providerCode;
    if (code == null || !code.startsWith(proxyErrorCodePrefix)) return null;
    final kind = ProxyFailureKind.values
        .asNameMap()[code.substring(proxyErrorCodePrefix.length)];
    return kind == null ? null : (kind: kind, address: error.message);
  }
  final proxy = proxyExceptionIn(error);
  return proxy == null ? null : (kind: proxy.kind, address: proxy.proxy);
}

/// The notice a request the user's proxy couldn't make raises, naming the
/// proxy and where to fix it, or null when [error] is no proxy failure: for
/// the places whose own sentence would blame the server, the service, the
/// page or the connection (owner, 2026-11-27, SET-51.7 A).
NoticeText? proxyFailureNotice(AppLocalizations l10n, Object? error) {
  final failure = proxyFailureOf(error);
  if (failure == null) return null;
  return (
    message: l10n.proxyErrorRemedy(
      proxyProblemText(l10n, failure.kind, failure.address),
    ),
    summary: l10n.proxyErrorShort,
  );
}

/// A word's recording that couldn't play, before it played or while it
/// played (Lookup, Saved words, Call's pronunciation panel): the proxy's
/// notice when the proxy failed, else "Couldn't play pronunciation. Check
/// your connection." (owner, 2026-11-27, SET-51.7 A).
NoticeText wordRecordingFailureNotice(AppLocalizations l10n, Object error) =>
    proxyFailureNotice(l10n, error) ??
    (message: l10n.toolsDictionaryAudioFailed, summary: null);

/// One sentence on what the proxy at [address] did.
String proxyProblemText(
  AppLocalizations l10n,
  ProxyFailureKind kind,
  String address,
) => switch (kind) {
  ProxyFailureKind.unreachable => l10n.proxyProblemUnreachable(address),
  ProxyFailureKind.authRequired => l10n.proxyProblemAuthRequired(address),
  ProxyFailureKind.authFailed => l10n.proxyProblemAuthFailed(address),
  ProxyFailureKind.refused => l10n.proxyProblemRefused(address),
  ProxyFailureKind.protocol => l10n.proxyProblemProtocol(address),
  ProxyFailureKind.noAnswer => l10n.proxyProblemNoAnswer(address),
};

const _storedErrorPrefix = 'buddy.error:1:';

/// Store the cause, not the UI language; retain details for diagnostics, not UI copy.
String storeError(Object error) {
  if (error is ToolServiceFailure) return storeError(error.cause);
  // Stored as the LlmError that names the proxy, or the certificate, so it
  // reads the same later.
  if (error is! LlmError) {
    if (proxyLlmError(error) case final proxy?) return storeError(proxy);
    if (untrustedCertificateError(error) case final certificate?) {
      return storeError(certificate);
    }
  }
  AppLog.error('ui', 'request failed', error);
  final Map<String, Object?> cause;
  if (error is LlmError) {
    cause = {
      'type': 'llm',
      'kind': error.kind.name,
      'message': error.message,
      'httpStatus': error.httpStatus,
      'providerCode': error.providerCode,
    };
  } else if (error is DioException) {
    cause = {
      'type': 'dio',
      'kind': error.type.name,
      'httpStatus': error.response?.statusCode,
      'socket': _isConnectionError(error.error),
      'timeout': error.error is TimeoutException,
    };
  } else if (error is EndpointSecurityException) {
    cause = {'type': 'endpoint', 'kind': error.reason.name};
  } else if (error is OcrUnreadableImageException) {
    cause = {'type': 'ocr', 'kind': 'unreadable'};
  } else if (error is OcrUnavailableException) {
    cause = {'type': 'ocr', 'kind': 'unavailable'};
  } else if (isStorageFull(error)) {
    // An unknown cause to a build that predates the mark, so it reads
    // "Something went wrong." there rather than the stored text (CALL-58 B).
    cause = {'type': 'unknown', 'storage': 'full'};
  } else {
    cause = {
      'type': _isConnectionError(error)
          ? 'network'
          : error is TimeoutException
          ? 'timeout'
          : 'unknown',
    };
  }
  return '$_storedErrorPrefix${jsonEncode(cause)}';
}

/// Legacy sentences and unknown future formats retain their original detail.
/// A stored cause gets [context]'s advice, as [describeError] gives it.
String presentStoredError(
  AppLocalizations l10n,
  String error, {
  required ErrorContext context,
}) {
  if (!error.startsWith(_storedErrorPrefix)) return error;
  try {
    final cause = jsonDecode(error.substring(_storedErrorPrefix.length));
    if (cause is! Map<String, dynamic>) return error;
    final Object decoded;
    switch (cause['type']) {
      case 'llm':
        final kind = LlmErrorKind.values
            .where((value) => value.name == cause['kind'])
            .firstOrNull;
        if (kind == null || cause['message'] is! String) return error;
        decoded = LlmError(
          kind,
          cause['message'] as String,
          httpStatus: cause['httpStatus'] as int?,
          providerCode: cause['providerCode'] as String?,
        );
      case 'dio':
        final kind = DioExceptionType.values
            .where((value) => value.name == cause['kind'])
            .firstOrNull;
        if (kind == null) return error;
        final request = RequestOptions(path: '');
        decoded = DioException(
          requestOptions: request,
          type: kind,
          response: cause['httpStatus'] == null
              ? null
              : Response(
                  requestOptions: request,
                  statusCode: cause['httpStatus'] as int,
                ),
          error: cause['socket'] == true
              ? const SocketException('')
              : cause['timeout'] == true
              ? TimeoutException('')
              : null,
        );
      case 'endpoint':
        return switch (cause['kind']) {
          'embeddedCredentials' => l10n.endpointCredentialsRefused,
          'insecureTransport' => l10n.endpointInsecureRefused,
          _ => error,
        };
      // A picture OCR couldn't read, or on-device OCR unable to run, as
      // describeError words them (XC-69.5).
      case 'ocr':
        return switch (cause['kind']) {
          'unreadable' => l10n.translateErrorUnreadable,
          'unavailable' => l10n.ocrErrorOcrUnavailable,
          _ => error,
        };
      case 'network':
        decoded = const SocketException('');
      case 'timeout':
        decoded = TimeoutException('');
      case 'unknown' when cause['storage'] == 'full':
        return l10n.errorStorageFull;
      case 'unknown':
        decoded = const LlmError(LlmErrorKind.unknown, '');
      default:
        return error;
    }
    return describeError(l10n, decoded, context: context);
  } on FormatException {
    return error;
  } on TypeError {
    return error;
  }
}

/// A standardized error panel widget with an optional Retry button,
/// used across all tools and cards when an operation fails.
class SharedErrorPanel extends StatelessWidget {
  const SharedErrorPanel({
    super.key,
    required this.error,
    this.onRetry,
    this.icon,
    required this.errorContext,
  });

  final Object error;
  final VoidCallback? onRetry;
  final IconData? icon;

  /// Whose advice an error that isn't a sentence yet gets ([describeError]).
  final ErrorContext errorContext;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final message = error is String
        ? error as String
        : describeError(l10n, error, context: errorContext);
    if (message.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon ?? AppIcons.statusErrorOutline,
              color: theme.colorScheme.error,
              size: 32,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: AppSpacing.md),
              FilledButton.tonal(
                onPressed: onRetry,
                child: Text(l10n.actionRetry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
