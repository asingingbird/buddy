import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/app_build_info.dart';
import '../../core/remote_endpoint.dart';
import '../../core/user_agent.dart';
import '../../domain/llm/message.dart' show ToolStep;
import '../llm/api_client.dart' show isUntrustedCertificate, redirectOrigin;
import '../llm/sse_parser.dart';
import '../network/proxy_tunnel.dart' show proxyExceptionIn;
import '../web/web_fetcher.dart';
import 'mcp_images.dart';
import 'mcp_server.dart' show McpImage, McpResourceLink, McpToolResult;
import 'mcp_tool_source.dart';

/// Which protocol generation a server speaks (MCP 2026-07-28 "Versioning").
enum McpEra {
  /// 2026-07-28 and later: stateless, per-request `_meta`.
  modern,

  /// 2025-03-26 to 2025-11-25: an `initialize` handshake and a session id.
  legacy,
}

/// One `tools/list`, every page of it.
class McpToolList {
  const McpToolList(this.tools, {this.ttl, this.rejected = const {}});
  final List<McpToolInfo> tools;

  /// How long the server says the list stays valid (`ttlMs`), when it says.
  final Duration? ttl;

  /// Tools Buddy left out, by name, with why (for Settings).
  final Map<String, String> rejected;
}

/// Why a listed tool is left out.
abstract final class McpToolRejection {
  static const tooDeep =
      'Its definition is nested more than ${McpClient.maxSchemaDepth} levels '
      'deep.';
  static const badHeader = 'Its x-mcp-header annotations break the MCP rules.';
}

/// Whether [value] nests maps and lists more than [limit] levels deep,
/// checked without recursion so a hostile document can't exhaust the stack.
bool jsonDepthExceeds(Object? value, int limit) {
  final stack = <(Object?, int)>[(value, 0)];
  while (stack.isNotEmpty) {
    final (node, depth) = stack.removeLast();
    final children = switch (node) {
      final Map<Object?, Object?> m => m.values,
      final List<Object?> l => l,
      _ => null,
    };
    if (children == null) continue;
    if (depth + 1 > limit) return true;
    for (final child in children) {
      stack.add((child, depth + 1));
    }
  }
  return false;
}

/// A JSON-RPC client for one remote MCP server over Streamable HTTP, tools
/// only (MCP_PLAN §5.0, §5.1; decision 11: no SDK dependency).
///
/// - Tries a 2026-07-28 request first; a 4xx without a recognised modern
///   error body means a legacy server, which gets `initialize` (2025-11-25,
///   accepting 2025-06-18 and 2025-03-26) and its `Mcp-Session-Id`.
/// - Reads JSON or SSE bodies, sends `Mcp-Method`/`Mcp-Name` (and the
///   `Mcp-Param-*` headers a tool's `x-mcp-header` asks for) and a
///   `User-Agent` that names no app ([neutralUserAgent]): a Cloudflare-fronted
///   server refuses a library's default agent (docs/MCP_PLAN.md).
/// - Names itself "app" in `clientInfo`: the spec requires a name and a
///   version, not an identifying one (owner, 2026-11-26: no request tells a
///   service it comes from Buddy).
/// - Declares no client capabilities.
/// - Every call has one [timeout] deadline; Stop ends it. A modern server
///   takes the closed stream as the cancellation; a legacy one also gets
///   `notifications/cancelled`. A legacy handshake, which every call
///   waiting for the session shares, has its own deadline: a call's Stop or
///   timeout ends only that call's wait, and the handshake stops once no
///   call waits for it (REG-284 line 9).
/// - Redirects are followed only within the same origin, so the credential
///   never reaches another host and a public host cannot send Buddy to a
///   private address.
class McpClient {
  /// [withKey] is the server's own word that a key goes with its requests
  /// beyond [headers]: a key in the address's path, which the address alone
  /// can't show (REG-321 line 3).
  McpClient(
    String url, {
    Map<String, String> headers = const {},
    bool withKey = false,
    Dio? dio,
    this.timeout = defaultTimeout,
  }) : endpoint = _endpoint(url, withKey: withKey || headers.isNotEmpty),
       _auth = Map.unmodifiable(headers),
       _dio = dio ?? _defaultDio(),
       _ownsDio = dio == null;

  static const defaultTimeout = Duration(seconds: 30);
  static const modernVersion = '2026-07-28';
  static const legacyVersions = ['2025-11-25', '2025-06-18', '2025-03-26'];
  static const userAgent = neutralUserAgent;

  /// The most text one call returns to the model: web_fetch's per-call size.
  static const maxOutputChars = WebFetcher.maxChunkChars;
  static const maxBodyBytes = WebFetcher.maxDownloadBytes;

  /// The deepest a tool's definition may nest (maps and lists).
  static const maxSchemaDepth = 64;

  /// The longest `ttlMs` taken as given; a longer one counts as none, like a
  /// negative one. Past what a date can hold it would make every list fail
  /// once taken, with nothing recorded (REG-263 line 20).
  static const maxListTtl = Duration(days: 365);

  /// Codes only a 2026-era server sends: HeaderMismatch,
  /// MissingRequiredClientCapability, UnsupportedProtocolVersion.
  static const _modernErrors = {-32020, -32021, -32022};
  static const _maxRedirects = 3;
  static const _maxPages = 50;

  final Uri endpoint;
  final Duration timeout;
  final Map<String, String> _auth;
  final Dio _dio;
  final bool _ownsDio;

  McpEra? _era;
  String? _version;
  String? _sessionId;
  _Handshake? _initializing;
  var _nextId = 1;
  bool _closed = false;
  final _calls = <_Call>{};

  /// The era the server answered in; null before the first request.
  McpEra? get era => _era;

  /// The protocol version in use; null before the first request.
  String? get protocolVersion => _version;

  /// The server's address, refused when unsafe. A key goes with the request
  /// when [withKey] (a token or header value, or a key in the address) or
  /// when the address has a query, where a key in the URL goes: a key never
  /// goes over plain HTTP beyond this device (owner, 2026-11-29, LAN-HTTP C).
  static Uri _endpoint(String url, {required bool withKey}) {
    final query = Uri.tryParse(url.trim())?.hasQuery ?? false;
    final uri = Uri.parse(
      requireConfiguredRemoteEndpoint(url, withKey: withKey || query),
    );
    if ((uri.scheme != 'https' && uri.scheme != 'http') || uri.host.isEmpty) {
      throw const FormatException('Use an http or https address with a host.');
    }
    return uri;
  }

  static Dio _defaultDio() => Dio(
    BaseOptions(
      connectTimeout: defaultTimeout,
      followRedirects: false,
      validateStatus: (_) => true,
      responseType: ResponseType.stream,
    ),
  );

  /// `tools/list`, following `nextCursor` to the last page. A tool whose
  /// definition is nested deeper than [maxSchemaDepth] (a hostile schema
  /// could exhaust the stack when hashed or checked) or whose `x-mcp-header`
  /// annotations break the spec's rules (the Streamable HTTP transport
  /// requires leaving it out) is listed in [McpToolList.rejected] instead.
  /// The first page's `ttlMs` is the list's [McpToolList.ttl], up to
  /// [maxListTtl].
  Future<McpToolList> listTools({CancelToken? cancel}) =>
      _deadline(cancel, _listTools);

  Future<McpToolList> _listTools(_Call call) async {
    final tools = <McpToolInfo>[];
    final rejected = <String, String>{};
    final seen = <String>{};
    Duration? ttl;
    String? cursor;
    for (var page = 0; page < _maxPages; page++) {
      final result = await _request(call, 'tools/list', {'cursor': ?cursor});
      _requireComplete(result);
      final ttlMs = result['ttlMs'];
      if (page == 0 &&
          ttlMs is int &&
          ttlMs >= 0 &&
          ttlMs <= maxListTtl.inMilliseconds) {
        ttl = Duration(milliseconds: ttlMs);
      }
      for (final raw in (result['tools'] as List?) ?? const []) {
        final name = raw is Map && raw['name'] is String
            ? raw['name'] as String
            : null;
        if (name == null || !seen.add(name)) continue;
        if (jsonDepthExceeds(raw, maxSchemaDepth)) {
          rejected[name] = McpToolRejection.tooDeep;
          continue;
        }
        final tool = McpToolInfo.fromJson(raw);
        if (tool == null) continue;
        if (mcpHeaderParams(tool.inputSchema) == null) {
          rejected[name] = McpToolRejection.badHeader;
          continue;
        }
        tools.add(tool);
      }
      final next = result['nextCursor'];
      if (next is! String || next.isEmpty || next == cursor) break;
      cursor = next;
    }
    return McpToolList(tools, ttl: ttl, rejected: rejected);
  }

  /// `tools/call`. [tool] is the listed definition, whose `x-mcp-header`
  /// parameters are mirrored into `Mcp-Param-*` headers.
  Future<McpToolResult> callTool(
    String name,
    Map<String, dynamic> args, {
    McpToolInfo? tool,
    CancelToken? cancel,
  }) => _deadline(cancel, (call) async {
    final params = tool == null ? null : mcpHeaderParams(tool.inputSchema);
    final headers = <String, String>{};
    for (final (path, header) in params ?? const <(List<String>, String)>[]) {
      final value = _headerParamValue(args, path);
      if (value != null) headers['Mcp-Param-$header'] = mcpHeaderValue(value);
    }
    final result = await _request(
      call,
      'tools/call',
      {'name': name, 'arguments': args},
      name: name,
      headers: headers,
    );
    return mapToolCallResult(result);
  });

  /// Maps a `tools/call` result for the model (MCP_PLAN §5.0 "Result
  /// mapping"): text items as text, `structuredContent` as compact JSON when
  /// there is no text, links and images for the tool card, capped at
  /// [maxOutputChars]. The call's details get the server's own text, without
  /// Buddy's notes about pictures, audio and files ([McpToolResult.display];
  /// REG-276.8 A). A `content` that isn't a list is not MCP: an
  /// [McpProtocolException], as [McpToolSource.callTool] promises
  /// (REG-263 line 31). An `input_required` result asks for input Buddy
  /// can't collect yet: an [McpInputRequiredException] (REG-263.31 A).
  static McpToolResult mapToolCallResult(Map<String, dynamic> result) {
    final type = result['resultType'];
    if (type == 'input_required') throw const McpInputRequiredException();
    _requireComplete(result);
    final content = result['content'];
    if (content != null && content is! List) {
      throw const McpProtocolException('The server sent an unreadable reply.');
    }
    final parts = <String>[];
    // The parts the server wrote, for the call's details: [parts] without
    // Buddy's notes to the model.
    final own = <String>[];
    final links = <McpResourceLink>[];
    final images = <McpImage>[];
    var shownImages = 0;
    for (final item in (content as List?) ?? const []) {
      if (item is! Map) continue;
      switch (item['type']) {
        case 'text':
          if (item['text'] case final String text) {
            parts.add(text);
            own.add(text);
          }
        case 'image':
          final mime = item['mimeType'] is String
              ? item['mimeType'] as String
              : 'image';
          if (item['data'] case final String data) {
            images.add(McpImage(data: data, mimeType: mime));
          }
          final shown =
              shownImages < ToolStep.maxImages &&
              item['data'] is String &&
              mcpImageShown(item['data'] as String);
          if (shown) shownImages++;
          parts.add(
            '[Image: $mime, ${shown ? 'shown' : 'not shown'} to the user]',
          );
        case 'audio':
          parts.add('[Audio omitted]');
        case 'resource_link':
          if (item['uri'] case final String uri) {
            final name = item['name'] is String ? item['name'] as String : '';
            links.add(
              McpResourceLink(
                uri: uri,
                name: name,
                mimeType: item['mimeType'] is String
                    ? item['mimeType'] as String
                    : null,
              ),
            );
            final line = name.isEmpty ? 'Link: $uri' : 'Link: $name ($uri)';
            parts.add(line);
            own.add(line);
          }
        case 'resource':
          final resource = item['resource'];
          if (resource is Map) {
            if (resource['text'] case final String text) {
              parts.add(text);
              own.add(text);
            } else {
              parts.add('[File omitted: ${resource['uri'] ?? 'no address'}]');
            }
          }
      }
    }
    final structured = result['structuredContent'];
    var text = parts.where((p) => p.isNotEmpty).join('\n\n');
    var shown = own.where((p) => p.isNotEmpty).join('\n\n');
    if (text.isEmpty && structured != null) {
      text = shown = jsonEncode(structured);
    }
    if (text.length > maxOutputChars) {
      text =
          '${_cut(text)}\n'
          '[Output cut at $maxOutputChars characters.]';
    }
    return McpToolResult(
      structured,
      isError: result['isError'] == true,
      text: text,
      display: _cut(shown),
      links: links,
      images: images,
    );
  }

  /// [text] up to [maxOutputChars], never splitting a surrogate pair: half
  /// of one is not a valid string.
  static String _cut(String text) {
    if (text.length <= maxOutputChars) return text;
    var cut = maxOutputChars;
    final last = text.codeUnitAt(cut - 1);
    if (last >= 0xD800 && last <= 0xDBFF) cut--;
    return text.substring(0, cut);
  }

  /// A result type the client doesn't know is invalid (spec "ResultType");
  /// an absent one is a legacy server's complete result.
  static void _requireComplete(Map<String, dynamic> result) {
    final type = result['resultType'];
    if (type != null && type != 'complete') {
      throw McpProtocolException('The server sent a "$type" result.');
    }
  }

  /// Closes the HTTP connections of a client that made its own [Dio]. The
  /// calls it cuts off, and any made after, could not reach the server: the
  /// user pressed no Stop (REG-303 line 8).
  void close() {
    _closed = true;
    for (final call in [..._calls, ?_initializing?.call]) {
      call
        ..closed = true
        ..token.cancel();
    }
    if (_ownsDio) _dio.close(force: true);
  }

  // ---- requests -----------------------------------------------------------

  static const _clientInfo = {'name': 'app', 'version': appVersionName};

  static Map<String, dynamic> get _meta => {
    'io.modelcontextprotocol/protocolVersion': modernVersion,
    'io.modelcontextprotocol/clientInfo': _clientInfo,
    'io.modelcontextprotocol/clientCapabilities': <String, dynamic>{},
  };

  static Map<String, dynamic> _message(
    int id,
    String method,
    Map<String, dynamic> params,
  ) => {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params};

  /// Runs [body] under one [timeout] deadline that [cancel] can also end.
  Future<T> _deadline<T>(
    CancelToken? cancel,
    Future<T> Function(_Call call) body,
  ) async {
    if (cancel?.isCancelled ?? false) throw const McpCancelledException();
    if (_closed) throw _unreachable;
    final call = _Call();
    _calls.add(call);
    unawaited(cancel?.whenCancel.then((_) => call.token.cancel()));
    final timer = Timer(timeout, () {
      call.timedOut = true;
      call.token.cancel();
    });
    try {
      return await body(call);
    } on McpException catch (e) {
      final pending = call.legacyRequestId;
      if (pending != null &&
          (e is McpCancelledException || e is McpTimeoutException)) {
        _notifyCancelled(pending);
      }
      rethrow;
    } finally {
      timer.cancel();
      _calls.remove(call);
    }
  }

  Future<Map<String, dynamic>> _request(
    _Call call,
    String method,
    Map<String, dynamic> params, {
    String? name,
    Map<String, String> headers = const {},
  }) async {
    if (_era != McpEra.legacy) {
      final result = await _modern(call, method, params, name, headers);
      if (result != null) return result;
    }
    for (var attempt = 0; ; attempt++) {
      await _ensureSession(call);
      final session = _sessionId;
      final id = _nextId++;
      call.legacyRequestId = id;
      final reply = await _post(
        call,
        _message(id, method, params),
        _legacyHeaders(method, name, headers),
      );
      call.legacyRequestId = null;
      // A legacy server forgets sessions (a restart, a time-out): 404 means
      // start a new one, and so does 400 from servers built on older SDKs,
      // which answer a session they no longer hold with it (the TypeScript
      // SDK's README example up to 1.17.0 at least, the Python SDK before
      // v1.26.0; SET-56). A request refused with either never ran, so its
      // one retry runs nothing twice; a 400 for another reason comes again
      // and is reported.
      if ((reply.status == 404 || reply.status == 400) &&
          session != null &&
          attempt == 0) {
        // Another caller may already be renewing this same expired session.
        if (_sessionId == session) {
          _sessionId = null;
          _initializing = null;
        }
        continue;
      }
      return _result(reply);
    }
  }

  /// One 2026-07-28 request. Null when the answer shows a legacy server.
  Future<Map<String, dynamic>?> _modern(
    _Call call,
    String method,
    Map<String, dynamic> params,
    String? name,
    Map<String, String> headers,
  ) async {
    final reply = await _post(
      call,
      _message(_nextId++, method, {...params, '_meta': _meta}),
      {
        'MCP-Protocol-Version': modernVersion,
        'Mcp-Method': method,
        if (name != null) 'Mcp-Name': mcpHeaderValue(name),
        ...headers,
      },
    );
    final error = reply.error;
    if (_era == null) {
      if (error?.code == -32022) {
        final data = reply.message?['error']?['data'];
        final supported = [
          for (final v
              in (data is Map ? data['supported'] : null) as List? ?? const [])
            if (v is String) v,
        ];
        // A server that speaks only 2025 versions needs `initialize`.
        if (supported.any(legacyVersions.contains)) return null;
        throw McpProtocolException(
          'The server speaks protocol ${supported.join(', ')}, which the app '
          "doesn't support.",
        );
      }
      final modernError =
          error != null &&
          (_modernErrors.contains(error.code) ||
              (reply.status == 404 && error.code == -32601));
      if (const {400, 404, 405}.contains(reply.status) && !modernError) {
        return null;
      }
      if (modernError || (reply.status >= 200 && reply.status < 300)) {
        _era = McpEra.modern;
        _version = modernVersion;
      }
    }
    return _result(reply);
  }

  /// Waits for the legacy session, starting the handshake when none is
  /// under way. [call]'s Stop or timeout ends its wait only; the last call
  /// waiting to stop also stops the handshake.
  Future<void> _ensureSession(_Call call) async {
    final handshake = _initializing ??= _startHandshake();
    handshake.waiters++;
    try {
      await _untilStopped(call, handshake.done);
    } finally {
      if (--handshake.waiters == 0 && !handshake.finished) {
        if (identical(_initializing, handshake)) _initializing = null;
        handshake.call.token.cancel();
      }
    }
  }

  /// Runs [_initialize] under its own [timeout] deadline, not a caller's.
  _Handshake _startHandshake() {
    final handshake = _Handshake();
    final call = handshake.call;
    final timer = Timer(timeout, () {
      call.timedOut = true;
      call.token.cancel();
    });
    handshake.done = () async {
      try {
        await _initialize(call);
      } on Object {
        if (identical(_initializing, handshake)) _initializing = null;
        rethrow;
      } finally {
        timer.cancel();
        handshake.finished = true;
      }
    }();
    // A handshake stopped after its last waiter left fails unheard.
    handshake.done.ignore();
    return handshake;
  }

  /// [future]'s outcome, or [call]'s Stop or timeout if that comes first.
  static Future<T> _untilStopped<T>(_Call call, Future<T> future) {
    final done = Completer<T>();
    future.then(
      (value) {
        if (!done.isCompleted) done.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    unawaited(
      call.token.whenCancel.then((_) {
        if (done.isCompleted) return;
        done.completeError(_cutOff(call));
      }),
    );
    return done.future;
  }

  /// The legacy handshake: `initialize`, its session id, `initialized`.
  Future<void> _initialize(_Call call) async {
    _sessionId = null;
    final reply = await _post(
      call,
      _message(_nextId++, 'initialize', {
        'protocolVersion': legacyVersions.first,
        'capabilities': <String, dynamic>{},
        'clientInfo': _clientInfo,
      }),
      const {'Mcp-Method': 'initialize'},
    );
    final result = _result(reply);
    final version = result['protocolVersion'];
    if (version is! String || !legacyVersions.contains(version)) {
      throw McpProtocolException(
        "The server speaks protocol $version, which the app doesn't support.",
      );
    }
    _era = McpEra.legacy;
    _version = version;
    _sessionId = reply.headers.value('mcp-session-id');
    final ack = await _post(call, {
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    }, _legacyHeaders('notifications/initialized', null, const {}));
    if (ack.status == 401 || ack.status == 403) {
      throw McpAuthException(ack.status);
    }
    if (ack.status < 200 || ack.status >= 300) {
      throw McpHttpException(ack.status);
    }
  }

  Map<String, String> _legacyHeaders(
    String method,
    String? name,
    Map<String, String> extra,
  ) => {
    'Mcp-Session-Id': ?_sessionId,
    // 2025-03-26 predates the version header.
    if (_version != null && _version != '2025-03-26')
      'MCP-Protocol-Version': _version!,
    'Mcp-Method': method,
    if (name != null) 'Mcp-Name': mcpHeaderValue(name),
    ...extra,
  };

  /// Tells a legacy server that request [id] was stopped. Best effort: the
  /// call has already ended for the user.
  void _notifyCancelled(int id) {
    final call = _Call();
    final timer = Timer(const Duration(seconds: 5), call.token.cancel);
    unawaited(
      _post(
        call,
        {
          'jsonrpc': '2.0',
          'method': 'notifications/cancelled',
          'params': {'requestId': id, 'reason': 'The user stopped it.'},
        },
        _legacyHeaders('notifications/cancelled', null, const {}),
      ).then<void>((_) {}, onError: (Object _) {}).whenComplete(timer.cancel),
    );
  }

  static Map<String, dynamic> _result(_Reply reply) {
    if (reply.status == 401 || reply.status == 403) {
      throw McpAuthException(reply.status);
    }
    if (reply.error case final error?) {
      throw McpRpcException(error.code, error.message);
    }
    if (reply.status < 200 || reply.status >= 300) {
      throw McpHttpException(reply.status);
    }
    final result = reply.message?['result'];
    if (result is! Map<String, dynamic>) {
      throw const McpProtocolException('The server sent no result.');
    }
    return result;
  }

  // ---- HTTP ---------------------------------------------------------------

  /// POSTs [body] and reads the JSON-RPC reply to it, following redirects
  /// that stay on the same origin.
  Future<_Reply> _post(
    _Call call,
    Map<String, dynamic> body,
    Map<String, String> headers,
  ) async {
    var uri = endpoint;
    for (var hop = 0; ; hop++) {
      final Response<ResponseBody> response;
      try {
        response = await _dio.postUri<ResponseBody>(
          uri,
          data: jsonEncode(body),
          cancelToken: call.token,
          options: Options(
            headers: {
              ..._auth,
              ...headers,
              'Content-Type': 'application/json',
              'Accept': 'application/json, text/event-stream',
              'User-Agent': userAgent,
            },
            responseType: ResponseType.stream,
            followRedirects: false,
            validateStatus: (_) => true,
          ),
        );
      } on DioException catch (e) {
        throw _dioError(call, e);
      }
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        _drop(response.data?.stream);
        final location = response.headers.value('location');
        final target = location == null ? null : Uri.tryParse(location);
        final next = target == null ? null : uri.resolveUri(target);
        if (next == null) throw McpHttpException(status);
        if (next.scheme != uri.scheme ||
            next.host != uri.host ||
            next.port != uri.port) {
          throw McpRedirectException(redirectOrigin(uri, location));
        }
        if (!const {301, 302, 307, 308}.contains(status) ||
            hop >= _maxRedirects) {
          throw McpHttpException(status);
        }
        uri = next;
        continue;
      }
      final message = await _readMessage(call, response, body['id']);
      return _Reply(status, message, response.headers);
    }
  }

  /// The JSON-RPC message answering request [id]: the JSON body, or the
  /// matching message on an SSE stream (notifications before it are skipped).
  Future<Map<String, dynamic>?> _readMessage(
    _Call call,
    Response<ResponseBody> response,
    Object? id,
  ) async {
    final stream = response.data?.stream;
    if (stream == null) return null;
    var total = 0;
    final bytes = stream.map<List<int>>((chunk) {
      total += chunk.length;
      if (total > maxBodyBytes) {
        throw const McpProtocolException('The server sent too much data.');
      }
      return chunk;
    });
    final sse = (response.headers.value('content-type') ?? '')
        .toLowerCase()
        .contains('text/event-stream');
    if (id == null && !sse) {
      _drop(stream);
      return null;
    }
    final done = Completer<Map<String, dynamic>?>();
    void fail(Object error) {
      if (done.isCompleted) return;
      done.completeError(switch (error) {
        McpException() => error,
        DioException() => _dioError(call, error),
        _ => const McpProtocolException('The server sent an unreadable reply.'),
      });
    }

    final StreamSubscription<Object> sub;
    if (sse) {
      late final StreamSubscription<String> events;
      events = parseSseData(utf8.decoder.bind(bytes)).listen(
        (payload) {
          final message = _decode(payload);
          if (message != null &&
              message['id'] == id &&
              (message.containsKey('result') || message.containsKey('error'))) {
            if (!done.isCompleted) done.complete(message);
            _discard(events.cancel());
          }
        },
        onError: fail,
        onDone: () {
          if (!done.isCompleted) done.complete(null);
        },
        cancelOnError: true,
      );
      sub = events;
    } else {
      final buffer = BytesBuilder(copy: false);
      sub = bytes.listen(
        buffer.add,
        onError: fail,
        onDone: () {
          if (done.isCompleted) return;
          try {
            done.complete(_decode(utf8.decode(buffer.takeBytes())));
          } on FormatException catch (e) {
            fail(e);
          }
        },
        cancelOnError: true,
      );
    }
    unawaited(
      call.token.whenCancel.then((_) {
        fail(_cutOff(call));
        // Closing the stream is how a 2026 server learns of the cancel.
        _discard(sub.cancel());
      }),
    );
    return done.future;
  }

  /// Stops reading [stream], ignoring anything it does after.
  static void _drop(Stream<Object?>? stream) =>
      _discard(stream?.listen(null, onError: (Object _) {}).cancel());

  /// A cancelled read's cleanup can fail with the cancellation; nobody waits
  /// for it.
  static void _discard(Future<void>? cleanup) => cleanup?.ignore();

  static Map<String, dynamic>? _decode(String text) {
    if (text.trim().isEmpty) return null;
    try {
      final value = jsonDecode(text);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  static const _unreachable = McpClosedException();

  /// Why [call]'s request was cut off: its time ran out, the client was
  /// closed (the server deleted or saved again), or the user's Stop.
  static McpException _cutOff(_Call call) => call.timedOut
      ? const McpTimeoutException()
      : call.closed
      ? _unreachable
      : const McpCancelledException();

  /// Never carries the request URL, which may hold the server's secret.
  static McpException _dioError(_Call call, DioException e) {
    if (CancelToken.isCancel(e)) {
      return _cutOff(call);
    }
    // The user's proxy failed, not the server: asked first, as every other
    // mapper does, since dio files a proxy failure whose words hold "timed
    // out" (a SOCKS5 reply 6, an OS error, an HTTP proxy's own reason) as
    // a connection time-out.
    if (proxyExceptionIn(e) case final proxy?) {
      return McpNetworkException('Could not reach the server.', proxy: proxy);
    }
    // A certificate this device doesn't trust reaches MCP's own certificate
    // case: dio files it as unknown around the TLS error, not badCertificate
    // (owner, 2026-11-30, LLM-58.1 A).
    if (isUntrustedCertificate(e)) return const McpCertificateException();
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => const McpTimeoutException(),
      // The network failed, not Buddy's own cut-off ([_unreachable]): the
      // server's status records it.
      _ => const McpNetworkException('Could not reach the server.'),
    };
  }
}

/// The legacy handshake the calls waiting for a session share.
class _Handshake {
  final call = _Call();
  late final Future<void> done;

  /// How many calls wait for it.
  var waiters = 0;
  var finished = false;
}

/// One call's cancellation state.
class _Call {
  final token = CancelToken();
  var timedOut = false;

  /// Cut off by [McpClient.close], not by the user's Stop.
  var closed = false;

  /// The legacy request in flight, for `notifications/cancelled`.
  int? legacyRequestId;
}

class _Reply {
  _Reply(this.status, this.message, this.headers);
  final int status;
  final Map<String, dynamic>? message;
  final Headers headers;

  ({int code, String message})? get error {
    final error = message?['error'];
    if (error is! Map || error['code'] is! int) return null;
    return (
      code: error['code'] as int,
      message: error['message'] is String ? error['message'] as String : '',
    );
  }
}

// ---- x-mcp-header (Streamable HTTP § Custom Headers from Tool Parameters) --

final _token = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// Keywords whose values are data, not schemas.
const _dataKeywords = {'const', 'enum', 'default', 'examples'};

/// The `x-mcp-header` parameters of [schema] as (property path, header name),
/// or null when an annotation breaks the spec's rules: empty or not a header
/// token, a duplicate (ignoring case), on a type other than string, integer or
/// boolean, or reachable other than through a chain of `properties`.
List<(List<String>, String)>? mcpHeaderParams(Map<String, dynamic> schema) {
  final found = <(List<String>, String)>[];
  final names = <String>{};
  // [path] is null where the node is not statically reachable.
  bool visit(Object? node, List<String>? path) {
    if (node is List) return node.every((n) => visit(n, null));
    if (node is! Map) return true;
    if (node.containsKey('x-mcp-header')) {
      final header = node['x-mcp-header'];
      if (path == null || path.isEmpty) return false;
      if (header is! String ||
          !_token.hasMatch(header) ||
          !names.add(header.toLowerCase()) ||
          !const {'string', 'integer', 'boolean'}.contains(node['type'])) {
        return false;
      }
      found.add((path, header));
    }
    for (final MapEntry(:key, :value) in node.entries) {
      if (key == 'x-mcp-header' || _dataKeywords.contains(key)) continue;
      if (key == 'properties' && value is Map) {
        for (final p in value.entries) {
          if (!visit(p.value, path == null ? null : [...path, '${p.key}'])) {
            return false;
          }
        }
      } else if (!visit(value, null)) {
        return false;
      }
    }
    return true;
  }

  return visit(schema, const []) ? found : null;
}

/// [value] as a header value: as is when it is plain visible ASCII, else the
/// spec's `=?base64?…?=` form (also for a value that looks like that form).
String mcpHeaderValue(String value) {
  final plain =
      value.codeUnits.every((c) => c == 0x09 || (c >= 0x20 && c <= 0x7e)) &&
      value.trim() == value &&
      !(value.startsWith('=?base64?') && value.endsWith('?='));
  return plain ? value : '=?base64?${base64.encode(utf8.encode(value))}?=';
}

/// The argument at [path] as a header value; null when absent or not a
/// string, integer or boolean.
String? _headerParamValue(Map<String, dynamic> args, List<String> path) {
  Object? value = args;
  for (final key in path) {
    if (value is! Map) return null;
    value = value[key];
  }
  return switch (value) {
    final String s => s,
    final bool b => '$b',
    final int i => '$i',
    final double d when d.isFinite && d == d.truncateToDouble() =>
      '${d.toInt()}',
    _ => null,
  };
}
