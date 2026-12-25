import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/drop_server.dart';

/// The drop server r80's and r82's LLM tests cut connections with: a client
/// that hangs up before the reply (as a cancelled or retried request does)
/// must not fail the test that owns the server. A failed write is reported to
/// the socket's own stream as well as to the flush, and the server's
/// listener had no onError for it: under load the broken pipe failed a
/// passing test.
void main() {
  const frame =
      'data: {"choices":[{"index":0,"delta":{"content":"Hello there"}}]}\n\n';
  const request =
      'POST /v1/chat HTTP/1.1\r\nhost: x\r\ncontent-length: 2\r\n\r\n{}';

  for (final mode in ['length', 'chunked', 'clean']) {
    test(
      'clients that hang up before the reply raise nothing ($mode)',
      () async {
        final uncaught = <Object>[];
        await runZonedGuarded(() async {
          final server = await dropServer(frame, mode);
          for (var i = 0; i < 50; i++) {
            final client = await Socket.connect(server.address, server.port);
            client.add(latin1.encode(request));
            await client.flush();
            client.destroy();
          }
          // Past the server's 100 ms hold of each connection.
          await Future<void>.delayed(const Duration(milliseconds: 500));
          await server.close();
        }, (error, _) => uncaught.add(error));
        expect(uncaught, isEmpty);
      },
    );

    test('a client that stays reads the frame ($mode)', () async {
      final server = await dropServer(frame, mode);
      addTearDown(server.close);
      final client = await Socket.connect(server.address, server.port);
      addTearDown(client.destroy);
      client.add(latin1.encode(request));
      final reply = StringBuffer();
      await for (final data in client.handleError((Object _) {})) {
        reply.write(latin1.decode(data));
      }
      expect(reply.toString(), startsWith('HTTP/1.1 200 OK'));
      expect(utf8.decode(latin1.encode(reply.toString())), contains(frame));
    });
  }
}
