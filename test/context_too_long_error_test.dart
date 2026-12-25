import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/anthropic/anthropic_mapper.dart';
import 'package:buddy/services/llm/google/gemini_mapper.dart';
import 'package:buddy/services/llm/openai/openai_mapper.dart';
import 'package:buddy/services/llm/openai/openai_responses_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

/// An oversized conversation is REPORTED with a remedy, whoever rejected it.
///
/// The app deliberately does not trim or summarise to avoid the error: that
/// needs a token count it does not have, and silently deleting turns the model
/// had room for is worse than saying what happened. So the one thing that must
/// work is the message — it has to tell the reader what to do.
void main() {
  final en = AppLocalizationsEn();
  final zh = AppLocalizationsZh();

  test('the remedy names both ways out', () {
    // Neither alone is enough: a new chat loses the conversation, and a bigger
    // model may not be installed.
    expect(en.chatErrorContextTooLong, contains('new chat'));
    expect(en.chatErrorContextTooLong, contains('longer conversations'));
  });

  test('it is translated, not English shown to a Chinese reader', () {
    expect(zh.chatErrorContextTooLong, isNot(en.chatErrorContextTooLong));
    expect(zh.chatErrorContextTooLong, contains('更长对话'));
  });

  test('the remedy is localized without raw provider details', () {
    // Through the real function the UI calls — asserting the strings alone
    // would pass even if nothing ever showed them.
    const openai = LlmError(
      LlmErrorKind.contextLengthExceeded,
      "This model's maximum context length is 8192 tokens",
    );

    final shown = explainLlmError(en, openai);

    expect(
      shown,
      startsWith(en.chatErrorContextTooLong),
      reason: 'the reader needs the remedy first, not the provider jargon',
    );
    expect(
      shown,
      isNot(contains("This model's maximum context length")),
      reason: 'raw diagnostics belong in the log, not the localized UI',
    );
  });

  test('network failures are localized', () {
    // Only the context case gets a remedy bolted on; a network error must not
    // acquire advice about switching models.
    const network = LlmError(LlmErrorKind.network, 'Connection closed');

    expect(explainLlmError(en, network), en.errorNetwork);
  });

  test('the remedy follows the app language', () {
    const e = LlmError(LlmErrorKind.contextLengthExceeded, 'raw provider text');

    expect(explainLlmError(zh, e), startsWith(zh.chatErrorContextTooLong));
  });

  test('every provider maps its own wording to the same kind', () async {
    // OpenAI sends a code, Anthropic a sentence, Gemini a status, llama.cpp's
    // server a type of its own: each provider's mapper reads its own. They
    // agree on the KIND, which is what the UI keys on — so one sentence
    // covers all of them.
    Future<LlmError> errorOf(Stream<LlmStreamEvent> events) async =>
        (await events.firstWhere((e) => e is StreamError) as StreamError).error;
    Stream<String> frame(Map<String, Object?> payload) =>
        Stream.value(jsonEncode(payload));
    final anthropic = jsonEncode({
      'type': 'error',
      'error': {
        'type': 'invalid_request_error',
        'message': 'prompt is too long: 208310 tokens > 200000 maximum',
      },
    });

    final errors = {
      'OpenAI': await errorOf(
        mapOpenAiSse(
          frame({
            'error': {
              'message': "This model's maximum context length is 8192 tokens",
              'type': 'invalid_request_error',
              'code': 'context_length_exceeded',
            },
          }),
        ),
      ),
      'OpenAI Responses': await errorOf(
        mapOpenAiResponsesSse(
          frame({
            'type': 'error',
            'code': 'context_length_exceeded',
            'message': 'Your input exceeds the context window of this model.',
          }),
        ),
      ),
      'llama.cpp': await errorOf(
        mapOpenAiSse(
          frame({
            'error': {
              'code': 400,
              'message': 'the request exceeds the available context size',
              'type': 'exceed_context_size_error',
            },
          }),
        ),
      ),
      'Anthropic': await errorOf(
        mapAnthropicSse(
          parseAnthropicSse(Stream.value('event: error\ndata: $anthropic\n\n')),
        ),
      ),
      'Gemini': await errorOf(
        mapGeminiSse(
          frame({
            'error': {
              'code': 400,
              'status': 'INVALID_ARGUMENT',
              'message':
                  'The input token count (1200000) exceeds the maximum '
                  'number of tokens allowed (1048576).',
            },
          }),
        ),
      ),
    };

    for (final MapEntry(key: provider, value: e) in errors.entries) {
      expect(e.kind, LlmErrorKind.contextLengthExceeded, reason: provider);
      // And it is not retriable: sending the same thing again cannot help.
      expect(e.isRetriable, isFalse, reason: provider);
    }
  });
}
