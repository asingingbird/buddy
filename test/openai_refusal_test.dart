import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/openai/openai_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'refusal-only Chat reply is visible and marked content filtered',
    () async {
      final events = await mapOpenAiSse(
        Stream.fromIterable([
          for (final fragment in ['I cannot ', 'help with that.'])
            jsonEncode({
              'choices': [
                {
                  'delta': {'refusal': fragment},
                  'finish_reason': null,
                },
              ],
            }),
          jsonEncode({
            'choices': [
              {'delta': <String, Object?>{}, 'finish_reason': 'stop'},
            ],
          }),
          '[DONE]',
        ]),
      ).toList();
      expect(
        events.whereType<TextDelta>().map((event) => event.text).join(),
        'I cannot help with that.',
      );
      expect(
        events.whereType<StreamDone>().single.reason,
        FinishReason.contentFilter,
      );
    },
  );
}
