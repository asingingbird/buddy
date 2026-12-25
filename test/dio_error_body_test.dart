import 'dart:convert';

import 'package:buddy/services/llm/dio_error_body.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

DioException _err(Object? data, {int status = 400}) {
  final req = RequestOptions(path: '/x');
  return DioException(
    requestOptions: req,
    response: Response<dynamic>(
      requestOptions: req,
      statusCode: status,
      data: data,
    ),
    message: 'fallback message',
  );
}

void main() {
  test('Nano Banana image IDs are recognized without an image marker', () {
    for (final name in [
      'gateway/google/gemini-nano-banana-2.1',
      'nano-banana',
      'vendor/nano-banana-pro',
    ]) {
      expect(modelIdSuggestsImage(name), isTrue);
    }
    expect(modelIdSuggestsImage('gemini-4-argon'), isFalse);
  });

  test(
    'extracts message from an OpenAI/Anthropic-style JSON map body',
    () async {
      final body = jsonEncode({
        'error': {
          'message': 'max_tokens too large: 100000000 > 16384',
          'type': 'x',
        },
      });
      final msg = await extractDioErrorBody(_err(body));
      expect(msg, contains('16384'));
    },
  );

  test('extracts message from a Gemini-style nested error', () async {
    final body = jsonEncode({
      'error': {
        'code': 400,
        'message': 'maxOutputTokens must be <= 65536',
        'status': 'INVALID_ARGUMENT',
      },
    });
    final msg = await extractDioErrorBody(_err(body));
    expect(msg, contains('65536'));
  });

  test('drains a streaming ResponseBody to recover the JSON error', () async {
    final body = jsonEncode({
      'error': {'message': 'image input not supported'},
    });
    final rb = ResponseBody.fromBytes(utf8.encode(body), 400);
    final msg = await extractDioErrorBody(_err(rb));
    expect(msg, 'image input not supported');
  });

  test('falls back to e.message when body is empty/unparseable', () async {
    final msg = await extractDioErrorBody(_err(''));
    expect(msg, 'fallback message');
  });

  test('returns the raw body when JSON has no message field', () async {
    final msg = await extractDioErrorBody(_err('plain text 400'));
    expect(msg, 'plain text 400');
  });
}
