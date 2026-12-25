import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers Parallel's three MCP posts (initialize, initialized, tools/call)
/// and keeps the `session_id` each tools/call carried.
class _Parallel implements HttpClientAdapter {
  final sessionIds = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? stream,
    Future<void>? cancel,
  ) async {
    final body = options.data as Map<String, dynamic>;
    if (body['method'] == 'tools/call') {
      final params = body['params'] as Map<String, dynamic>;
      final arguments = params['arguments'] as Map<String, dynamic>;
      sessionIds.add(arguments['session_id'] as String);
    }
    return ResponseBody.fromString(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': body['id'],
        'result': {
          'structuredContent': {
            'results': [
              {
                'url': 'https://u.example',
                'title': 't',
                'excerpts': ['e'],
              },
            ],
          },
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// A random source that hands out [bytes] in order.
class _Bytes implements Random {
  _Bytes(this.bytes);
  final List<int> bytes;
  var _next = 0;

  @override
  int nextInt(int max) {
    expect(max, 256, reason: 'the id is read a byte at a time');
    return bytes[_next++];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// PA-api-4 (owner, 2026-11-26, "Search session ID" B): keyless Parallel
/// search sends a `session_id` that is random, 128 bits from a secure random
/// source, made once per run: the same for every search until Buddy restarts,
/// as the free tier's rate limiter needs, and carrying no clock or device
/// data.
void main() {
  test('every search in a run sends the same id, from any backend', () async {
    final first = _Parallel();
    final second = _Parallel();
    for (final adapter in [first, second]) {
      final backend = ParallelSearchBackend(
        dio: Dio()..httpClientAdapter = adapter,
      );
      await backend.search(const SearchQuery('one'), apiKey: '');
      await backend.search(const SearchQuery('two'), apiKey: '');
    }
    final ids = [...first.sessionIds, ...second.sessionIds];
    expect(ids, hasLength(4));
    expect(ids.toSet(), hasLength(1));
    expect(ids.first, ParallelSearchBackend.runSessionId);
  });

  test('another run sends another id', () async {
    // A new isolate starts with fresh statics, as a new run of Buddy does.
    final other = await Isolate.run(() => ParallelSearchBackend.runSessionId);
    expect(other, isNot(ParallelSearchBackend.runSessionId));
    expect(
      ParallelSearchBackend.newSessionId(Random.secure()),
      isNot(ParallelSearchBackend.newSessionId(Random.secure())),
    );
  });

  test('the id is 128 random bits in hex, with no time in it', () async {
    final id = ParallelSearchBackend.runSessionId;
    expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
    // Nothing but the random bytes goes into it.
    final bytes = Uint8List.fromList([
      for (var i = 0; i < 16; i++) (i * 37 + 5) % 256,
    ]);
    expect(
      ParallelSearchBackend.newSessionId(_Bytes(bytes)),
      [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join(),
    );
    // The clock's leading hex digits (they change every 4.5 minutes) are
    // not in it, as they were when the id was made from the time.
    final clock = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    expect(id, isNot(contains(clock.substring(0, 6))));
  });
}
