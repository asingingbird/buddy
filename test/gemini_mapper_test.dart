import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/google/gemini_mapper.dart';
import 'package:buddy/services/llm/sse_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<LlmStreamEvent>> _events(String fixture) =>
    mapGeminiSse(parseSseData(Stream.value(fixture))).toList();

void main() {
  test('text parts + usage + finish', () async {
    const fixture = '''
data: {"candidates":[{"content":{"parts":[{"text":"Hel"}],"role":"model"}}]}

data: {"candidates":[{"content":{"parts":[{"text":"lo"}]}}],"usageMetadata":{"promptTokenCount":7,"candidatesTokenCount":2}}

data: {"candidates":[{"content":{"parts":[{"text":"!"}]},"finishReason":"STOP"}]}
''';
    final events = await _events(fixture);
    expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'Hello!');
    final usage = events.whereType<UsageReport>().single;
    expect(usage.promptTokens, 7);
    expect(usage.completionTokens, 2);
    expect((events.last as StreamDone).reason, FinishReason.stop);
  });

  test('thought parts surface as ReasoningDelta', () async {
    const fixture = '''
data: {"candidates":[{"content":{"parts":[{"text":"reasoning","thought":true}]}}]}

data: {"candidates":[{"content":{"parts":[{"text":"answer"}]},"finishReason":"STOP"}]}
''';
    final events = await _events(fixture);
    expect(events.whereType<ReasoningDelta>().single.text, 'reasoning');
    expect(events.whereType<TextDelta>().single.text, 'answer');
  });

  test(
    'thought summaries and interim images preserve signatures privately',
    () async {
      const fixture = '''
data: {"candidates":[{"content":{"parts":[{"text":"reasoning","thought":true,"thoughtSignature":"summary-sig"},{"inlineData":{"mimeType":"image/png","data":"aGVsbG8="},"thought":true},{"text":"answer","thoughtSignature":"answer-sig"},{"inlineData":{"mimeType":"image/png","data":"aGVsbG8="},"thoughtSignature":"image-sig"}]},"finishReason":"STOP"}]}
''';
      final events = await _events(fixture);
      expect(events.whereType<ReasoningDelta>().single.text, 'reasoning');
      expect(events.whereType<TextDelta>().single.text, 'answer');
      expect(events.whereType<ImageDelta>(), hasLength(1));
      final parts = events
          .whereType<GeminiPartDelta>()
          .map((e) => e.part)
          .toList();
      expect(parts, hasLength(4));
      expect(parts.first['thoughtSignature'], 'summary-sig');
      expect(parts.last['thoughtSignature'], 'image-sig');
      expect(parts[1]['thought'], isTrue);
    },
  );

  test(
    'usage counts output plus thoughts without adding cumulative frames',
    () async {
      const fixture = '''
data: {"usageMetadata":{"promptTokenCount":15,"candidatesTokenCount":2,"thoughtsTokenCount":100}}

data: {"candidates":[{"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":15,"candidatesTokenCount":10,"thoughtsTokenCount":242,"totalTokenCount":267}}
''';
      final usage = (await _events(fixture)).whereType<UsageReport>().single;
      expect(usage.promptTokens, 15);
      expect(usage.completionTokens, 252);
    },
  );

  test(
    'thinking-only MAX_TOKENS still reports all billed completion tokens',
    () async {
      final events = await _events(
        'data: {"candidates":[{"finishReason":"MAX_TOKENS"}],"usageMetadata":{"promptTokenCount":1,"thoughtsTokenCount":2}}\n\n',
      );
      expect(events.whereType<UsageReport>().single.completionTokens, 2);
      expect((events.last as StreamDone).reason, FinishReason.length);
      expect(events.whereType<TextDelta>(), isEmpty);
    },
  );

  for (final entry in {
    'MISSING_THOUGHT_SIGNATURE': FinishReason.error,
    'TOO_MANY_TOOL_CALLS': FinishReason.error,
    'MALFORMED_RESPONSE': FinishReason.error,
    'ESCALATION': FinishReason.contentFilter,
    'PUP_LIMITED_DISABLED': FinishReason.error,
    'IMAGE_OTHER': FinishReason.error,
    'NO_IMAGE': FinishReason.error,
    'LANGUAGE': FinishReason.error,
    'OTHER': FinishReason.error,
    'SPII': FinishReason.contentFilter,
    'IMAGE_SAFETY': FinishReason.contentFilter,
    'IMAGE_PROHIBITED_CONTENT': FinishReason.contentFilter,
    'IMAGE_RECITATION': FinishReason.contentFilter,
    'UNEXPECTED_TOOL_CALL': FinishReason.error,
    'CONTINUATION': FinishReason.length,
  }.entries) {
    test('${entry.key} maps to ${entry.value}', () async {
      final events = await _events(
        'data: {"candidates":[{"finishReason":"${entry.key}"}]}\n\n',
      );
      expect((events.last as StreamDone).reason, entry.value);
    });
  }

  // The owner's TR-51 A (2026-11-30): a reply Gemini ends early with no
  // error is cut off by the provider's server error, its reason the code,
  // and a stream that closes before any finish reason by the network
  // error; every other end carries none.
  group('an early end carries its error', () {
    for (final reason in ['OTHER', 'LANGUAGE', 'MALFORMED_RESPONSE']) {
      test('$reason after words: the server error', () async {
        final events = await _events(
          'data: {"candidates":[{"content":{"parts":[{"text":"Hola, ¿cómo"}]},'
          '"finishReason":"$reason"}]}\n\n',
        );
        final done = events.last as StreamDone;
        expect(done.reason, FinishReason.error);
        expect(
          done.cutOffBy,
          isA<LlmError>()
              .having((e) => e.kind, 'kind', LlmErrorKind.server)
              .having((e) => e.providerCode, 'providerCode', reason),
        );
      });
    }

    test("a gateway's [DONE] after OTHER keeps it an early end", () async {
      final events = await _events(
        'data: {"candidates":[{"finishReason":"OTHER"}]}\n\ndata: [DONE]\n\n',
      );
      final done = events.last as StreamDone;
      expect(done.reason, FinishReason.error);
      expect((done.cutOffBy! as LlmError).kind, LlmErrorKind.server);
    });

    test('a stream that closes before a finish reason: the network '
        'error', () async {
      final events = await _events(
        'data: {"candidates":[{"content":{"parts":[{"text":"Hola"}]}}]}\n\n',
      );
      final done = events.last as StreamDone;
      expect(done.reason, FinishReason.error);
      expect((done.cutOffBy! as LlmError).kind, LlmErrorKind.network);
    });

    for (final (name, fixture) in [
      ('STOP', 'data: {"candidates":[{"finishReason":"STOP"}]}\n\n'),
      (
        'MAX_TOKENS',
        'data: {"candidates":[{"finishReason":"MAX_TOKENS"}]}\n\n',
      ),
      ('SAFETY', 'data: {"candidates":[{"finishReason":"SAFETY"}]}\n\n'),
      (
        'an unknown reason',
        'data: {"candidates":[{"finishReason":"NEW"}]}\n\n',
      ),
      (
        "a gateway's [DONE] with no reason",
        'data: {"candidates":[{"content":{"parts":[{"text":"Hi"}]}}]}\n\n'
            'data: [DONE]\n\n',
      ),
    ]) {
      test('$name carries none', () async {
        final done = (await _events(fixture)).last as StreamDone;
        expect(done.reason, isNot(FinishReason.error));
        expect(done.cutOffBy, isNull);
      });
    }
  });

  test('functionCall becomes tool call start/args/end', () async {
    const fixture = '''
data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"get_weather","args":{"city":"SF"}}}]},"finishReason":"STOP"}]}
''';
    final events = await _events(fixture);
    expect(events.whereType<ToolCallStart>().single.name, 'get_weather');
    expect(
      events.whereType<ToolCallArgsDelta>().single.jsonChunk,
      '{"city":"SF"}',
    );
    expect(events.whereType<ToolCallEnd>(), isNotEmpty);
  });

  test('inlineData part surfaces as ImageDelta with decoded bytes', () async {
    const fixture = '''
data: {"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"image/png","data":"aGVsbG8="}}]},"finishReason":"STOP"}]}
''';
    final events = await _events(fixture);
    final image = events.whereType<ImageDelta>().single;
    expect(image.mime, 'image/png');
    expect(String.fromCharCodes(image.bytes), 'hello');
  });

  test('MAX_TOKENS maps to length finish', () async {
    const fixture = '''
data: {"candidates":[{"content":{"parts":[{"text":"x"}]},"finishReason":"MAX_TOKENS"}]}
''';
    final events = await _events(fixture);
    expect((events.last as StreamDone).reason, FinishReason.length);
  });

  test('error frame maps to StreamError (auth)', () async {
    const fixture = '''
data: {"error":{"code":403,"status":"PERMISSION_DENIED","message":"bad key"}}
''';
    final events = await _events(fixture);
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.authInvalid,
    );
  });

  group('malformed frame normalization (never throws mid-stream)', () {
    test('a bare JSON array frame is skipped, not fatal', () async {
      const fixture = '''
data: [1,2,3]

data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('a candidates entry that is not an object is skipped', () async {
      const fixture = '''
data: {"candidates":["not-a-map"]}

data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('a parts entry that is not an object is skipped', () async {
      const fixture = '''
data: {"candidates":[{"content":{"parts":["not-a-map",{"text":"ok"}]},"finishReason":"STOP"}]}
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('parts that is not a list is skipped without throwing', () async {
      const fixture = '''
data: {"candidates":[{"content":{"parts":"not-a-list"},"finishReason":"STOP"}]}
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>(), isEmpty);
      expect((events.last as StreamDone).reason, FinishReason.stop);
    });

    test('an error field that is not an object does not crash', () async {
      const fixture = '''
data: {"error":"just a string, not an object"}
''';
      final events = await _events(fixture);
      expect(events.whereType<StreamError>(), isEmpty);
      expect(events.last, isA<StreamDone>());
    });
  });
}
