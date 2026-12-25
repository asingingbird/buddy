// Regression: every network LLM adapter (OpenAI, Anthropic, Google GenAI)
// decodes its raw response byte stream with a per-chunk, STATELESS
// `.map((bytes) => utf8.decode(bytes, allowMalformed: true))`. A UTF-8
// multi-byte character split across two network chunks — which real TCP/HTTP
// chunking does whenever a boundary lands inside a character — corrupts into
// mojibake (U+FFFD replacement characters) instead of decoding correctly,
// because each chunk is decoded independently with no carry-over state for
// the dangling partial sequence.
//
// A correct decode threads a SINGLE stateful `Utf8Decoder` across the whole
// byte stream (e.g. via `Utf8Decoder(allowMalformed: true).bind(byteStream)`),
// so a multi-byte character split across chunk boundaries reassembles
// correctly.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

LlmRequest _basicChat() => LlmRequest(
  messages: const [
    Message(role: Role.user, parts: [TextPart('hi')]),
  ],
  modelApiName: 'm',
);

/// Serves [chunks] as consecutive byte chunks of a single streamed HTTP 200
/// response — i.e. the actual multi-chunk shape a real network transfer
/// produces, as opposed to handing the mapper one pre-joined string.
Dio _dioStreamingChunks(List<List<int>> chunks) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<ResponseBody>(
            requestOptions: options,
            statusCode: 200,
            data: ResponseBody(
              Stream.fromIterable(chunks.map((c) => Uint8List.fromList(c))),
              200,
            ),
          ),
        );
      },
    ),
  );
  return dio;
}

/// Splits a UTF-8-encoded SSE payload so that a multi-byte character's bytes
/// straddle a chunk boundary, at the given byte offset within [full].
List<List<int>> _splitAt(List<int> full, int offset) => [
  full.sublist(0, offset),
  full.sublist(offset),
];

void main() {
  group('multi-byte UTF-8 characters split across network chunks decode intact', () {
    test(
      'OpenAI: a café emoji-free accented char split mid-encoding',
      () async {
        // "café" — é is 0xC3 0xA9 in UTF-8. Build an SSE frame whose payload
        // ends with 'café' and split the raw bytes so the two-byte 'é'
        // sequence itself straddles the chunk boundary.
        const sse =
            'data: {"choices":[{"delta":{"content":"café"}}]}\n\n'
            'data: [DONE]\n\n';
        final bytes = utf8.encode(sse);
        // Locate the 0xC3 lead byte of 'é' and split between its two bytes.
        final leadIndex = bytes.indexOf(0xC3);
        expect(leadIndex, greaterThan(0));
        final chunks = _splitAt(bytes, leadIndex + 1);

        final a = OpenAiAdapter(dio: _dioStreamingChunks(chunks));
        final events = await a
            .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
            .toList();
        final text = events.whereType<TextDelta>().map((e) => e.text).join();
        expect(text, 'café');
      },
    );

    test('Anthropic: a café accented char split mid-encoding', () async {
      const sse =
          'event: content_block_start\n'
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"text"}}\n\n'
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"café"}}\n\n'
          'event: message_stop\n'
          'data: {"type":"message_stop"}\n\n';
      final bytes = utf8.encode(sse);
      final leadIndex = bytes.indexOf(0xC3);
      expect(leadIndex, greaterThan(0));
      final chunks = _splitAt(bytes, leadIndex + 1);

      final a = AnthropicAdapter(dio: _dioStreamingChunks(chunks));
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      final text = events.whereType<TextDelta>().map((e) => e.text).join();
      expect(text, 'café');
    });

    test('Google GenAI: a café accented char split mid-encoding', () async {
      const sse =
          'data: {"candidates":[{"content":{"parts":[{"text":"café"}]},"finishReason":"STOP"}]}\n\n';
      final bytes = utf8.encode(sse);
      final leadIndex = bytes.indexOf(0xC3);
      expect(leadIndex, greaterThan(0));
      final chunks = _splitAt(bytes, leadIndex + 1);

      final a = GoogleGenAiAdapter(dio: _dioStreamingChunks(chunks));
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      final text = events.whereType<TextDelta>().map((e) => e.text).join();
      expect(text, 'café');
    });

    test(
      'OpenAI: a 3-byte CJK character split across a chunk boundary',
      () async {
        // 世 (U+4E16) is 3 bytes: 0xE4 0xB8 0x96. Split between byte 1 and 2.
        const sse =
            'data: {"choices":[{"delta":{"content":"你好世界"}}]}\n\n'
            'data: [DONE]\n\n';
        final bytes = utf8.encode(sse);
        final leadIndex = bytes.indexOf(0xE4);
        expect(leadIndex, greaterThan(0));
        final chunks = _splitAt(bytes, leadIndex + 1);

        final a = OpenAiAdapter(dio: _dioStreamingChunks(chunks));
        final events = await a
            .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
            .toList();
        final text = events.whereType<TextDelta>().map((e) => e.text).join();
        expect(text, '你好世界');
      },
    );
  });
}
