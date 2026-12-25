import 'dart:convert';
import 'dart:io';

/// A loopback server that answers each request with [frame] as an event
/// stream, then cuts the connection inside the body ([mode] `chunked` or
/// `length`), or ends it cleanly (`clean`). A clean end says
/// `connection: close`, so a second request opens a connection of its own.
/// The servers REG-296's tests cut connections with.
///
/// The client may hang up before the reply is written (it has read what it
/// needed, or it gave up): the broken pipe or reset that follows is not the
/// test's failure. dart:io reports a failed write later, to the pending flush
/// and to the socket's own stream, so both are caught here; uncaught, the
/// stream's copy fails whichever test owns the server.
Future<ServerSocket> dropServer(String frame, String mode) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) {
    var seen = '';
    var answered = false;
    socket.listen(
      (data) async {
        if (answered) return;
        seen += latin1.decode(data);
        final end = seen.indexOf('\r\n\r\n');
        if (end == -1) return;
        final length = RegExp(
          r'content-length:\s*(\d+)',
          caseSensitive: false,
        ).firstMatch(seen);
        if (length != null &&
            seen.length - end - 4 < int.parse(length.group(1)!)) {
          return;
        }
        answered = true;
        final bytes = utf8.encode(frame);
        if (mode == 'length') {
          socket.add(
            latin1.encode(
              'HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n'
              'content-length: ${bytes.length + 5000}\r\n\r\n',
            ),
          );
          socket.add(bytes);
        } else {
          socket.add(
            latin1.encode(
              'HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n'
              '${mode == 'clean' ? 'connection: close\r\n' : ''}'
              'transfer-encoding: chunked\r\n\r\n'
              '${bytes.length.toRadixString(16)}\r\n',
            ),
          );
          socket.add(bytes);
          socket.add(latin1.encode(mode == 'clean' ? '\r\n0\r\n\r\n' : '\r\n'));
        }
        try {
          await socket.flush();
        } on SocketException {
          // Gone already.
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        socket.destroy();
      },
      // The same failed write, as the socket's stream reports it.
      onError: (Object _) {},
    );
  });
  return server;
}
