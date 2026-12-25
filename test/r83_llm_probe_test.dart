import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// The owner's LLM-47.3 A (2026-11-18): when Auto-detect's edit probe gets
/// an unclear answer (400 "Invalid prompt", 422, any other error status, or
/// none at all), the families LLM-46.1 A already guesses as generation-only
/// keep "no editing"; every other model still takes the generation result.
void main() {
  const creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

  /// A provider whose edits route answers [status] with [body], and whose
  /// generations route takes the empty prompt as a parameter error (the
  /// model passed the gate: it generates).
  Dio answering(int status, String body, {List<String>? paths}) {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          paths?.add(options.path);
          final edits = options.path.endsWith('/images/edits');
          handler.reject(
            DioException(
              requestOptions: options,
              response: Response<dynamic>(
                requestOptions: options,
                statusCode: edits ? status : 400,
                data: edits
                    ? body
                    : '{"error":{"message":"Invalid \'prompt\': empty '
                          'string.","param":"prompt"}}',
                headers: Headers.fromMap({
                  'content-type': ['application/json'],
                }),
              ),
              type: DioExceptionType.badResponse,
            ),
            true,
          );
        },
      ),
    );
    return dio;
  }

  const unclear = [
    (400, '{"error":{"message":"Invalid \'prompt\': empty string."}}'),
    (422, '{"detail":[{"msg":"field required"}]}'),
  ];

  // LLM-46.1 A's families, in their hosts' spellings.
  const generationOnly = [
    'black-forest-labs/FLUX.1-schnell',
    'fal-ai/flux/schnell',
    'black-forest-labs/FLUX.1.1-pro',
    'flux-pro-1.1',
    'stabilityai/sdxl-turbo',
    'stable-diffusion-xl-1024-v1-0',
    'grok-2-image-1212',
    'grok-imagine-image',
  ];
  // Every other model, as on the gateway the generation rule was written for.
  const others = [
    'black-forest-labs/FLUX.1-kontext-pro',
    'gpt-image-1',
    'gemini-2.5-flash-image',
    'some-image-model',
  ];

  group('an unclear edit probe', () {
    for (final (status, body) in unclear) {
      for (final name in generationOnly) {
        test('$status keeps "no editing" for $name', () async {
          final a = OpenAiAdapter(
            kind: ProviderKind.openAiCompatible,
            dio: answering(status, body),
          );
          expect(await a.probeImageEdit(creds, name, imageGen: true), isFalse);
          expect(a.lastProbeNote, contains('generation-only'));
          // The family's own guess, which the probe keeps.
          expect(ent.ModelCapabilities.infer(name).imageEdit, isFalse);
        });
      }
      for (final name in others) {
        test('$status still takes the generation result for $name', () async {
          final a = OpenAiAdapter(
            kind: ProviderKind.openAiCompatible,
            dio: answering(status, body),
          );
          expect(await a.probeImageEdit(creds, name, imageGen: true), isTrue);
          expect(await a.probeImageEdit(creds, name, imageGen: false), isFalse);
        });
      }
    }
  });

  // Any other answer that is neither a clear yes nor a clear no counts as
  // unclear too: an auth, rate-limit or server error, or no answer at all.
  group('any other unclear answer', () {
    final noAnswer = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
            ),
            true,
          ),
        ),
      );
    for (final (label, dio) in [
      for (final status in [401, 403, 429, 500, 503])
        ('$status', answering(status, '{"error":{"message":"nope"}}')),
      ('no answer', noAnswer),
    ]) {
      test('$label keeps "no editing" for a generation-only family, and '
          'follows generation for another', () async {
        final a = OpenAiAdapter(kind: ProviderKind.openAiCompatible, dio: dio);
        expect(
          await a.probeImageEdit(
            creds,
            'black-forest-labs/FLUX.1-schnell',
            imageGen: true,
          ),
          isFalse,
        );
        expect(
          await a.probeImageEdit(creds, 'gpt-image-1', imageGen: true),
          isTrue,
        );
      });
    }
  });

  test('a clear answer still decides: a 2xx accept is editing, a missing '
      'route is not', () async {
    final accepting = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: '{"data":[]}',
            ),
          ),
        ),
      );
    final a = OpenAiAdapter(
      kind: ProviderKind.openAiCompatible,
      dio: accepting,
    );
    expect(
      await a.probeImageEdit(creds, 'grok-2-image-1212', imageGen: true),
      isTrue,
    );
    final missing = OpenAiAdapter(
      kind: ProviderKind.openAiCompatible,
      dio: answering(404, '{"error":{"message":"Not Found"}}'),
    );
    expect(
      await missing.probeImageEdit(creds, 'gpt-image-1', imageGen: true),
      isFalse,
    );
  });

  // What Auto-detect saves: the probe's verdict, measured, so Image editing
  // stays unticked and Draw doesn't offer references.
  for (final (status, body) in unclear) {
    test('Auto-detect after a $status: Image editing unticked for a '
        'generation-only family, ticked for another', () async {
      for (final (name, edits) in [
        ('black-forest-labs/FLUX.1-schnell', false),
        ('grok-imagine-image', false),
        ('gpt-image-1', true),
      ]) {
        final paths = <String>[];
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: answering(status, body, paths: paths),
        );
        final probed = await a.probeCapabilities(
          creds,
          name,
          only: ProbeTarget.imageEdit,
        );
        expect(probed.imageEdit, edits, reason: name);
        expect(probed.measured(ProbeTarget.imageEdit), isTrue, reason: name);
        expect(
          paths.where((p) => p.endsWith('/images/edits')),
          hasLength(1),
          reason: name,
        );
      }
    });
  }
}
