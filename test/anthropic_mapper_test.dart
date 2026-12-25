import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<LlmStreamEvent>> _events(String fixture) =>
    mapAnthropicSse(parseAnthropicSse(Stream.value(fixture))).toList();

void main() {
  test('parses a final data line without trailing newline', () async {
    final frames = await parseAnthropicSse(
      Stream.value('event: message_stop\ndata: {"type":"message_stop"}'),
    ).toList();

    expect(frames.single.event, 'message_stop');
  });

  // The owner's TR-51 A (2026-11-30): a stream that closes before its
  // message_stop is cut off by the network error.
  test('a stream that closes before message_stop carries the network '
      'error', () async {
    final events = await _events('''
event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hola"}}
''');
    final done = events.last as StreamDone;
    expect(done.reason, FinishReason.error);
    expect((done.cutOffBy! as LlmError).kind, LlmErrorKind.network);
  });

  test('a message_stop end carries none', () async {
    final events = await _events('''
event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

event: message_stop
data: {"type":"message_stop"}
''');
    expect((events.last as StreamDone).cutOffBy, isNull);
  });

  test('text + thinking + usage + finish', () async {
    const fixture = '''
event: message_start
data: {"type":"message_start","message":{"usage":{"input_tokens":12}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: content_block_start
data: {"type":"content_block_start","index":1,"content_block":{"type":"text"}}

event: content_block_delta
data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi"}}

event: content_block_delta
data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":" there"}}

event: content_block_stop
data: {"type":"content_block_stop","index":1}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}

event: message_stop
data: {"type":"message_stop"}
''';
    final events = await _events(fixture);

    expect(events.whereType<ReasoningDelta>().single.text, 'hmm');
    expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'Hi there');

    final usage = events.whereType<UsageReport>().single;
    expect(usage.promptTokens, 12);
    expect(usage.completionTokens, 5);
    expect((events.last as StreamDone).reason, FinishReason.stop);
  });

  test('tool_use block: start, input_json deltas, end', () async {
    const fixture = '''
event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather"}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"city\\":"}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\\"SF\\"}"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":8}}

event: message_stop
data: {"type":"message_stop"}
''';
    final events = await _events(fixture);

    final start = events.whereType<ToolCallStart>().single;
    expect(start.id, 'toolu_1');
    expect(start.name, 'get_weather');

    final args = events
        .whereType<ToolCallArgsDelta>()
        .map((e) => e.jsonChunk)
        .join();
    expect(args, '{"city":"SF"}');

    expect(events.whereType<ToolCallEnd>().single.id, 'toolu_1');
    expect((events.last as StreamDone).reason, FinishReason.toolCalls);
  });

  group('extended-thinking block preservation (signature/redacted data)', () {
    test('a thinking block emits ThinkingBlockDone with its full text and '
        'signature once content_block_stop arrives (signature_delta lands '
        'just before the stop event, per the wire contract)', () async {
      const fixture = '''
event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Let me check "}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"the weather."}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-abc-123"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_stop
data: {"type":"message_stop"}
''';
      final events = await _events(fixture);
      final done = events.whereType<ThinkingBlockDone>().single;
      expect(done.thinking, 'Let me check the weather.');
      expect(done.signature, 'sig-abc-123');
      expect(done.redactedData, isNull);
    });

    test(
      'a redacted_thinking block emits ThinkingBlockDone carrying only the '
      'opaque redacted data (no readable thinking text, no signature)',
      () async {
        const fixture = '''
event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"redacted_thinking","data":"opaque-encrypted-blob"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_stop
data: {"type":"message_stop"}
''';
        final events = await _events(fixture);
        final done = events.whereType<ThinkingBlockDone>().single;
        expect(done.redactedData, 'opaque-encrypted-blob');
        expect(done.signature, isNull);
        expect(done.thinking, isEmpty);
      },
    );

    test(
      'a thinking block followed by a tool_use block in the same turn '
      'produces both ThinkingBlockDone and ToolCallStart, in order',
      () async {
        const fixture = '''
event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"I should look this up."}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-xyz"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: content_block_start
data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather"}}

event: content_block_delta
data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"city\\":\\"SF\\"}"}}

event: content_block_stop
data: {"type":"content_block_stop","index":1}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}

event: message_stop
data: {"type":"message_stop"}
''';
        final events = await _events(fixture);
        final thinkingIdx = events.indexWhere((e) => e is ThinkingBlockDone);
        final toolStartIdx = events.indexWhere((e) => e is ToolCallStart);
        expect(thinkingIdx, greaterThanOrEqualTo(0));
        expect(toolStartIdx, greaterThan(thinkingIdx));
        expect((events[thinkingIdx] as ThinkingBlockDone).signature, 'sig-xyz');
      },
    );
  });

  test('error frame maps to StreamError', () async {
    const fixture = '''
event: error
data: {"type":"error","error":{"type":"authentication_error","message":"bad key"}}
''';
    final events = await _events(fixture);
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.authInvalid,
    );
  });

  group('malformed frame normalization (never throws mid-stream)', () {
    test(
      'a data line that decodes to a JSON array (not an object) is skipped',
      () async {
        const fixture = '''
event: content_block_delta
data: [1,2,3]

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}

event: message_stop
data: {"type":"message_stop"}
''';
        final events = await _events(fixture);
        expect(events.whereType<TextDelta>().single.text, 'ok');
      },
    );

    test('a data line that is not valid JSON at all is skipped', () async {
      const fixture = '''
event: content_block_delta
data: not json at all

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}

event: message_stop
data: {"type":"message_stop"}
''';
      final events = await _events(fixture);
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test('nested fields with the wrong shape fall back to defaults instead of '
        'throwing', () async {
      const fixture = '''
event: message_start
data: {"type":"message_start","message":{"usage":"not-a-map"}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":"not-a-map"}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":"not-a-map"}

event: message_delta
data: {"type":"message_delta","delta":"not-a-map","usage":"not-a-map"}

event: message_stop
data: {"type":"message_stop"}
''';
      final events = await _events(fixture);
      // Nothing crashed; the stream still terminates cleanly.
      expect(events.last, isA<StreamDone>());
      expect((events.last as StreamDone).reason, FinishReason.stop);
      expect(events.whereType<UsageReport>(), isEmpty);
    });

    test('an error frame whose error field is a string, not an object, does '
        'not crash', () async {
      const fixture = '''
event: error
data: {"type":"error","error":"just a string"}
''';
      final events = await _events(fixture);
      final err = events.whereType<StreamError>().single;
      expect(err.error.kind, LlmErrorKind.unknown);
    });
  });
}
