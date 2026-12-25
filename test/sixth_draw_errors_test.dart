import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_failure_panel.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/google_image_backend.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const credentials = ProviderCredentials(
  apiKey: 'private-key',
  baseUrl: 'https://example.test',
);

Future<LlmError> mapped(
  Object? data, {
  int? status = 400,
  DioExceptionType type = DioExceptionType.badResponse,
  ProviderCredentials creds = credentials,
}) {
  final options = RequestOptions(path: '/images');
  return mapImageProviderError(
    DioException(
      requestOptions: options,
      type: type,
      message: 'dio diagnostic, not provider prose',
      response: status == null
          ? null
          : Response<Object?>(
              requestOptions: options,
              statusCode: status,
              data: data,
            ),
    ),
    creds,
  );
}

Future<List<ImageGenEvent>> gemini(Map<String, dynamic> body) =>
    GoogleImageBackend(
          dio: Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  handler.resolve(
                    Response<Object?>(
                      requestOptions: options,
                      statusCode: 200,
                      data: body,
                    ),
                  );
                },
              ),
            ),
        )
        .generate(
          const ImageRequest(modelRef: 'p/m', prompt: 'draw'),
          credentials,
          cancelToken: CancelToken(),
        )
        .toList();

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    test(
      'DRAW23 localized invalid-key and model identity ${locale.languageCode}',
      () async {
        final key = await mapped({
          'error': {
            'code': 400,
            'status': 'INVALID_ARGUMENT',
            'message': 'API key not valid. Please pass a valid API key.',
            'details': [
              {'reason': 'API_KEY_INVALID'},
            ],
          },
        });
        expect(key.kind, LlmErrorKind.authInvalid);
        expect(drawFailureLabel(l10n, DrawBackendFailure(key)), l10n.errorAuth);
        final model = await mapped({
          'error': {
            'code': 'model_not_found',
            'message':
                'The model gpt-image-9 does not exist or you do not have access to it.',
          },
        }, status: 404);
        expect(
          drawFailureLabel(l10n, DrawBackendFailure(model)),
          l10n.drawModelUnavailable,
        );
        final endpoint = await mapped({
          'error': {'message': 'Unknown endpoint'},
        }, status: 404);
        expect(endpoint.kind, LlmErrorKind.badRequest);
        expect(
          drawFailureLabel(l10n, DrawBackendFailure(endpoint)),
          l10n.errorBadRequest,
        );
      },
    );

    for (final reason in ['ESCALATION', 'PUP_LIMITED_DISABLED']) {
      test('DRAW24.4 localized $reason ${locale.languageCode}', () async {
        final events = await gemini({
          'candidates': [
            {'finishReason': reason},
          ],
        });
        final error = events.whereType<ImageGenError>().single.error;
        expect(
          error.kind,
          reason == 'ESCALATION'
              ? LlmErrorKind.contentFiltered
              : LlmErrorKind.badRequest,
        );
        expect(
          drawFailureLabel(l10n, DrawBackendFailure(error)),
          reason == 'ESCALATION'
              ? l10n.drawSafetyBlocked
              : l10n.drawProviderBlocked,
        );
      });
    }

    testWidgets(
      'REG150 details require body provenance and remain collapsed ${locale.languageCode}',
      (tester) async {
        final failures = [
          await mapped(null, status: 503),
          await mapped('', status: 503),
          await mapped(ResponseBody.fromString('', 503), status: 503),
          await mapped('<!DOCTYPE html><html>Gateway down</html>', status: 502),
          await mapped({
            'error': {'message': '<b>Gateway down</b>'},
          }, status: 502),
          await mapped(
            null,
            status: null,
            type: DioExceptionType.receiveTimeout,
          ),
          await mapped(
            null,
            status: null,
            type: DioExceptionType.connectionError,
          ),
          const LlmError(LlmErrorKind.authMissing, 'no API key configured'),
        ];
        for (final failure in failures) {
          await tester.pumpWidget(
            l10nHost(
              Scaffold(
                body: DrawFailurePanel(failure: DrawBackendFailure(failure)),
              ),
              locale: locale,
            ),
          );
          expect(find.text(l10n.drawProviderDetails), findsNothing);
          expect(find.byType(SelectableText), findsNothing);
        }
        final failure = await mapped({
          'error': {
            'message': 'Unsupported size 1792x1024; api_key=private-key',
          },
        });
        await tester.pumpWidget(
          l10nHost(
            Scaffold(
              body: DrawFailurePanel(failure: DrawBackendFailure(failure)),
            ),
            locale: locale,
          ),
        );
        expect(find.text(l10n.drawInvalidSize), findsOneWidget);
        expect(find.byType(SelectableText), findsNothing);
        final header = find.byType(ListTile);
        expect(tester.getSize(header).height, 48);
        await tester.tap(find.text(l10n.drawProviderDetails));
        await tester.pumpAndSettle();
        expect(
          find.text('Unsupported size 1792x1024; api_key=[redacted]'),
          findsOneWidget,
        );
        expect(find.textContaining('private-key'), findsNothing);
        final tile = tester.widget<ExpansionTile>(find.byType(ExpansionTile));
        expect((tile.shape! as Border).top.style, BorderStyle.none);
        expect((tile.shape! as Border).bottom.style, BorderStyle.none);
      },
    );
  }

  test(
    'REG158.14 routing/debug values survive; short credentials do not',
    () async {
      final apiKey = await mapped(
        {
          'error': {'message': 'Rejected 7'},
        },
        creds: const ProviderCredentials(
          apiKey: '7',
          baseUrl: 'https://example.test',
        ),
      );
      expect(apiKey.message, 'Rejected [redacted]');
      final authorization = await mapped(
        {
          'error': {'message': 'Rejected Z'},
        },
        creds: const ProviderCredentials(
          apiKey: '',
          baseUrl: 'https://example.test',
          extraHeaders: {'Authorization': 'Bearer Z'},
        ),
      );
      expect(authorization.message, 'Rejected [redacted]');
      for (final header in [
        'Authorization',
        'X-Api-Key',
        'X-Token',
        'X-Secret',
        'X-Password',
      ]) {
        final redacted = await mapped(
          {
            'error': {'message': 'Rejected 7'},
          },
          creds: ProviderCredentials(
            apiKey: '',
            baseUrl: 'https://example.test',
            extraHeaders: {header: '7'},
          ),
        );
        expect(redacted.message, 'Rejected [redacted]');
      }
      final routing = await mapped(
        {
          'error': {
            'message':
                'Invalid size 1792x1024 for gpt-image-1 via openai; sk-patternsecret Bearer hidden api_key=abc password=xyz',
          },
        },
        creds: const ProviderCredentials(
          apiKey: '',
          baseUrl: 'https://example.test',
          extraHeaders: {'x-portkey-provider': 'openai', 'X-Debug': '1'},
        ),
      );
      expect(
        routing.message,
        'Invalid size 1792x1024 for gpt-image-1 via openai; [redacted] Bearer [redacted] api_key=[redacted] password=[redacted]',
      );
    },
  );

  test(
    'DRAW26 debug log keeps the transport reason, never the body or key',
    () async {
      final printed = <String>[];
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) printed.add(message);
      };
      addTearDown(() => debugPrint = previous);
      final refused = await mapImageProviderError(
        DioException.connectionError(
          requestOptions: RequestOptions(path: '/images'),
          reason: 'Connection refused',
          error: const SocketException('Connection refused'),
        ),
        credentials,
      );
      expect(refused.kind, LlmErrorKind.network);
      expect(refused.message, isEmpty);
      expect(
        printed.join('\n'),
        allOf(contains('SocketException'), contains('Connection refused')),
      );
      printed.clear();
      await mapped({
        'error': {'message': 'Quota exceeded for private-key'},
      }, status: 429);
      expect(printed, isNotEmpty);
      expect(printed.join('\n'), isNot(contains('private-key')));
    },
  );

  for (final text in ['', 'Here is an image']) {
    for (final data in [
      'not base64!',
      base64Encode([1, 2, 3]),
    ]) {
      test(
        'DRAW24.3 unreadable inline output distinct from text/no-image ($text, $data)',
        () async {
          final events = await gemini({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': text},
                    {
                      'inlineData': {'mimeType': 'image/png', 'data': data},
                    },
                  ],
                },
              },
            ],
          });
          expect(
            events.whereType<ImageGenError>().single.error.message,
            'draw:output-unreadable',
          );
        },
      );
    }
  }
  test('DRAW24.3 malformed sibling does not discard a decoded image', () async {
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    final events = await gemini({
      'candidates': [
        {
          'content': {
            'parts': [
              {
                'inlineData': {'data': '!bad'},
              },
              {
                'inlineData': {'mimeType': 'image/png', 'data': png},
              },
            ],
          },
        },
      ],
    });
    expect(
      events.whereType<ImageResult>().single.image.bytes,
      base64Decode(png),
    );
    expect(events.whereType<ImageGenError>(), isEmpty);
  });
}
