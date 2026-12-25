// What a provider's refusal or a failed connection reads as, in Chat (the
// stored error), Test connection (the probe's error) and Draw (the card),
// through the real adapters, LlmService and the one error presenter; fakes
// only, never a real provider. The owner's answers of 2026-11-30:
//  * SET-57.9 A: a 401 or 403 to a request that carried no key says the key
//    is missing ("Add an API key for this provider in Settings → Providers &
//    models."), not that it was rejected.
//  * LLM-58.3 A: a 403 says the provider refused the request (HTTP 403), the
//    key perhaps lacking access or the region not served; a 401 still says
//    the key was rejected, and Draw keeps its own access sentence.
//  * LLM-55 A: a 400 or 403 that names organization or account verification
//    says Draw's sentence for it, "This model requires additional access or
//    account verification. Check your provider account.", in Chat, Test
//    connection and the tools, also when GPT-6 is refused again after the
//    retry without its reasoning summary.
//  * LLM-58.1 A: a certificate this device doesn't trust reads "The
//    server's security certificate isn't trusted on this device." in Chat,
//    Test connection, the tools, Draw and MCP's Settings row (MCP's own
//    error reaching its certificate case); another TLS failure doesn't.
//  * LLM-58.2 A: a Base URL that answers with a web page reads "This
//    address answered with a web page, not the provider's API. Check the
//    Base URL." in Test connection and as the reply's error, on every kind.
// And of 2026-12-01:
//  * LLM-58.14 A: a Draw card says it too, on every route a picture is
//    asked on.
//  * BD2-LLM-58.14 B: a 2xx answer that is neither JSON nor a web page
//    says "Something went wrong." on a Draw card, as Test connection does,
//    with what the server sent under Provider details.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart' show mcpErrorText;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_provider_error.dart'
    show ImageProviderError;
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart'
    show cloudModelListError;
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/self_signed_cert.dart';

/// A fake provider that answers every request with [status] and [body],
/// keeping each request's headers.
Dio refusing(
  int status,
  Map<String, Object?> body, {
  List<Map<String, dynamic>>? headers,
}) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        headers?.add(options.headers);
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response<Object?>(
              requestOptions: options,
              statusCode: status,
              data: body,
            ),
          ),
          true,
        );
      },
    ),
  );

const _hello = [
  Message(role: Role.user, parts: [TextPart('hello')]),
];

/// What Chat shows for [adapter]'s failure: the turn's error as Chat stores
/// it and reads it back.
Future<String> chatShows(
  AppLocalizations l10n,
  APIClient adapter, {
  required String baseUrl,
  String model = 'm',
  String? key,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final repo = ProviderRepo(db);
  final keys = KeyringSecureKeyStore();
  if (key != null) await keys.write('key', key);
  await repo.upsertProvider(
    ent.Provider(
      id: 'p',
      name: 'p',
      kind: adapter.kind,
      baseUrl: baseUrl,
      keyRef: key == null ? '' : 'key',
    ),
  );
  await repo.upsertModel(
    ent.Model(id: 'm', providerId: 'p', apiName: model, displayName: model),
  );
  final llm = LlmService(
    adapters: {adapter.kind: adapter},
    providers: repo,
    keys: keys,
    attachments: AttachmentStore(db),
  );
  final events = await llm
      .chat(const ChatTurnRequest(modelRef: 'p/m', messages: _hello))
      .toList();
  final error = events.whereType<StreamError>().single.error;
  return presentStoredError(
    l10n,
    storeError(error),
    context: ErrorContext.chat,
  );
}

/// What Test connection shows for [adapter]'s probe.
Future<String> testConnectionShows(
  AppLocalizations l10n,
  APIClient adapter,
  ProviderCredentials creds,
) async {
  final result = await adapter.probe(creds);
  expect(result, isA<FailedProviderProbe>());
  return describeError(
    l10n,
    (result as FailedProviderProbe).error,
    context: ErrorContext.tool,
  );
}

/// What a Draw card shows when [dio] refuses the picture.
Future<String> drawShows(
  AppLocalizations l10n,
  Dio dio,
  ProviderCredentials creds,
) async {
  final events = await OpenAiCompatibleImageBackend(dio: dio)
      .generate(
        const ImageRequest(
          modelRef: 'p/gpt-image-2',
          prompt: 'a cat',
          endpoint: ImageEndpoint.images,
          paramStyle: ImageParamStyle.size,
        ),
        creds,
        cancelToken: CancelToken(),
      )
      .toList();
  final error = events.whereType<ImageGenError>().single.error;
  return drawFailureLabel(l10n, DrawBackendFailure(error))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    group('($lang) SET-57.9 A: no key sent', () {
      // A hosted service added as OpenAI-compatible with its key left
      // empty (Add provider allows it since LAN-HTTP C) answers 401, or
      // 403, for the key it never got.
      const hosted = 'https://openrouter.ai/api/v1';
      final noAuth = {
        'error': {'message': 'No auth credentials found', 'code': 401},
      };
      for (final status in [401, 403]) {
        test('a $status says the key is missing in Test connection', () async {
          final headers = <Map<String, dynamic>>[];
          final shown = await testConnectionShows(
            l10n,
            OpenAiAdapter(
              kind: ProviderKind.openAiCompatible,
              dio: refusing(status, noAuth, headers: headers),
            ),
            const ProviderCredentials(apiKey: '', baseUrl: hosted),
          );
          expect(headers.single.containsKey('Authorization'), isFalse);
          expect(shown, l10n.errorAuthMissing);
        });

        test('a $status says the key is missing in Chat', () async {
          final shown = await chatShows(
            l10n,
            OpenAiAdapter(
              kind: ProviderKind.openAiCompatible,
              dio: refusing(status, noAuth),
            ),
            baseUrl: hosted,
          );
          expect(shown, l10n.errorAuthMissing);
        });

        test('a $status says the key is missing on a Draw card', () async {
          final shown = await drawShows(
            l10n,
            refusing(status, noAuth),
            const ProviderCredentials(apiKey: '', baseUrl: hosted),
          );
          expect(shown, l10n.errorAuthMissing);
        });
      }

      // Auto-detect stops at the refusal, as it did for a rejected key,
      // rather than reading it as an unclear answer about the model.
      test('Auto-detect stops at the missing key', () async {
        final adapter = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: refusing(401, noAuth),
        );
        Object? thrown;
        try {
          await adapter.probeCapabilities(
            const ProviderCredentials(apiKey: '', baseUrl: hosted),
            'm',
            only: ProbeTarget.vision,
          );
        } on Object catch (e) {
          thrown = e;
        }
        expect(thrown, isA<LlmError>());
        expect((thrown! as LlmError).kind, LlmErrorKind.authMissing);
        expect(
          describeError(l10n, thrown, context: ErrorContext.tool),
          l10n.errorAuthMissing,
        );
      });

      test('a key that went and was refused still reads as rejected', () async {
        final invalid = {
          'error': {'message': 'Invalid API key', 'code': 'invalid_api_key'},
        };
        expect(
          await testConnectionShows(
            l10n,
            OpenAiAdapter(
              kind: ProviderKind.openAiCompatible,
              dio: refusing(401, invalid),
            ),
            const ProviderCredentials(apiKey: 'sk-wrong', baseUrl: hosted),
          ),
          l10n.errorAuth,
        );
        expect(
          await chatShows(
            l10n,
            OpenAiAdapter(
              kind: ProviderKind.openAiCompatible,
              dio: refusing(401, invalid),
            ),
            baseUrl: hosted,
            key: 'sk-wrong',
          ),
          l10n.errorAuth,
        );
        expect(
          await drawShows(
            l10n,
            refusing(401, invalid),
            const ProviderCredentials(apiKey: 'sk-wrong', baseUrl: hosted),
          ),
          l10n.errorAuth,
        );
      });
    });

    group('($lang) LLM-58.3 A: a 403', () {
      // OpenAI's 403 for a country, region or territory it doesn't serve
      // (its error-codes guide), which a valid key gets too.
      final region = {
        'error': {
          'message': 'Country, region, or territory not supported',
          'type': 'request_forbidden',
          'code': 'unsupported_country_region_territory',
        },
      };
      final adapters = <String, (APIClient Function(Dio), String)>{
        'OpenAI': ((dio) => OpenAiAdapter(dio: dio), 'https://api.openai.com'),
        'OpenAI-compatible': (
          (dio) => OpenAiAdapter(kind: ProviderKind.openAiCompatible, dio: dio),
          'https://gateway.example.com/v1',
        ),
        'Anthropic': (
          (dio) => AnthropicAdapter(dio: dio),
          'https://api.anthropic.com',
        ),
        'Google GenAI': (
          (dio) => GoogleGenAiAdapter(dio: dio),
          'https://generativelanguage.googleapis.com',
        ),
      };
      for (final MapEntry(key: name, value: (adapter, url))
          in adapters.entries) {
        test('$name: a 403 says the provider refused, in Chat and Test '
            'connection', () async {
          expect(
            await chatShows(
              l10n,
              adapter(refusing(403, region)),
              baseUrl: url,
              key: 'sk-valid',
            ),
            l10n.errorForbidden,
          );
          expect(
            await testConnectionShows(
              l10n,
              adapter(refusing(403, region)),
              ProviderCredentials(apiKey: 'sk-valid', baseUrl: url),
            ),
            l10n.errorForbidden,
          );
        });
        test('$name: a 401 still says the key was rejected', () async {
          expect(
            await chatShows(
              l10n,
              adapter(
                refusing(401, {
                  'error': {'message': 'Incorrect API key provided'},
                }),
              ),
              baseUrl: url,
              key: 'sk-wrong',
            ),
            l10n.errorAuth,
          );
        });
      }

      test('a tool (Translate, Lookup, Scribe) says it too', () {
        const error = LlmError(
          LlmErrorKind.authInvalid,
          'Country, region, or territory not supported',
          httpStatus: 403,
        );
        expect(
          describeError(l10n, error, context: ErrorContext.tool),
          l10n.errorForbidden,
        );
        expect(
          describeError(l10n, error, context: ErrorContext.session),
          l10n.errorForbidden,
        );
      });

      test('a Draw card keeps its own access sentence', () async {
        expect(
          await drawShows(
            l10n,
            refusing(403, region),
            const ProviderCredentials(
              apiKey: 'sk-valid',
              baseUrl: 'https://gateway.example.com/v1',
            ),
          ),
          l10n.drawAccessDenied,
        );
      });
    });

    group('($lang) LLM-55 A: a refusal that asks for account verification', () {
      // OpenAI's 400s for an organization it hasn't verified: a reasoning
      // summary (dyad-sh/dyad#2236) and, in 2025, streaming GPT-5
      // (continuedev/continue#7129).
      Map<String, Object?> unverified(String what, String param) => {
        'error': {
          'message':
              'Your organization must be verified to $what. Please go to: '
              'https://platform.openai.com/settings/organization/general and '
              'click on Verify Organization. If you just verified, it can '
              'take up to 15 minutes for access to propagate.',
          'type': 'invalid_request_error',
          'param': param,
          'code': 'unsupported_value',
        },
      };

      test('GPT-6 refused again after the retry without the summary says '
          "Draw's account-verification sentence in Chat", () async {
        final bodies = <Map<String, dynamic>>[];
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                final body =
                    jsonDecode(options.data as String) as Map<String, dynamic>;
                bodies.add(body);
                final summary = (body['reasoning'] as Map?)?['summary'];
                handler.reject(
                  DioException(
                    requestOptions: options,
                    type: DioExceptionType.badResponse,
                    response: Response<Object?>(
                      requestOptions: options,
                      statusCode: 400,
                      data: summary != null
                          ? unverified(
                              'generate reasoning summaries',
                              'reasoning.summary',
                            )
                          : unverified('stream this model', 'stream'),
                    ),
                  ),
                  true,
                );
              },
            ),
          );
        final shown = await chatShows(
          l10n,
          OpenAiAdapter(dio: dio),
          baseUrl: 'https://api.openai.com',
          model: 'gpt-6',
          key: 'sk-new-account',
        );
        // The retry went without the summary, and was refused for
        // verification again.
        expect(bodies, hasLength(2));
        expect((bodies.first['reasoning'] as Map?)?['summary'], 'auto');
        expect((bodies.last['reasoning'] as Map?)?['summary'], isNull);
        expect(shown, l10n.drawAccessDenied);
      });

      for (final status in [400, 403]) {
        test('a $status naming verification says it in Chat, Test '
            'connection and the tools', () async {
          final body = unverified('use the model gpt-6-pro', 'model');
          expect(
            await chatShows(
              l10n,
              OpenAiAdapter(dio: refusing(status, body)),
              baseUrl: 'https://api.openai.com',
              model: 'gpt-5',
              key: 'sk-new-account',
            ),
            l10n.drawAccessDenied,
          );
          final probe = await testConnectionShows(
            l10n,
            OpenAiAdapter(dio: refusing(status, body)),
            const ProviderCredentials(
              apiKey: 'sk-new-account',
              baseUrl: 'https://api.openai.com',
            ),
          );
          expect(probe, l10n.drawAccessDenied);
          final error = LlmError(
            status == 400 ? LlmErrorKind.badRequest : LlmErrorKind.authInvalid,
            'Your account requires verification before using this model.',
            httpStatus: status,
          );
          for (final context in ErrorContext.values) {
            expect(
              describeError(l10n, error, context: context),
              l10n.drawAccessDenied,
            );
          }
        });
      }

      test('any other 400 keeps the model-settings sentence', () async {
        expect(
          await chatShows(
            l10n,
            OpenAiAdapter(
              dio: refusing(400, {
                'error': {
                  'message': "Invalid value for 'top_logprobs'.",
                  'type': 'invalid_request_error',
                },
              }),
            ),
            baseUrl: 'https://api.openai.com',
            model: 'gpt-5',
            key: 'sk-valid',
          ),
          l10n.errorBadRequest,
        );
      });
    });
  }

  group('LLM-58.1 A: a certificate this device does not trust', () {
    late HttpServer tls;
    late HttpServer plain;
    // The real HttpClient, not flutter_test's, which answers 400 to all.
    final previous = HttpOverrides.current;
    setUpAll(() async {
      final untrusted = selfSignedCertificate();
      tls = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChainBytes(utf8.encode(untrusted.certificate))
          ..usePrivateKeyBytes(utf8.encode(untrusted.privateKey)),
      );
      plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      for (final server in [tls, plain]) {
        server.listen((request) async {
          await request.drain<void>();
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"data":[]}');
          await request.response.close();
        });
      }
    });
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previous);
    tearDownAll(() async {
      await tls.close(force: true);
      await plain.close(force: true);
    });

    String https(HttpServer server) => 'https://127.0.0.1:${server.port}';

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final lang = locale.languageCode;
      final adapters = <String, APIClient Function()>{
        'OpenAI-compatible': () =>
            OpenAiAdapter(kind: ProviderKind.openAiCompatible),
        'Anthropic': AnthropicAdapter.new,
        'Google GenAI': GoogleGenAiAdapter.new,
      };
      for (final MapEntry(key: name, value: adapter) in adapters.entries) {
        test('($lang) $name: Chat and Test connection name the '
            'certificate', () async {
          expect(
            await chatShows(
              l10n,
              adapter(),
              baseUrl: '${https(tls)}/v1',
              key: 'sk-valid',
            ),
            l10n.errorCertificateUntrusted,
          );
          expect(
            await testConnectionShows(
              l10n,
              adapter(),
              ProviderCredentials(
                apiKey: 'sk-valid',
                baseUrl: '${https(tls)}/v1',
              ),
            ),
            l10n.errorCertificateUntrusted,
          );
        });
      }

      test('($lang) a tool (weather, convert, Lookup) names it, now and '
          'when its error is read back', () async {
        Object? failure;
        try {
          await Dio(toolBaseOptions()).get<String>('${https(tls)}/');
        } on DioException catch (e) {
          failure = ToolServiceFailure(e);
        }
        expect(
          describeError(l10n, failure, context: ErrorContext.tool),
          l10n.errorCertificateUntrusted,
        );
        expect(
          presentStoredError(
            l10n,
            storeError(failure!),
            context: ErrorContext.tool,
          ),
          l10n.errorCertificateUntrusted,
        );
      });

      test('($lang) a TLS error that reaches the presenter bare (an '
          'HttpClient of its own) names it too', () {
        expect(
          describeError(
            l10n,
            const HandshakeException(
              'Handshake error in client',
              OSError('CERTIFICATE_VERIFY_FAILED: self signed certificate', 1),
            ),
            context: ErrorContext.tool,
          ),
          l10n.errorCertificateUntrusted,
        );
        expect(
          describeError(
            l10n,
            const HandshakeException('Connection terminated during handshake'),
            context: ErrorContext.tool,
          ),
          l10n.errorGeneral,
        );
      });

      test("($lang) a speech provider's Browse names it", () async {
        DioException? failure;
        try {
          await Dio().get<String>('${https(tls)}/v1/models');
        } on DioException catch (e) {
          failure = e;
        }
        expect(
          describeError(
            l10n,
            cloudModelListError('Deepgram', failure!),
            context: ErrorContext.tool,
          ),
          l10n.errorCertificateUntrusted,
        );
      });

      test('($lang) a Draw card names it', () async {
        final events = await OpenAiCompatibleImageBackend()
            .generate(
              const ImageRequest(
                modelRef: 'p/gpt-image-2',
                prompt: 'a cat',
                endpoint: ImageEndpoint.images,
                paramStyle: ImageParamStyle.size,
              ),
              ProviderCredentials(apiKey: 'sk-valid', baseUrl: https(tls)),
              cancelToken: CancelToken(),
            )
            .toList();
        final error = events.whereType<ImageGenError>().single.error;
        expect(
          drawFailureLabel(l10n, DrawBackendFailure(error)),
          l10n.errorCertificateUntrusted,
        );
      });

      test("($lang) MCP's Settings row names it, and so does the server's "
          'saved status', () async {
        Object? failure;
        try {
          await McpClient('${https(tls)}/mcp').listTools();
        } on Object catch (e) {
          failure = e;
        }
        expect(failure, isA<McpNetworkException>());
        // What the model reads: MCP's own certificate sentence.
        expect(
          (failure! as McpNetworkException).message,
          "The server's certificate isn't valid.",
        );
        expect(mcpErrorText(l10n, failure), l10n.errorCertificateUntrusted);
        expect(
          mcpErrorText(l10n, mcpErrorFromCode(mcpErrorCode(failure))),
          l10n.errorCertificateUntrusted,
        );
      });

      test('($lang) a TLS failure that is no certificate\'s (https to a '
          'plain-HTTP server) is not called one', () async {
        final shown = await testConnectionShows(
          l10n,
          OpenAiAdapter(kind: ProviderKind.openAiCompatible),
          ProviderCredentials(
            apiKey: 'sk-valid',
            baseUrl: '${https(plain)}/v1',
          ),
        );
        expect(shown, isNot(l10n.errorCertificateUntrusted));
        Object? failure;
        try {
          await McpClient('${https(plain)}/mcp').listTools();
        } on Object catch (e) {
          failure = e;
        }
        expect(mcpErrorText(l10n, failure!), l10n.mcpSettingsErrorNetwork);
      });
    }
  });

  group('LLM-58.2 A: an address that answers with a web page', () {
    late HttpServer page;
    final previous = HttpOverrides.current;
    setUpAll(() async {
      // A self-hosted chat UI's address, or a site whose every path
      // answers 200 with its page.
      page = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      page.listen((request) async {
        await request.drain<void>();
        // Its refusal, worded as a page too.
        if (request.uri.path.startsWith('/missing/')) {
          request.response.statusCode = HttpStatus.notFound;
        }
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<!doctype html><html><body><div id="app"></div></body></html>',
        );
        await request.response.close();
      });
    });
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previous);
    tearDownAll(() => page.close(force: true));

    test('the Providers guide names Draw too (LLM-58.14 A)', () {
      String guide(String lang) => File(
        'website/content/$lang/providers.md',
      ).readAsStringSync().replaceAll('\n', ' ');
      expect(
        guide('en'),
        contains(
          'says so in **Test connection**, in the reply and in Draw: *This '
          "address answered with a web page, not the provider's API. Check "
          'the Base URL.*',
        ),
      );
      expect(
        guide('zh'),
        contains('**测试连接**、回复和画图都会说明：“此地址返回的是网页，而不是服务商的 API。'),
      );
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final lang = locale.languageCode;
      final adapters = <String, APIClient Function()>{
        'OpenAI-compatible': () =>
            OpenAiAdapter(kind: ProviderKind.openAiCompatible),
        'Anthropic': AnthropicAdapter.new,
        'Google GenAI': GoogleGenAiAdapter.new,
      };
      test('($lang) only a page is one: by its content type', () {
        Response<Object?> answer(String? type) => Response<Object?>(
          requestOptions: RequestOptions(),
          statusCode: 200,
          headers: Headers.fromMap({
            if (type != null) 'content-type': [type],
          }),
        );
        for (final type in [
          'text/html',
          'text/html; charset=utf-8',
          'TEXT/HTML;charset=UTF-8',
          'application/xhtml+xml',
        ]) {
          expect(
            describeError(
              l10n,
              webPageAnswer(answer(type)),
              context: ErrorContext.tool,
            ),
            l10n.providerBaseUrlWebPage,
            reason: type,
          );
        }
        for (final type in [
          'application/json',
          'text/event-stream; charset=utf-8',
          'text/plain',
          null,
        ]) {
          expect(webPageAnswer(answer(type)), isNull, reason: type);
        }
      });

      // GPT-6 on OpenAI's own kind takes the Responses route: the same.
      test('($lang) OpenAI GPT-6: the reply says it', () async {
        expect(
          await chatShows(
            l10n,
            OpenAiAdapter(),
            baseUrl: 'http://127.0.0.1:${page.port}',
            model: 'gpt-6',
            key: 'sk-valid',
          ),
          l10n.providerBaseUrlWebPage,
        );
      });
      for (final MapEntry(key: name, value: adapter) in adapters.entries) {
        test('($lang) $name: Test connection and the reply say the address '
            'answered with a web page', () async {
          final url = 'http://127.0.0.1:${page.port}';
          expect(
            await testConnectionShows(
              l10n,
              adapter(),
              ProviderCredentials(apiKey: 'sk-valid', baseUrl: url),
            ),
            l10n.providerBaseUrlWebPage,
          );
          expect(
            await chatShows(l10n, adapter(), baseUrl: url, key: 'sk-valid'),
            l10n.providerBaseUrlWebPage,
          );
        });
      }

      // LLM-58.14 A: Draw says it too, on every route a picture is asked
      // on, where its card read "Network error. Check your connection.":
      // a Draw request asks for JSON, and the page failed it before any
      // status was read.
      for (final (name, backend, request) in _drawRoutes) {
        Future<String> drawCard(String url) async {
          final events = await backend()
              .generate(
                request,
                ProviderCredentials(apiKey: 'sk-valid', baseUrl: url),
                cancelToken: CancelToken(),
              )
              .toList();
          final error = events.whereType<ImageGenError>().single.error;
          return drawFailureLabel(l10n, DrawBackendFailure(error))!;
        }

        test('($lang) $name: a Draw card says the address answered with a '
            'web page (LLM-58.14 A)', () async {
          expect(
            await drawCard('http://127.0.0.1:${page.port}'),
            l10n.providerBaseUrlWebPage,
          );
        });

        // Only an answer is read so, as Chat reads it: a refusal's own
        // page (a 404 the server words in HTML) keeps its status's
        // sentence.
        test('($lang) $name: an error page keeps its status', () async {
          expect(
            await drawCard('http://127.0.0.1:${page.port}/missing'),
            l10n.errorBadRequest,
          );
        });
      }
    }
  });

  // BD2-LLM-58.14 B (owner, 2026-12-01): a 2xx answer that is neither JSON
  // nor a web page (plain text such as "OK", or a JSON list) read "Network
  // error. Check your connection." on a Draw card, though the connection
  // worked: Draw kept only a web page's answer. It keeps any such answer
  // now, so the card says "Something went wrong.", as Test connection
  // says, with what the server sent under Provider details, any key
  // removed; a JSON list shows none, as Draw never shows a JSON dump.
  group('BD2-LLM-58.14 B: a 2xx answer that is neither JSON nor a web '
      'page', () {
    late HttpServer server;
    final previous = HttpOverrides.current;
    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        await request.drain<void>();
        final path = request.uri.path;
        if (path.startsWith('/list/')) {
          request.response.headers.contentType = ContentType.json;
          request.response.write('[1, 2]');
        } else {
          request.response.headers.contentType = ContentType.text;
          request.response.write(
            path.startsWith('/echo/') ? 'OK for sk-valid' : 'OK',
          );
        }
        await request.response.close();
      });
    });
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previous);
    tearDownAll(() => server.close(force: true));

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final lang = locale.languageCode;
      String url([String path = '']) => 'http://127.0.0.1:${server.port}$path';

      test(
        '($lang) Test connection says "${l10n.errorGeneral}" for it',
        () async {
          for (final path in ['', '/list']) {
            expect(
              await testConnectionShows(
                l10n,
                OpenAiAdapter(kind: ProviderKind.openAiCompatible),
                ProviderCredentials(apiKey: 'sk-valid', baseUrl: url(path)),
              ),
              l10n.errorGeneral,
              reason: path,
            );
          }
        },
      );

      for (final (name, backend, request) in _drawRoutes) {
        Future<ImageProviderError> drawError(String url) async {
          final events = await backend()
              .generate(
                request,
                ProviderCredentials(apiKey: 'sk-valid', baseUrl: url),
                cancelToken: CancelToken(),
              )
              .toList();
          return events.whereType<ImageGenError>().single.error
              as ImageProviderError;
        }

        test('($lang) $name: the card says "${l10n.errorGeneral}", the '
            "server's text under Provider details", () async {
          for (final (path, details) in [
            ('', 'OK'),
            ('/echo', 'OK for [redacted]'),
            ('/list', null),
          ]) {
            final error = await drawError(url(path));
            expect(
              drawFailureLabel(l10n, DrawBackendFailure(error)),
              l10n.errorGeneral,
              reason: path,
            );
            expect(error.httpStatus, 200, reason: path);
            expect(error.providerDetails, details, reason: path);
          }
        });
      }
    }
  });
}

/// A one-pixel PNG, a picture to edit.
final _reference = ReferenceImage(
  bytes: base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
  ),
  mime: 'image/png',
);

/// Every route a Draw picture is asked on.
final _drawRoutes = <(String, ImageBackend Function(), ImageRequest)>[
  (
    'OpenAI',
    OpenAiImageBackend.new,
    const ImageRequest(modelRef: 'p/gpt-image-2', prompt: 'a cat'),
  ),
  (
    'OpenAI, an edit',
    OpenAiImageBackend.new,
    ImageRequest(
      modelRef: 'p/gpt-image-2',
      prompt: 'a cat',
      references: [_reference],
    ),
  ),
  (
    "OpenAI-compatible's Images route",
    OpenAiCompatibleImageBackend.new,
    const ImageRequest(
      modelRef: 'p/gpt-image-2',
      prompt: 'a cat',
      endpoint: ImageEndpoint.images,
      paramStyle: ImageParamStyle.size,
    ),
  ),
  (
    "OpenAI-compatible's Images route, an edit",
    OpenAiCompatibleImageBackend.new,
    ImageRequest(
      modelRef: 'p/gpt-image-2',
      prompt: 'a cat',
      endpoint: ImageEndpoint.images,
      paramStyle: ImageParamStyle.size,
      references: [_reference],
    ),
  ),
  (
    "OpenAI-compatible's chat route",
    OpenAiCompatibleImageBackend.new,
    const ImageRequest(modelRef: 'p/gemini-3-pro-image', prompt: 'a cat'),
  ),
  (
    'Google GenAI',
    GoogleImageBackend.new,
    const ImageRequest(modelRef: 'p/gemini-3-pro-image', prompt: 'a cat'),
  ),
];
