import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final url in [
    'https://api.example.com/v1',
    'http://localhost:11434/v1',
    'http://127.0.0.1:8080',
    'http://[::1]:8080',
    'https://',
    'not a url',
    'https://[',
    'ftp://example.com',
    'custom+transport:opaque?draft',
  ]) {
    test('accepts safe endpoint $url', () {
      for (final withKey in [true, false]) {
        expect(requireSafeRemoteEndpoint('  $url  ', withKey: withKey), url);
      }
    });
  }

  for (final url in [
    'http://api.example.com',
    'http://192.168.1.2:8080',
    'ws://example.com/socket',
    'https://user:pass@example.com',
    'HTTP:///api.example.com',
    'HTTP:////192.168.1.2:8080',
    'WS:///example.com/socket',
    'HTTPS:///user:pass@example.com',
    'HTTPS:////user@example.com',
    'HTTP:///evil.example/..',
    'HTTP:///evil.example/./..',
    'HTTP:///evil.example/../localhost',
  ]) {
    // With a key: a local network address needs HTTPS too (LAN-HTTP C).
    test('rejects unsafe endpoint $url', () {
      expect(
        () => requireSafeRemoteEndpoint(url, withKey: true),
        throwsFormatException,
      );
    });
  }

  // Each is refused by the endpoint rule itself (EndpointSecurityException),
  // not by a later parse: 'HTTP:///192.168.1.10/v1' reads as a local
  // address once its slashes are repaired, so only the key refuses it, as
  // the plain one (LAN-HTTP C; LLM-58 line 11).
  for (final endpoint in [
    'HTTP:///192.168.1.10/v1',
    'http://192.168.1.10/v1',
    'HTTPS:///user@evil.example',
    'HTTP:///evil.example/..',
    'HTTP:///evil.example/./..',
    'HTTP:///evil.example/../localhost',
  ]) {
    test(
      'credential adapters refuse poisoned saved endpoint $endpoint before dial',
      () async {
        var requests = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests++;
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: <String, Object?>{
                      'data': <Object?>[],
                      'models': <Object?>[],
                    },
                  ),
                );
              },
            ),
          );
        for (final adapter in [
          OpenAiAdapter(dio: dio),
          AnthropicAdapter(dio: dio),
          GoogleGenAiAdapter(dio: dio),
        ]) {
          await expectLater(
            adapter.probe(
              ProviderCredentials(apiKey: 'must-not-leak', baseUrl: endpoint),
            ),
            throwsA(isA<EndpointSecurityException>()),
          );
        }
        expect(requests, 0);
      },
    );
  }
}
