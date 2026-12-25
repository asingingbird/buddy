import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/openai/openai_mapper.dart';
import 'package:buddy/services/llm/sse_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Stream<String> _raw(String fixture) =>
    Stream.fromIterable(fixture.split('\u0000'));

Future<List<LlmStreamEvent>> _events(String fixture) =>
    mapOpenAiSse(parseSseData(_raw(fixture))).toList();

void main() {
  test('SSE parser joins multiline data and handles CRLF chunks', () async {
    final payloads = await parseSseData(
      Stream.fromIterable([
        ': heartbeat\r\ndata: {"a":\r\n',
        'data: 1}\r\n\r\n',
      ]),
    ).toList();

    expect(payloads, ['{"a":\n1}']);
  });

  test('text deltas + finish + usage', () async {
    const fixture = '''
data: {"choices":[{"delta":{"role":"assistant","content":""}}]}

data: {"choices":[{"delta":{"content":"Hel"}}]}

data: {"choices":[{"delta":{"content":"lo"}}]}

data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

data: {"choices":[],"usage":{"prompt_tokens":9,"completion_tokens":2}}

data: [DONE]
''';
    final events = await _events(fixture);

    final text = events.whereType<TextDelta>().map((e) => e.text).join();
    expect(text, 'Hello');

    final usage = events.whereType<UsageReport>().single;
    expect(usage.promptTokens, 9);
    expect(usage.completionTokens, 2);

    expect((events.last as StreamDone).reason, FinishReason.stop);
  });

  // The owner's TR-51 A (2026-11-30): a stream that closes with neither a
  // finish reason nor [DONE] is cut off by the network error; a finish
  // reason Buddy doesn't know (a local server's own, UNC-82) is a finished
  // reply.
  group('an early close carries the network error', () {
    test('no finish reason, no [DONE]', () async {
      final events = await _events(
        'data: {"choices":[{"index":0,"delta":{"content":"Hola, ¿cómo"}}]}\n\n',
      );
      final done = events.last as StreamDone;
      expect(done.reason, FinishReason.error);
      expect((done.cutOffBy! as LlmError).kind, LlmErrorKind.network);
    });

    for (final (name, fixture) in [
      (
        '[DONE] alone',
        'data: {"choices":[{"delta":{"content":"Hi"}}]}\n\ndata: [DONE]\n\n',
      ),
      (
        'a finish reason alone',
        'data: {"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}'
            '\n\n',
      ),
      (
        "a local server's own finish reason",
        'data: {"choices":[{"delta":{"content":"Hi"},'
            '"finish_reason":"eos_token"}]}\n\n',
      ),
    ]) {
      test('$name carries none', () async {
        final done = (await _events(fixture)).last as StreamDone;
        expect(done.reason, isNot(FinishReason.error));
        expect(done.cutOffBy, isNull);
      });
    }
  });

  test('reasoning deltas surface as ReasoningDelta', () async {
    const fixture = '''
data: {"choices":[{"delta":{"reasoning":"thinking..."}}]}

data: {"choices":[{"delta":{"content":"answer"}}]}

data: [DONE]
''';
    final events = await _events(fixture);
    expect(events.whereType<ReasoningDelta>().single.text, 'thinking...');
    expect(events.whereType<TextDelta>().single.text, 'answer');
  });

  test('tool call: start, arg deltas, end', () async {
    const fixture = '''
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"get_weather","arguments":""}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"city\\":"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"SF\\"}"}}]}}]}

data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
''';
    final events = await _events(fixture);

    final start = events.whereType<ToolCallStart>().single;
    expect(start.id, 'call_1');
    expect(start.name, 'get_weather');

    final args = events
        .whereType<ToolCallArgsDelta>()
        .map((e) => e.jsonChunk)
        .join();
    expect(args, '{"city":"SF"}');

    expect(events.whereType<ToolCallEnd>().single.id, 'call_1');
    expect((events.last as StreamDone).reason, FinishReason.toolCalls);
  });

  group('tool call id and name split across separate deltas (some '
      'OpenAI-compatible gateways/proxies do not put both in the same delta '
      'as vanilla OpenAI does)', () {
    test('id arrives first, name arrives in a later delta for the same index '
        '— the call must still surface with its real name, not be silently '
        'dropped or started with an empty name', () async {
      const fixture = '''
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"arguments":""}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"get_weather"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"city\\":\\"SF\\"}"}}]}}]}

data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
''';
      final events = await _events(fixture);
      final start = events.whereType<ToolCallStart>().single;
      expect(start.id, 'call_1');
      expect(start.name, 'get_weather');
      final args = events
          .whereType<ToolCallArgsDelta>()
          .map((e) => e.jsonChunk)
          .join();
      expect(args, '{"city":"SF"}');
      expect(events.whereType<ToolCallEnd>().single.id, 'call_1');
    });

    test(
      'name arrives first, id arrives in a later delta for the same index',
      () async {
        const fixture = '''
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"type":"function","function":{"name":"get_weather","arguments":""}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1"}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"city\\":\\"SF\\"}"}}]}}]}

data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
''';
        final events = await _events(fixture);
        final start = events.whereType<ToolCallStart>().single;
        expect(start.id, 'call_1');
        expect(start.name, 'get_weather');
        final args = events
            .whereType<ToolCallArgsDelta>()
            .map((e) => e.jsonChunk)
            .join();
        expect(args, '{"city":"SF"}');
        expect(events.whereType<ToolCallEnd>().single.id, 'call_1');
      },
    );

    test('args arrive BEFORE both id and name are known (name split even '
        'later than the first args chunk) — args must not be lost', () async {
      const fixture = '''
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"arguments":"{\\"city\\":"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"SF\\"}"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"get_weather"}}]}}]}

data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
''';
      final events = await _events(fixture);
      final start = events.whereType<ToolCallStart>().single;
      expect(start.id, 'call_1');
      expect(start.name, 'get_weather');
      final args = events
          .whereType<ToolCallArgsDelta>()
          .map((e) => e.jsonChunk)
          .join();
      expect(args, '{"city":"SF"}');
    });

    test('multiple tool calls each split across deltas are not mixed up by '
        'index', () async {
      const fixture = '''
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"arguments":""}},{"index":1,"id":"call_2","type":"function","function":{"arguments":""}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"get_weather"}},{"index":1,"function":{"name":"get_time"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"city\\":\\"SF\\"}"}},{"index":1,"function":{"arguments":"{\\"tz\\":\\"PT\\"}"}}]}}]}

data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
''';
      final events = await _events(fixture);
      final starts = events.whereType<ToolCallStart>().toList();
      expect(starts, hasLength(2));
      expect(
        starts.map((s) => (s.id, s.name)),
        containsAll([('call_1', 'get_weather'), ('call_2', 'get_time')]),
      );
      final argsByFirst = events
          .whereType<ToolCallArgsDelta>()
          .where((e) => e.id == 'call_1')
          .map((e) => e.jsonChunk)
          .join();
      expect(argsByFirst, '{"city":"SF"}');
      final argsBySecond = events
          .whereType<ToolCallArgsDelta>()
          .where((e) => e.id == 'call_2')
          .map((e) => e.jsonChunk)
          .join();
      expect(argsBySecond, '{"tz":"PT"}');
    });
  });

  test('error frame maps to StreamError', () async {
    const fixture = '''
data: {"error":{"code":"context_length_exceeded","message":"too long"}}

data: [DONE]
''';
    final events = await _events(fixture);
    final err = events.whereType<StreamError>().single;
    expect(err.error.kind, LlmErrorKind.contextLengthExceeded);
  });

  group('malformed frame normalization (never throws mid-stream)', () {
    test('a bare JSON array frame is skipped, not fatal', () async {
      const fixture = '''
data: [1,2,3]

data: {"choices":[{"delta":{"content":"ok"}}]}

data: [DONE]
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('choices entries that are not objects are skipped', () async {
      const fixture = '''
data: {"choices":["not-a-map"]}

data: {"choices":[{"delta":{"content":"ok"}}]}

data: [DONE]
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('a tool_calls entry with a non-object element is skipped', () async {
      const fixture = '''
data: {"choices":[{"delta":{"tool_calls":["not-a-map",{"index":0,"id":"call_1","function":{"name":"f","arguments":""}}]}}]}

data: [DONE]
''';
      final events = await _events(fixture);
      expect(events.whereType<ToolCallStart>().single.id, 'call_1');
    });

    test('an error field that is not an object does not crash', () async {
      const fixture = '''
data: {"error":"just a string, not an object"}

data: [DONE]
''';
      // Falls through to no recognizable error shape; stream ends cleanly
      // with StreamDone rather than throwing.
      final events = await _events(fixture);
      expect(events.whereType<StreamError>(), isEmpty);
      expect(events.last, isA<StreamDone>());
    });

    test(
      'a usage block with non-numeric fields keeps prior counters',
      () async {
        const fixture = '''
data: {"choices":[{"delta":{"content":"hi"}}],"usage":{"prompt_tokens":"nope"}}

data: [DONE]
''';
        final events = await _events(fixture);
        // usagePrompt/usageCompletion stay at 0 -> no UsageReport is emitted.
        expect(events.whereType<UsageReport>(), isEmpty);
        expect(events.whereType<TextDelta>().single.text, 'hi');
      },
    );
  });
}
