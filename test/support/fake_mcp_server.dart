import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One POST the fake server received.
class FakeMcpRequest {
  FakeMcpRequest(this.raw, this.body);
  final HttpRequest raw;
  final Map<String, dynamic> body;

  String? header(String name) => raw.headers.value(name);
  String? get method => body['method'] as String?;
  Object? get id => body['id'];
  Map<String, dynamic> get params =>
      (body['params'] as Map?)?.cast<String, dynamic>() ?? const {};

  Future<void> json(
    Object? message, {
    int status = 200,
    Map<String, String> headers = const {},
  }) async {
    final r = raw.response..statusCode = status;
    headers.forEach(r.headers.set);
    if (message != null) {
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(message));
    }
    await r.close();
  }

  /// [messages] as SSE events; with [keepOpen] the stream stays open after
  /// them until the client closes the connection, when this returns.
  Future<void> sse(List<Object> messages, {bool keepOpen = false}) async {
    final events = [
      for (final m in messages) 'event: message\ndata: ${jsonEncode(m)}\n\n',
    ].join();
    final r = raw.response..statusCode = 200;
    r.headers.set('content-type', 'text/event-stream');
    if (!keepOpen) {
      r.write(events);
      return r.close();
    }
    // A detached socket is the only way to see the client hang up: the body
    // runs until the connection closes.
    r.headers.chunkedTransferEncoding = false;
    final socket = await r.detachSocket();
    socket.write(events);
    final closed = Completer<void>();
    // A client that hangs up early can be heard both as an error and as the
    // end of the stream: either one ends it, once.
    void hungUp([Object? _]) {
      if (!closed.isCompleted) closed.complete();
    }

    socket.listen((_) {}, onDone: hungUp, onError: hungUp, cancelOnError: true);
    await closed.future.timeout(const Duration(seconds: 10), onTimeout: () {});
    socket.destroy();
  }

  Future<void> status(int code, {Map<String, String> headers = const {}}) =>
      json(null, status: code, headers: headers);

  Map<String, Object?> result(Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  Map<String, Object?> error(int code, String message, [Object? data]) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message, 'data': ?data},
  };
}

/// A local Streamable HTTP endpoint whose answers the test scripts.
class FakeMcpServer {
  FakeMcpServer._(this._server, this._handle) {
    _server.listen((raw) async {
      final text = await utf8.decoder.bind(raw).join();
      final body = text.isEmpty
          ? <String, dynamic>{}
          : (jsonDecode(text) as Map).cast<String, dynamic>();
      final request = FakeMcpRequest(raw, body);
      requests.add(request);
      await _handle(request);
    });
  }

  static Future<FakeMcpServer> start(
    FutureOr<void> Function(FakeMcpRequest request) handle,
  ) async => FakeMcpServer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    handle,
  );

  final HttpServer _server;
  final FutureOr<void> Function(FakeMcpRequest request) _handle;
  final requests = <FakeMcpRequest>[];

  int get port => _server.port;
  String get url => 'http://127.0.0.1:$port/mcp';

  /// Requests with [method].
  List<FakeMcpRequest> calls(String method) => [
    for (final r in requests)
      if (r.method == method) r,
  ];

  Future<void> close() => _server.close(force: true);
}

/// A 2026-07-28 server: answers `tools/list` with [tools] and `tools/call`
/// with [call]'s result; rejects any request that is not modern.
FutureOr<void> Function(FakeMcpRequest) modernHandler({
  List<Map<String, Object?>> tools = const [],
  Map<String, Object?> Function(String name, Map<String, dynamic> args)? call,
}) => (r) {
  if (r.header('mcp-protocol-version') != '2026-07-28' ||
      r.params['_meta'] == null) {
    return r.json(r.error(-32020, 'Header mismatch'), status: 400);
  }
  switch (r.method) {
    case 'tools/list':
      return r.json(r.result({'resultType': 'complete', 'tools': tools}));
    case 'tools/call':
      final name = r.params['name'] as String;
      final args = (r.params['arguments'] as Map).cast<String, dynamic>();
      return r.json(
        r.result({
          'resultType': 'complete',
          ...call?.call(name, args) ??
              {
                'content': [
                  {'type': 'text', 'text': 'ran $name'},
                ],
              },
        }),
      );
  }
  return r.json(r.error(-32601, 'Method not found'), status: 404);
};

/// A 2025-06-18 server with a session, as the TypeScript SDK runs one: a
/// request before `initialize` gets 400 with a non-modern error.
FutureOr<void> Function(FakeMcpRequest) legacyHandler({
  String version = '2025-06-18',
  String session = 'session-1',
  List<Map<String, Object?>> tools = const [],
  FutureOr<void> Function(FakeMcpRequest r)? call,
}) => (r) {
  if (r.method == 'initialize') {
    return r.json(
      r.result({
        'protocolVersion': version,
        'capabilities': {'tools': <String, Object?>{}},
        'serverInfo': {'name': 'legacy', 'version': '1'},
      }),
      headers: {'mcp-session-id': session},
    );
  }
  if (r.header('mcp-session-id') != session) {
    return r.json({
      'jsonrpc': '2.0',
      'id': null,
      'error': {'code': -32000, 'message': 'Bad Request: No valid session ID'},
    }, status: 400);
  }
  switch (r.method) {
    case 'notifications/initialized' || 'notifications/cancelled':
      return r.status(202);
    case 'tools/list':
      return r.json(r.result({'tools': tools}));
    case 'tools/call':
      if (call != null) return call(r);
      return r.json(
        r.result({
          'content': [
            {'type': 'text', 'text': 'legacy ran ${r.params['name']}'},
          ],
        }),
      );
  }
  return r.json(r.error(-32601, 'Method not found'));
};

Map<String, Object?> fakeTool(
  String name, {
  String description = 'A tool.',
  Map<String, Object?>? inputSchema,
  Map<String, Object?>? annotations,
  String? title,
}) => {
  'name': name,
  'title': ?title,
  'description': description,
  'inputSchema': inputSchema ?? {'type': 'object'},
  'annotations': ?annotations,
};
