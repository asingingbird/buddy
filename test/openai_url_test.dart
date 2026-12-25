import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Captures the request URL without hitting the network.
class _CapturingInterceptor extends Interceptor {
  String? capturedPath;
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    capturedPath = options.uri.toString();
    handler.reject(
      DioException(requestOptions: options, message: 'intercepted'),
    );
  }
}

void main() {
  test(
    'probe URL does not duplicate /v1 when baseUrl already ends in /v1',
    () async {
      final interceptor = _CapturingInterceptor();
      final dio = Dio()..interceptors.add(interceptor);
      final adapter = OpenAiAdapter(
        dio: dio,
        kind: ProviderKind.openAiCompatible,
      );

      await adapter.probe(
        const ProviderCredentials(
          apiKey: 'k',
          baseUrl: 'https://gateway.example.com/v1/',
        ),
      );

      expect(interceptor.capturedPath, 'https://gateway.example.com/v1/models');
    },
  );

  test('probe URL appends /v1 when baseUrl has no version segment', () async {
    final interceptor = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(interceptor);
    final adapter = OpenAiAdapter(dio: dio);

    await adapter.probe(
      const ProviderCredentials(apiKey: 'k', baseUrl: 'https://api.openai.com'),
    );

    expect(interceptor.capturedPath, 'https://api.openai.com/v1/models');
  });

  test('auto-detects existing version segments (v1beta, v2, nested)', () async {
    Future<String?> probePath(String baseUrl) async {
      final interceptor = _CapturingInterceptor();
      final dio = Dio()..interceptors.add(interceptor);
      final adapter = OpenAiAdapter(
        dio: dio,
        kind: ProviderKind.openAiCompatible,
      );
      await adapter.probe(ProviderCredentials(apiKey: 'k', baseUrl: baseUrl));
      return interceptor.capturedPath;
    }

    expect(
      await probePath('https://host/v1beta'),
      'https://host/v1beta/models',
    );
    expect(await probePath('https://host/v2/'), 'https://host/v2/models');
    expect(
      await probePath('https://host/openai/v1'),
      'https://host/openai/v1/models',
    );
    expect(await probePath('https://host'), 'https://host/v1/models');
  });
}
