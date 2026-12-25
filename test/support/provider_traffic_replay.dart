import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// The fixture schema is also the developer recorder's export format. Neither
/// side invents semantic LLM events: production adapters decode bytes.
class ProviderTrafficFixture {
  ProviderTrafficFixture(this.json);

  static Future<ProviderTrafficFixture> load(String name) async =>
      ProviderTrafficFixture(
        jsonDecode(
              await File(
                'test/fixtures/provider_traffic/$name.json',
              ).readAsString(),
            )
            as Map<String, dynamic>,
      );

  final Map<String, dynamic> json;
  Map<String, dynamic> get scenario => json['scenario'] as Map<String, dynamic>;
  List<Map<String, dynamic>> get entries =>
      (json['entries'] as List).cast<Map<String, dynamic>>();

  Future<void> gap(Map<String, dynamic> entry) =>
      Future<void>.delayed(Duration(microseconds: entry['gap_us'] as int));

  /// Replays every SSE exchange on the real Dio streaming response path. Byte
  /// boundaries deliberately split both UTF-8 and SSE lines; they aren't events.
  Dio llmDio(List<Map<String, dynamic>> requests) {
    final exchanges =
        entries
            .where((entry) => entry['kind'] == 'sse')
            .map((entry) => entry['exchange'] as int)
            .toSet()
            .toList()
          ..sort();
    var next = 0;
    return Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (next >= exchanges.length) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  message: 'Fixture exhausted',
                ),
              );
              return;
            }
            final exchange = exchanges[next++];
            requests.add(
              options.data is String
                  ? jsonDecode(options.data as String) as Map<String, dynamic>
                  : Map<String, dynamic>.from(options.data as Map),
            );
            handler.resolve(
              Response<ResponseBody>(
                requestOptions: options,
                statusCode: 200,
                data: ResponseBody(
                  _sseBytes(exchange),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['text/event-stream'],
                  },
                ),
              ),
            );
          },
        ),
      );
  }

  Stream<Uint8List> _sseBytes(int exchange) async* {
    for (final entry in entries.where(
      (entry) => entry['kind'] == 'sse' && entry['exchange'] == exchange,
    )) {
      await gap(entry);
      final event = entry['event'];
      final data = entry['data'];
      final bytes = utf8.encode(
        '${event == null ? '' : 'event: $event\n'}'
        'data: ${data is String ? data : jsonEncode(data)}\n\n',
      );
      for (var offset = 0; offset < bytes.length; offset += 3) {
        yield Uint8List.fromList(
          bytes.sublist(offset, (offset + 3).clamp(0, bytes.length)),
        );
      }
    }
  }
}
