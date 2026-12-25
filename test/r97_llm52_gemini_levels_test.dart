import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/reasoning_profile.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _low = ReasoningEffort.low;
const _med = ReasoningEffort.medium;
const _high = ReasoningEffort.high;
const _xhigh = ReasoningEffort.xhigh;
const _max = ReasoningEffort.max;

/// Gemini 2.5 Flash and Flash-Lite, with their previews and a gateway's
/// prefix: Google's thinking guide gives them a budget of at most 24,576.
const _flash = [
  'gemini-2.5-flash',
  'gemini-2.5-flash-lite',
  'gemini-2.5-flash-preview-09-2025',
  'gemini-2.5-flash-lite-preview-09-2025',
  'models/gemini-2.5-flash',
];

/// Gemini 2.5 Pro: at most 32,768.
const _pro = [
  'gemini-2.5-pro',
  'gemini-2.5-pro-preview-06-05',
  'gateway/google/gemini-2.5-pro',
];

/// Answers as the Gemini API does: a thinkingBudget above [highest] is
/// refused with Google's words (400 INVALID_ARGUMENT), anything else gets a
/// one-word reply.
class _Gemini extends Interceptor {
  _Gemini(this.highest);

  final int highest;
  final budgets = <int>[];

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final body = jsonDecode(options.data as String) as Map<String, dynamic>;
    final budget =
        (body['generationConfig']
            as Map?)?['thinkingConfig']?['thinkingBudget'];
    if (budget is int) budgets.add(budget);
    final refused = budget is int && budget > highest;
    final text = refused
        ? jsonEncode({
            'error': {
              'code': 400,
              'message':
                  'The thinking budget $budget is invalid. Please choose a '
                  'value between 0 and $highest.',
              'status': 'INVALID_ARGUMENT',
            },
          })
        : 'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},'
              '"finishReason":"STOP"}]}\n\n';
    final status = refused ? 400 : 200;
    final response = Response<ResponseBody>(
      requestOptions: options,
      statusCode: status,
      data: ResponseBody.fromBytes(utf8.encode(text), status),
    );
    if (refused) {
      handler.reject(
        DioException(
          requestOptions: options,
          response: response,
          type: DioExceptionType.badResponse,
        ),
      );
    } else {
      handler.resolve(response);
    }
  }
}

const _creds = ProviderCredentials(
  apiKey: 'k',
  baseUrl: 'https://generativelanguage.googleapis.com',
);

/// The owner's LLM-52 B (2026-11-28), as LLM-22.1 A did for Claude: Gemini
/// 2.5 Flash and Flash-Lite offer Low, Med and High, and 2.5 Pro Low, Med,
/// High and Max; a saved XHigh or Max reads and runs as High on Flash and
/// Flash-Lite, and a saved XHigh as Max on Pro, without being rewritten;
/// the budget sent is capped at the model's documented maximum for any
/// level.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the picker', () {
    for (final model in _flash) {
      test('$model offers Low, Med and High; a saved XHigh or Max reads '
          'High', () {
        expect(ReasoningProfile.supportedLevels(model), [_low, _med, _high]);
        // Added without Auto-detect: what Chat's and the Workshop's
        // Reasoning effort list.
        final caps = ModelCapabilities.infer(model);
        expect(caps.availableReasoningEffortsForModel(model), [
          _low,
          _med,
          _high,
        ]);
        for (final saved in [_xhigh, _max]) {
          expect(
            caps.closestReasoningEffort(saved, apiName: model),
            _high,
            reason: '$saved',
          );
          expect(ReasoningProfile.coerce(model, saved), _high);
        }
        expect(caps.closestReasoningEffort(_high, apiName: model), _high);
      });
    }
    for (final model in _pro) {
      test('$model offers Low, Med, High and Max; a saved XHigh reads '
          'Max', () {
        expect(ReasoningProfile.supportedLevels(model), [
          _low,
          _med,
          _high,
          _max,
        ]);
        final caps = ModelCapabilities.infer(model);
        expect(caps.availableReasoningEffortsForModel(model), [
          _low,
          _med,
          _high,
          _max,
        ]);
        expect(caps.closestReasoningEffort(_xhigh, apiName: model), _max);
        expect(caps.closestReasoningEffort(_max, apiName: model), _max);
        expect(ReasoningProfile.coerce(model, _xhigh), _max);
        expect(ReasoningProfile.coerce(model, _max), _max);
      });
    }
    test('an Auto-detect that found more keeps to the documented levels', () {
      const caps = ModelCapabilities(
        acceptsReasoningEffort: true,
        supportedReasoningLevels: [
          'minimal',
          'low',
          'medium',
          'high',
          'xhigh',
          'max',
        ],
      );
      expect(caps.availableReasoningEffortsForModel('gemini-2.5-flash'), [
        _low,
        _med,
        _high,
      ]);
      expect(caps.availableReasoningEffortsForModel('gemini-2.5-pro'), [
        _low,
        _med,
        _high,
        _max,
      ]);
    });
  });

  group('what a message sends', () {
    late AppDatabase db;
    late ProviderRepo repo;
    late KeyringSecureKeyStore keys;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      repo = ProviderRepo(db);
      keys = KeyringSecureKeyStore();
      await keys.write('key', 'secret');
    });
    tearDown(() => db.close());

    Future<(LlmService, _Gemini)> service(String apiName, int highest) async {
      await repo.upsertProvider(
        const Provider(
          id: 'p',
          name: 'Google',
          kind: ProviderKind.googleGenAI,
          baseUrl: 'https://generativelanguage.googleapis.com',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        Model(
          id: 'm',
          providerId: 'p',
          apiName: apiName,
          displayName: apiName,
          caps: ModelCapabilities.infer(apiName),
        ),
      );
      final wire = _Gemini(highest);
      return (
        LlmService(
          adapters: {
            ProviderKind.googleGenAI: GoogleGenAiAdapter(
              dio: Dio()..interceptors.add(wire),
            ),
          },
          providers: repo,
          keys: keys,
          attachments: AttachmentStore(db),
        ),
        wire,
      );
    }

    Future<(List<int>, LlmError?)> send(
      String apiName,
      int highest,
      ReasoningEffort saved,
    ) async {
      final (llm, wire) = await service(apiName, highest);
      final events = await llm
          .chat(
            ChatTurnRequest(
              modelRef: 'p/m',
              reasoning: saved,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hello')]),
              ],
            ),
          )
          .toList();
      return (wire.budgets, events.whereType<StreamError>().firstOrNull?.error);
    }

    for (final model in ['gemini-2.5-flash', 'gemini-2.5-flash-lite']) {
      test('$model: every saved level gets a reply; XHigh and Max send '
          "High's 24,576", () async {
        final sent = <ReasoningEffort, List<int>>{};
        for (final saved in ReasoningEffort.values) {
          final (budgets, error) = await send(model, 24576, saved);
          expect(error, isNull, reason: '$saved: ${error?.message}');
          sent[saved] = budgets;
        }
        expect(sent[_high], [24576]);
        expect(sent[_xhigh], [24576]);
        expect(sent[_max], [24576]);
        expect(sent[_med], [8192]);
      });
    }

    test("gemini-2.5-pro: XHigh and Max send Max's 32,768", () async {
      for (final saved in [_xhigh, _max]) {
        final (budgets, error) = await send('gemini-2.5-pro', 32768, saved);
        expect(error, isNull, reason: '$saved');
        expect(budgets, [32768], reason: '$saved');
      }
      final (budgets, _) = await send('gemini-2.5-pro', 32768, _high);
      expect(budgets, [24576]);
    });
  });

  group('the budget cap and Auto-detect', () {
    test('Auto-detect never asks 2.5 Flash for more than 24,576, so every '
        'level it tries comes back supported', () async {
      final wire = _Gemini(24576);
      final adapter = GoogleGenAiAdapter(dio: Dio()..interceptors.add(wire));
      final probe = await adapter.probeCapabilities(
        _creds,
        'gemini-2.5-flash',
        only: ProbeTarget.reasoning,
      );
      expect(wire.budgets, isNotEmpty);
      expect(wire.budgets.every((b) => b <= 24576), isTrue, reason: '$wire');
      expect(probe.unsupportedReasoningLevels, isEmpty);
      expect(
        probe.supportedReasoningLevels,
        containsAll([_low, _med, _high, _xhigh, _max]),
      );
    });

    test('a refused thinking budget is read as that level unsupported, not '
        'inconclusive', () async {
      // A 2.5 Pro behind a gateway that takes less than Google's 32,768.
      final wire = _Gemini(24576);
      final adapter = GoogleGenAiAdapter(dio: Dio()..interceptors.add(wire));
      final probe = await adapter.probeCapabilities(
        _creds,
        'gemini-2.5-pro',
        only: ProbeTarget.reasoning,
      );
      expect(wire.budgets, contains(32768));
      expect(probe.unsupportedReasoningLevels, [_xhigh, _max]);
      expect(probe.supportedReasoningLevels, containsAll([_low, _med, _high]));
    });

    test('the largest budget each model takes, as Google documents it', () {
      for (final model in _flash) {
        expect(
          ReasoningProfile.geminiHighestThinkingBudget(model),
          24576,
          reason: model,
        );
      }
      for (final model in _pro) {
        expect(
          ReasoningProfile.geminiHighestThinkingBudget(model),
          32768,
          reason: model,
        );
      }
    });
  });
}
