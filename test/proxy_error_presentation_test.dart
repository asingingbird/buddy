// A request the user's proxy couldn't make says so, naming the proxy,
// wherever it surfaces (owner, 2026-11-26): not "Network error".
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

DioException _dioFailure(ProxyException cause) => DioException.connectionError(
  requestOptions: RequestOptions(path: 'https://api.example.test/v1'),
  reason: cause.message,
  error: cause,
);

void main() {
  late AppLocalizations en;
  late AppLocalizations zh;
  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
    zh = await AppLocalizations.delegate.load(const Locale('zh'));
  });

  final unreachable = ProxyException(
    ProxyFailureKind.unreachable,
    '127.0.0.1:7890',
  );
  const unreachableText =
      "Can't reach the proxy at 127.0.0.1:7890. Check it in Settings → "
      'Network, or turn the proxy off there.';

  test('every wrapper a proxy failure arrives in names the proxy', () {
    for (final error in <Object>[
      unreachable,
      _dioFailure(unreachable),
      WebSocketChannelException.from(unreachable),
      ToolServiceFailure(_dioFailure(unreachable)),
      proxyLlmError(_dioFailure(unreachable))!,
    ]) {
      final notice = describeErrorNotice(en, error, context: ErrorContext.chat);
      expect(notice.message, unreachableText, reason: '$error');
      expect(notice.summary, "Can't connect through the proxy");
    }
  });

  test('each way a proxy fails has its own sentence, in both languages', () {
    String say(AppLocalizations l10n, ProxyFailureKind kind) => describeError(
      l10n,
      _dioFailure(ProxyException(kind, '[::1]:1080')),
      context: ErrorContext.tool,
    );
    expect(
      say(en, ProxyFailureKind.authRequired),
      startsWith('The proxy at [::1]:1080 needs a username and password.'),
    );
    expect(
      say(en, ProxyFailureKind.authFailed),
      startsWith('The proxy at [::1]:1080 refused the username or password.'),
    );
    expect(
      say(en, ProxyFailureKind.refused),
      startsWith("The proxy at [::1]:1080 couldn't connect onward"),
    );
    expect(
      say(en, ProxyFailureKind.protocol),
      startsWith("What answered at [::1]:1080 isn't a proxy"),
    );
    expect(
      say(zh, ProxyFailureKind.unreachable),
      '无法连接代理 [::1]:1080。请在“设置 → 网络”中检查，或在那里关闭代理。',
    );
  });

  // SET-51.8 B (owner, 2026-11-27): a proxy that took the connection and
  // then said nothing points at its type and port.
  test('a proxy that accepted the connection but didn\'t answer', () {
    final silent = ProxyException(ProxyFailureKind.noAnswer, '127.0.0.1:10809');
    expect(
      describeError(en, _dioFailure(silent), context: ErrorContext.chat),
      "The proxy at 127.0.0.1:10809 accepted the connection but didn't "
      'answer. Check its type and port. Check it in Settings → Network, or '
      'turn the proxy off there.',
    );
    expect(
      describeError(zh, silent, context: ErrorContext.chat),
      '代理 127.0.0.1:10809 接受了连接但没有回应。请检查类型和端口。'
      '请在“设置 → 网络”中检查，或在那里关闭代理。',
    );
    expect(
      en.proxyProblemNoAnswer('127.0.0.1:10809'),
      endsWith('Check its type and port.'),
    );
    // Stored, it reads the same later.
    expect(
      presentStoredError(
        en,
        storeError(proxyLlmError(_dioFailure(silent))!),
        context: ErrorContext.chat,
      ),
      startsWith('The proxy at 127.0.0.1:10809 accepted the connection'),
    );
  });

  test('a stored proxy failure reads the same later', () {
    for (final error in <Object>[
      _dioFailure(unreachable),
      unreachable,
      proxyLlmError(unreachable)!,
    ]) {
      final stored = storeError(error);
      expect(
        presentStoredError(en, stored, context: ErrorContext.chat),
        unreachableText,
      );
    }
  });

  test('a plain network error is still a network error', () {
    final plain = DioException.connectionError(
      requestOptions: RequestOptions(path: 'https://api.example.test'),
      reason: 'refused',
    );
    expect(proxyLlmError(plain), isNull);
    expect(
      describeError(en, plain, context: ErrorContext.chat),
      en.errorNetwork,
    );
  });

  test(
    'the language, image and speech adapters say the proxy failed',
    () async {
      final failing = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) => handler.reject(
              DioException.connectionError(
                requestOptions: options,
                reason: unreachable.message,
                error: unreachable,
              ),
            ),
          ),
        );
      const credentials = ProviderCredentials(
        apiKey: 'key',
        baseUrl: 'https://api.example.test/v1',
      );
      for (final adapter in [
        OpenAiAdapter(dio: failing),
        AnthropicAdapter(dio: failing),
        GoogleGenAiAdapter(dio: failing),
      ]) {
        Object? error;
        try {
          final result = await adapter.probe(credentials);
          if (result is FailedProviderProbe) error = result.error;
        } on Object catch (e) {
          error = e;
        }
        expect(error, isA<LlmError>(), reason: '${adapter.runtimeType}');
        expect(
          (error! as LlmError).providerCode,
          'proxy_unreachable',
          reason: '${adapter.runtimeType}',
        );
        expect(
          describeError(en, error, context: ErrorContext.chat),
          unreachableText,
        );
      }
      final image = await mapImageProviderError(
        _dioFailure(unreachable),
        credentials,
      );
      expect(image.providerCode, 'proxy_unreachable');
      expect(
        cloudModelListError('Deepgram', _dioFailure(unreachable)).providerCode,
        'proxy_unreachable',
      );
    },
  );
}
