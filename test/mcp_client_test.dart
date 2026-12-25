import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/core/user_agent.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mcp_server.dart';

/// The remote MCP client against local Streamable HTTP servers of both
/// protocol eras (MCP_PLAN §5.0, §9).
void main() {
  // Each server is closed after the test that started it, so a test that
  // starts none also passes when run alone.
  late FakeMcpServer server;
  Future<FakeMcpServer> serve(FutureOr<void> Function(FakeMcpRequest) h) async {
    final started = await FakeMcpServer.start(h);
    addTearDown(started.close);
    return server = started;
  }

  group('a 2026-07-28 server', () {
    test('answers statelessly with per-request metadata and headers', () async {
      await serve(modernHandler(tools: [fakeTool('search')]));
      final client = McpClient(server.url);
      final list = await client.listTools();
      await client.callTool('search', {'q': 'x'}, tool: list.tools.single);

      expect(client.era, McpEra.modern);
      expect(client.protocolVersion, '2026-07-28');
      expect(server.calls('initialize'), isEmpty);
      final call = server.calls('tools/call').single;
      expect(call.header('mcp-method'), 'tools/call');
      expect(call.header('mcp-name'), 'search');
      // Names no app (owner, 2026-11-26).
      expect(call.header('user-agent'), neutralUserAgent);
      expect(call.header('accept'), 'application/json, text/event-stream');
      expect(call.header('mcp-session-id'), isNull);
      final meta = call.params['_meta'] as Map;
      expect(meta['io.modelcontextprotocol/protocolVersion'], '2026-07-28');
      expect(meta['io.modelcontextprotocol/clientCapabilities'], isEmpty);
      expect(
        (meta['io.modelcontextprotocol/clientInfo'] as Map)['name'],
        'app',
      );
    });

    test('tools/list follows nextCursor and keeps the ttl', () async {
      await serve((r) {
        final cursor = r.params['cursor'];
        return r.json(
          r.result({
            'resultType': 'complete',
            'tools': [fakeTool(cursor == null ? 'a' : 'b')],
            if (cursor == null) 'nextCursor': 'page2',
            if (cursor == null) 'ttlMs': 60000,
          }),
        );
      });
      final list = await McpClient(server.url).listTools();
      expect([for (final t in list.tools) t.name], ['a', 'b']);
      expect(list.ttl, const Duration(minutes: 1));
      expect(server.calls('tools/list')[1].params['cursor'], 'page2');
    });

    test('a modern error on 400 does not fall back to initialize', () async {
      await serve(
        (r) => r.json(r.error(-32020, 'Header mismatch'), status: 400),
      );
      final client = McpClient(server.url);
      await expectLater(
        client.listTools(),
        throwsA(isA<McpRpcException>().having((e) => e.code, 'code', -32020)),
      );
      expect(server.calls('initialize'), isEmpty);
      expect(client.era, McpEra.modern);
    });

    test('a 2025-only version list falls back to initialize', () async {
      final legacy = legacyHandler(
        version: '2025-11-25',
        tools: [fakeTool('t')],
      );
      await serve((r) {
        if (r.header('mcp-protocol-version') == '2026-07-28') {
          return r.json(
            r.error(-32022, 'Unsupported protocol version', {
              'supported': ['2025-11-25'],
              'requested': '2026-07-28',
            }),
            status: 400,
          );
        }
        return legacy(r);
      });
      final client = McpClient(server.url);
      final list = await client.listTools();
      expect(list.tools.single.name, 't');
      expect(client.era, McpEra.legacy);
      expect(client.protocolVersion, '2025-11-25');
    });

    test('a version list with no version Buddy speaks is refused, naming '
        'it', () async {
      await serve(
        (r) => r.json(
          r.error(-32022, 'Unsupported protocol version', {
            'supported': ['2030-01-01'],
            'requested': '2026-07-28',
          }),
          status: 400,
        ),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(
          isA<McpProtocolException>().having(
            (e) => e.message,
            'message',
            contains('2030-01-01'),
          ),
        ),
      );
      expect(server.calls('initialize'), isEmpty);
    });
  });

  group('a 2025-06-18 server', () {
    test(
      'gets initialize after a non-modern 400, then its session id',
      () async {
        await serve(legacyHandler(tools: [fakeTool('t')]));
        final client = McpClient(server.url);
        final list = await client.listTools();
        final result = await client.callTool('t', {});

        expect(list.tools.single.name, 't');
        expect(result.asText, 'legacy ran t');
        expect(client.era, McpEra.legacy);
        expect(client.protocolVersion, '2025-06-18');
        final init = server.calls('initialize').single;
        expect(init.params['protocolVersion'], '2025-11-25');
        expect(init.params['capabilities'], isEmpty);
        expect(server.calls('notifications/initialized'), hasLength(1));
        final call = server.calls('tools/call').single;
        expect(call.header('mcp-session-id'), 'session-1');
        expect(call.header('mcp-protocol-version'), '2025-06-18');
        expect(call.params.containsKey('_meta'), isFalse);
        // The era is remembered: later calls skip the modern attempt.
        expect(
          server.requests.where(
            (r) => r.header('mcp-protocol-version') == '2026-07-28',
          ),
          hasLength(1),
        );
      },
    );

    test('an empty 400 body also means a legacy server', () async {
      final legacy = legacyHandler(tools: [fakeTool('t')]);
      await serve(
        (r) => r.header('mcp-protocol-version') == '2026-07-28'
            ? r.status(400)
            : legacy(r),
      );
      expect((await McpClient(server.url).listTools()).tools, hasLength(1));
    });

    test('a forgotten session (404) starts a new one', () async {
      var session = 'one';
      var expired = false;
      await serve((r) {
        if (r.method == 'tools/call' && !expired) {
          expired = true;
          session = 'two';
          return r.status(404);
        }
        return legacyHandler(session: session)(r);
      });
      final client = McpClient(server.url);
      await client.listTools();
      expect((await client.callTool('t', {})).asText, 'legacy ran t');
      expect(server.calls('initialize'), hasLength(2));
      expect(server.calls('tools/call').last.header('mcp-session-id'), 'two');
    });

    // The TypeScript SDK's README example (up to 1.17.0 at least) and the
    // Python SDK before v1.26.0 answer a session they no longer hold with
    // 400, not the spec's 404: a restarted server (SET-56).
    test('a forgotten session answered with a JSON 400 starts a new '
        'one', () async {
      var session = 'one';
      var handshakes = 0;
      await serve((r) {
        if (r.method == 'initialize') session = 'session-${++handshakes}';
        return legacyHandler(session: session, tools: [fakeTool('t')])(r);
      });
      final client = McpClient(server.url);
      await client.listTools();
      // The server restarts: the session the client holds is gone.
      session = 'after-restart';
      expect((await client.callTool('t', {})).asText, 'legacy ran t');
      expect(server.calls('initialize'), hasLength(2));
      expect(
        server.calls('tools/call').map((c) => c.header('mcp-session-id')),
        ['session-1', 'session-2'],
      );
      // The calls after it keep the new session: no handshake each time.
      expect((await client.listTools()).tools.single.name, 't');
      expect(server.calls('initialize'), hasLength(2));
    });

    test('a forgotten session answered with a plain-text 400 starts a new '
        'one', () async {
      var session = 'one';
      var handshakes = 0;
      await serve((r) async {
        if (r.method == 'initialize') session = 'session-${++handshakes}';
        if (r.method != 'initialize' &&
            r.header('mcp-session-id') != null &&
            r.header('mcp-session-id') != session) {
          final response = r.raw.response..statusCode = 400;
          response.headers.contentType = ContentType.text;
          response.write('Bad Request: No valid session ID provided');
          return response.close();
        }
        return legacyHandler(session: session)(r);
      });
      final client = McpClient(server.url);
      await client.listTools();
      session = 'after-restart';
      expect((await client.callTool('t', {})).asText, 'legacy ran t');
      expect(server.calls('initialize'), hasLength(2));
    });

    test('a 400 that is not about the session is reported after one new '
        'session', () async {
      await serve((r) {
        if (r.method == 'tools/call') {
          return r.json(r.error(-32602, 'Bad arguments'), status: 400);
        }
        return legacyHandler()(r);
      });
      final client = McpClient(server.url);
      await client.listTools();
      await expectLater(
        client.callTool('t', {}),
        throwsA(isA<McpRpcException>().having((e) => e.code, 'code', -32602)),
      );
      // One retry, never a loop.
      expect(server.calls('tools/call'), hasLength(2));
      expect(server.calls('initialize'), hasLength(2));
    });

    test('a 400 to a request sent without a session is not retried', () async {
      await serve((r) {
        if (r.header('mcp-protocol-version') == '2026-07-28') {
          return r.status(400);
        }
        switch (r.method) {
          case 'initialize':
            // A server that gives no session id.
            return r.json(
              r.result({
                'protocolVersion': '2025-06-18',
                'capabilities': <String, Object?>{},
                'serverInfo': {'name': 'stateless', 'version': '1'},
              }),
            );
          case 'notifications/initialized':
            return r.status(202);
        }
        return r.json(r.error(-32602, 'Bad arguments'), status: 400);
      });
      await expectLater(
        McpClient(server.url).callTool('t', {}),
        throwsA(isA<McpRpcException>().having((e) => e.code, 'code', -32602)),
      );
      expect(server.calls('initialize'), hasLength(1));
      expect(
        server
            .calls('tools/call')
            .where((r) => r.header('mcp-protocol-version') != '2026-07-28'),
        hasLength(1),
      );
    });

    test('an unsupported negotiated version is refused', () async {
      await serve(legacyHandler(version: '2024-11-05'));
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpProtocolException>()),
      );
    });

    test('a 401 on notifications/initialized is a sign-in error', () async {
      final legacy = legacyHandler(tools: [fakeTool('t')]);
      await serve(
        (r) =>
            r.method == 'notifications/initialized' ? r.status(401) : legacy(r),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpAuthException>().having((e) => e.status, 'status', 401)),
      );
    });

    test('a 500 on notifications/initialized fails the handshake', () async {
      final legacy = legacyHandler(tools: [fakeTool('t')]);
      await serve(
        (r) =>
            r.method == 'notifications/initialized' ? r.status(500) : legacy(r),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpHttpException>().having((e) => e.status, 'status', 500)),
      );
    });
  });

  test('reads an SSE body, skipping notifications before the result', () async {
    await serve(
      (r) => r.sse([
        {
          'jsonrpc': '2.0',
          'method': 'notifications/progress',
          'params': {'progressToken': 1, 'progress': 0.5},
        },
        r.result({
          'resultType': 'complete',
          'content': [
            {'type': 'text', 'text': 'streamed'},
          ],
        }),
      ]),
    );
    final result = await McpClient(server.url).callTool('t', {});
    expect(result.asText, 'streamed');
    expect(result.isError, isFalse);
  });

  test('an SSE stream that ends without the answer is a protocol '
      'error', () async {
    await serve(
      (r) => r.sse([
        {
          'jsonrpc': '2.0',
          'method': 'notifications/progress',
          'params': <String, Object?>{},
        },
      ]),
    );
    final client = McpClient(server.url, timeout: const Duration(seconds: 2));
    await expectLater(
      client.callTool('t', {}),
      throwsA(
        isA<McpProtocolException>().having(
          (e) => e.message,
          'message',
          'The server sent no result.',
        ),
      ),
    );
  });

  test('a JSON body that is not UTF-8 is an unreadable reply', () async {
    await serve((r) async {
      final response = r.raw.response..statusCode = 200;
      response.headers.contentType = ContentType.json;
      response.add([0x7b, 0xff, 0xfe, 0x7d]);
      await response.close();
    });
    final client = McpClient(server.url, timeout: const Duration(seconds: 2));
    await expectLater(
      client.callTool('t', {}),
      throwsA(
        isA<McpProtocolException>().having(
          (e) => e.message,
          'message',
          'The server sent an unreadable reply.',
        ),
      ),
    );
  });

  group('tools/call results', () {
    Future<McpClient> calling(Map<String, Object?> result) async {
      await serve(modernHandler(call: (_, _) => result));
      return McpClient(server.url);
    }

    test('a JSON-RPC error is a protocol error', () async {
      await serve((r) => r.json(r.error(-32602, 'Unknown tool: nope')));
      await expectLater(
        McpClient(server.url).callTool('nope', {}),
        throwsA(
          isA<McpRpcException>()
              .having((e) => e.code, 'code', -32602)
              .having((e) => e.message, 'message', 'Unknown tool: nope'),
        ),
      );
    });

    test('isError is a tool failure the model can read', () async {
      final client = await calling({
        'content': [
          {'type': 'text', 'text': 'Date must be in the future.'},
        ],
        'isError': true,
      });
      final result = await client.callTool('t', {});
      expect(result.isError, isTrue);
      expect(result.asText, 'Date must be in the future.');
    });

    // Buddy's own failure, said in the app's language in the call's details
    // (owner, 2026-11-18, REG-263.31 A); the model gets the English.
    test('input_required fails with the fixed sentence', () async {
      await serve(
        (r) => r.json(
          r.result({
            'resultType': 'input_required',
            'inputRequests': {
              'login': {
                'method': 'elicitation/create',
                'params': <String, Object?>{},
              },
            },
          }),
        ),
      );
      await expectLater(
        McpClient(server.url).callTool('t', {}),
        throwsA(
          isA<McpInputRequiredException>().having(
            (e) => e.message,
            'message',
            "This tool needs input the app can't collect yet.",
          ),
        ),
      );
    });

    test('an unknown result type is invalid', () async {
      await serve((r) => r.json(r.result({'resultType': 'task'})));
      await expectLater(
        McpClient(server.url).callTool('t', {}),
        throwsA(isA<McpProtocolException>()),
      );
    });

    test('maps links, images and structured content', () async {
      final client = await calling({
        'content': [
          {'type': 'text', 'text': 'Found it.'},
          {
            'type': 'resource_link',
            'uri': 'https://example.com/a',
            'name': 'Page A',
          },
          {'type': 'image', 'data': 'aGk=', 'mimeType': 'image/png'},
        ],
        'structuredContent': {'ignored': 'because text exists'},
      });
      final result = await client.callTool('t', {});
      expect(result.asText, contains('Found it.'));
      expect(result.asText, contains('Link: Page A (https://example.com/a)'));
      expect(result.asText, isNot(contains('ignored')));
      expect(result.links.single.uri, 'https://example.com/a');
      expect(result.images.single.mimeType, 'image/png');
    });

    test('audio is left out and embedded resources give their text or a '
        'placeholder', () async {
      final client = await calling({
        'content': [
          {'type': 'audio', 'data': 'aGk=', 'mimeType': 'audio/wav'},
          {
            'type': 'resource',
            'resource': {'uri': 'file:///notes.md', 'text': 'Embedded notes.'},
          },
          {
            'type': 'resource',
            'resource': {'uri': 'file:///a.pdf', 'blob': 'aGk='},
          },
          {
            'type': 'resource',
            'resource': {'blob': 'aGk='},
          },
        ],
      });
      final text = (await client.callTool('t', {})).asText;
      expect(text, contains('[Audio omitted]'));
      expect(text, contains('Embedded notes.'));
      expect(text, contains('[File omitted: file:///a.pdf]'));
      expect(text, contains('[File omitted: no address]'));
      expect(text, isNot(contains('aGk=')));
    });

    test('structured content alone becomes compact JSON', () async {
      final client = await calling({
        'content': <Object>[],
        'structuredContent': {'temp': 21, 'unit': 'C'},
      });
      expect((await client.callTool('t', {})).asText, '{"temp":21,"unit":"C"}');
    });

    test('output is capped at web_fetch size', () async {
      final client = await calling({
        'content': [
          {'type': 'text', 'text': 'x' * (McpClient.maxOutputChars + 50)},
        ],
      });
      final text = (await client.callTool('t', {})).asText;
      expect(text, startsWith('x' * McpClient.maxOutputChars));
      expect(
        text,
        endsWith('[Output cut at ${McpClient.maxOutputChars} characters.]'),
      );
    });

    test('the cap never splits a surrogate pair', () {
      const max = McpClient.maxOutputChars;
      final result = McpClient.mapToolCallResult({
        'content': [
          // An emoji straddles the cut: its high half is the 100,000th unit.
          {'type': 'text', 'text': '${'x' * (max - 1)}😀 and more'},
        ],
      });
      final kept = result.asText.split('\n[Output cut at').first;
      expect(kept, 'x' * (max - 1));
      final last = kept.codeUnitAt(kept.length - 1);
      expect(last >= 0xD800 && last <= 0xDBFF, isFalse);
    });
  });

  test(
    'a tool nested deeper than 64 levels is left out with its reason',
    () async {
      Map<String, Object?> nested(int levels) {
        Map<String, Object?> node = {'type': 'string'};
        for (var i = 0; i < levels; i++) {
          node = {
            'type': 'object',
            'properties': {'x': node},
          };
        }
        return node;
      }

      await serve(
        modernHandler(
          tools: [
            fakeTool('ok', inputSchema: nested(20)),
            fakeTool('deep', inputSchema: nested(40)),
          ],
        ),
      );
      final list = await McpClient(server.url).listTools();
      expect([for (final t in list.tools) t.name], ['ok']);
      expect(list.rejected, {'deep': McpToolRejection.tooDeep});
      // Each level is two maps (the node and its properties): 1 + 2n deep.
      expect(jsonDepthExceeds(nested(32), 64), isTrue);
      expect(jsonDepthExceeds(nested(31), 64), isFalse);
    },
  );

  group('stop and timeout', () {
    test('Stop ends a modern call by closing its stream', () async {
      final closed = Completer<void>();
      await serve((r) async {
        await r.sse([], keepOpen: true);
        closed.complete();
      });
      final cancel = CancelToken();
      final call = McpClient(server.url).callTool('slow', {}, cancel: cancel);
      // Stop as soon as the call reaches the server, before its stream
      // starts: the fake must survive the early hang-up (IMP-22).
      await _until(() => server.calls('tools/call').isNotEmpty);
      cancel.cancel();
      await expectLater(call, throwsA(isA<McpCancelledException>()));
      await closed.future.timeout(const Duration(seconds: 5));
      expect(server.calls('notifications/cancelled'), isEmpty);
    });

    test('Stop sends notifications/cancelled to a legacy server', () async {
      await serve(legacyHandler(call: (r) => r.sse([], keepOpen: true)));
      final client = McpClient(server.url);
      await client.listTools();
      final cancel = CancelToken();
      final call = client.callTool('slow', {}, cancel: cancel);
      await _until(() => server.calls('tools/call').isNotEmpty);
      cancel.cancel();
      await expectLater(call, throwsA(isA<McpCancelledException>()));
      await _until(() => server.calls('notifications/cancelled').isNotEmpty);
      final note = server.calls('notifications/cancelled').single;
      expect(note.params['requestId'], server.calls('tools/call').single.id);
      expect(note.header('mcp-session-id'), 'session-1');
    });

    test('a server that never answers times out', () async {
      await serve((r) => r.sse([], keepOpen: true));
      final client = McpClient(
        server.url,
        timeout: const Duration(milliseconds: 300),
      );
      await expectLater(
        client.callTool('t', {}),
        throwsA(isA<McpTimeoutException>()),
      );
    });
  });

  test('401 and 403 are a typed sign-in error', () async {
    for (final status in [401, 403]) {
      await serve((r) => r.status(status));
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(
          isA<McpAuthException>().having((e) => e.status, 'status', status),
        ),
      );
      await server.close();
    }
  });

  group('redirects', () {
    test('another host is refused and gets no credential', () async {
      final other = await FakeMcpServer.start(modernHandler());
      addTearDown(other.close);
      await serve(
        (r) => r.status(
          307,
          headers: {'location': 'http://localhost:${other.port}/mcp?x=1'},
        ),
      );
      await expectLater(
        McpClient(
          server.url,
          headers: {'Authorization': 'Bearer secret'},
        ).listTools(),
        throwsA(
          isA<McpRedirectException>().having(
            (e) => e.origin,
            'origin',
            'http://localhost:${other.port}',
          ),
        ),
      );
      expect(other.requests, isEmpty);
    });

    test('the same origin is followed', () async {
      final modern = modernHandler(tools: [fakeTool('t')]);
      await serve(
        (r) => r.raw.uri.path == '/mcp'
            ? r.status(308, headers: {'location': '/mcp/'})
            : modern(r),
      );
      expect((await McpClient(server.url).listTools()).tools, hasLength(1));
      expect(server.requests.last.raw.uri.path, '/mcp/');
    });

    test('a redirect with no Location is an HTTP error', () async {
      await serve((r) => r.status(302));
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpHttpException>().having((e) => e.status, 'status', 302)),
      );
      expect(server.requests, hasLength(1));
    });

    test('a 303 is not followed, even on the same origin', () async {
      await serve((r) => r.status(303, headers: {'location': '/mcp/'}));
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpHttpException>().having((e) => e.status, 'status', 303)),
      );
      expect(server.requests, hasLength(1));
    });

    test('a fourth same-origin hop is refused', () async {
      await serve(
        (r) => r.status(
          307,
          headers: {'location': '/mcp/${server.requests.length}'},
        ),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(isA<McpHttpException>().having((e) => e.status, 'status', 307)),
      );
      expect(server.requests, hasLength(4));
    });
  });

  test('every saved error code reads back as the error it stands for', () {
    const errors = <Object>[
      McpAuthException(401),
      McpAuthException(403),
      McpHttpException(500),
      McpRedirectException('https://other.example'),
      McpRpcException(-32602, 'Unknown tool: a:b'),
      McpProtocolException('The server sent no result.'),
      McpNetworkException('Could not reach the server.'),
      McpTimeoutException(),
      EndpointSecurityException(EndpointSecurityReason.embeddedCredentials),
      EndpointSecurityException(EndpointSecurityReason.insecureTransport),
      FormatException('bad address'),
    ];
    for (final error in errors) {
      final code = mcpErrorCode(error);
      final back = mcpErrorFromCode(code);
      expect(back.runtimeType, error.runtimeType, reason: code);
      expect(mcpErrorCode(back), code, reason: code);
    }
    expect(
      (mcpErrorFromCode('rpc:-32602:Unknown tool: a:b') as McpRpcException)
          .message,
      'Unknown tool: a:b',
    );
    expect(mcpErrorCode(StateError('x')), 'other');
    expect(mcpErrorFromCode('other'), isA<StateError>());
  });

  test('refuses plain http to a public host and credentials in the URL', () {
    expect(() => McpClient('http://example.com/mcp'), throwsFormatException);
    expect(
      () => McpClient('https://user:pw@example.com/mcp'),
      throwsFormatException,
    );
  });

  group('x-mcp-header', () {
    test('mirrors annotated arguments and drops invalid tools', () async {
      await serve(
        modernHandler(
          tools: [
            fakeTool(
              'sql',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'region': {'type': 'string', 'x-mcp-header': 'Region'},
                  'opts': {
                    'type': 'object',
                    'properties': {
                      'dry': {'type': 'boolean', 'x-mcp-header': 'Dry'},
                    },
                  },
                  'note': {'type': 'string', 'x-mcp-header': 'Note'},
                },
              },
            ),
            fakeTool(
              'in_array',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'list': {
                    'type': 'array',
                    'items': {'type': 'string', 'x-mcp-header': 'Item'},
                  },
                },
              },
            ),
            fakeTool(
              'number',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'n': {'type': 'number', 'x-mcp-header': 'N'},
                },
              },
            ),
            fakeTool(
              'dup',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'a': {'type': 'string', 'x-mcp-header': 'X'},
                  'b': {'type': 'string', 'x-mcp-header': 'x'},
                },
              },
            ),
          ],
        ),
      );
      final client = McpClient(server.url);
      final list = await client.listTools();
      final tools = list.tools;
      expect([for (final t in tools) t.name], ['sql']);
      expect(list.rejected, {
        'in_array': McpToolRejection.badHeader,
        'number': McpToolRejection.badHeader,
        'dup': McpToolRejection.badHeader,
      });
      await client.callTool('sql', {
        'region': 'us-west1',
        'opts': {'dry': true},
        'note': 'Hello, 世界',
      }, tool: tools.single);
      final call = server.calls('tools/call').single;
      expect(call.header('mcp-param-region'), 'us-west1');
      expect(call.header('mcp-param-dry'), 'true');
      expect(
        call.header('mcp-param-note'),
        '=?base64?${base64.encode(utf8.encode('Hello, 世界'))}?=',
      );
    });

    test('header values follow the encoding rules', () {
      expect(mcpHeaderValue('us-west1'), 'us-west1');
      expect(mcpHeaderValue(' padded '), '=?base64?IHBhZGRlZCA=?=');
      expect(mcpHeaderValue('line1\nline2'), '=?base64?bGluZTEKbGluZTI=?=');
      expect(
        mcpHeaderValue('=?base64?literal?='),
        '=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?=',
      );
    });
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
