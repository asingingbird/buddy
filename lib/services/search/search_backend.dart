import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:intl/intl.dart';

import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../domain/llm/llm.dart' show LlmError;
import '../../domain/search/search.dart';
import '../llm/api_client.dart'
    show isUntrustedCertificate, providerRedirectError;
import '../network/proxy_tunnel.dart' show proxyExceptionIn;

/// A web-search provider. Lives in `services/` (the layer allowed HTTP + keys).
/// Implementations throw [SearchException] (classified) so [SearchService] can
/// rotate to the next key/engine on rate-limit or auth failures.
///
/// [search] accepts an optional [baseUrlOverride]: when set, the backend hits
/// that endpoint instead of its built-in default — so any engine can be pointed
/// at a self-hosted proxy or a gateway without a new backend class.
abstract class SearchBackend {
  /// Stable id (e.g. `tavily`) used for key storage + settings.
  String get id;

  /// Human label for settings UI.
  String get label;

  /// The official/default endpoint this backend hits when no override is set.
  /// Surfaced to the settings UI as the URL field's placeholder so the user
  /// can see what the override would replace. Empty for backends that require
  /// an override (e.g. the generic gateway with no built-in host).
  String get defaultEndpoint;

  /// Whether this backend needs an API key to run. Key-based engines (Tavily,
  /// Brave, Perplexity, Gateway) return true (the default) and are skipped when
  /// the user has stored no key. A keyless engine (e.g. Parallel's free MCP)
  /// returns false so it runs as a zero-config fallback with `apiKey: ''`.
  bool get requiresKey => true;

  /// Runs a search. Throws [SearchException] on failure. [baseUrlOverride], when
  /// non-empty, replaces the backend's default endpoint.
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  });
}

/// Maps a DioException to a classified [SearchException].
///
/// Detection is **combined**: the HTTP status is the primary signal, but
/// providers diverge wildly from the spec (all live-verified) so the response
/// body is a fallback signal for non-standard codes:
///   * Tavily usage cap  → **432**, body "exceeds this API key's set usage limit"
///   * Brave usage cap   → **402**, body `USAGE_LIMIT_EXCEEDED` / "Usage limit exceeded."
///   * Brave bad key     → **422**, body `SUBSCRIPTION_TOKEN_INVALID`
///   * Tavily bad key    → **401**, body "missing or invalid API key"
///
/// Classification precedence (most-specific first), after a refused redirect,
/// the user's proxy and a certificate this device doesn't trust (→ other):
///   1. transport-level (timeout/connection/cancel) → [SearchErrorKind.transient]
///   2. standard/known rate-limit codes + rate-limit body phrasing → rateLimited
///   3. standard/known auth codes + auth body phrasing → authInvalid
///   4. 5xx server errors → transient (retryable)
///   5. everything else (4xx client, parse) → other
/// Rate-limit is checked before auth (a capped key is still valid, just
/// throttled), and before the generic 5xx bucket.
/// dart:io exception class names that indicate a transient network failure
/// (DNS/socket/TLS) rather than a real parse bug, when Dio wraps them under
/// [DioExceptionType.unknown]. Compared by name (not `is`) so this file never
/// imports dart:io — see [classifySearchError].
const _dartIoNetworkExceptionNames = {
  'SocketException',
  'HttpException',
  'HandshakeException',
  'TlsException',
};

/// What the model is told for each transport failure ([classifySearchError]).
const _transportFailures = {
  DioExceptionType.connectionTimeout: 'the connection was not made in time.',
  DioExceptionType.sendTimeout: 'the request was not sent in time.',
  DioExceptionType.receiveTimeout: 'the answer did not come in time.',
  DioExceptionType.connectionError: 'the connection failed.',
};

/// A refused redirect keeps its origin-only provider failure for UI feedback.
class SearchRedirectRefused extends SearchException {
  SearchRedirectRefused(this.error)
    : super(SearchErrorKind.other, error.message);

  final LlmError error;
}

class SearchRateLimit extends SearchException {
  const SearchRateLimit(
    super.kind,
    super.message, {
    this.retryAfter,
    this.quota = false,
  });
  final Duration? retryAfter;
  final bool quota;
}

SearchException classifySearchError(DioException e) {
  final status = e.response?.statusCode;
  final body = e.response?.data?.toString() ?? e.message ?? '';
  final lower = body.toLowerCase();
  final redirect = providerRedirectError(e);
  if (redirect != null) {
    return SearchRedirectRefused(redirect);
  }
  // A connection the user's proxy couldn't make: a network failure like any
  // other, but dio's message holds the proxy's own sentence with its
  // address, and this message goes to the model ('Web search failed: …'),
  // which is told what failed, never where the proxy is (DATA-61).
  if (proxyExceptionIn(e) case final proxy?) {
    return SearchException(
      SearchErrorKind.transient,
      'Network ${e.type.name}: ${proxy.messageWithoutAddress}',
      cause: proxy,
    );
  }
  // A certificate this device doesn't trust: named to the model, as Chat
  // names it, not called a network error (owner, 2026-12-01,
  // BD-LLM-MAPPING B). Trying the same key again can't change it.
  if (isUntrustedCertificate(e)) {
    AppLog.error('search', 'untrusted certificate', e.error ?? e.message);
    return const SearchException(
      SearchErrorKind.other,
      "The server's certificate isn't trusted on this device.",
    );
  }

  // 1. Transport-level failures — no usable HTTP response. Retryable. Told
  // in fixed words: dio's message and the wrapped dart:io error carry the
  // operating system's own text (in the system's language on Windows), its
  // error number and the address asked for, and this message goes to the
  // model (LLM-54 line 2). The detail stays in the debug log.
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.connectionError:
      AppLog.error('search', 'network ${e.type.name}', e.message ?? e.error);
      return SearchException(
        SearchErrorKind.transient,
        'Network ${e.type.name}: ${_transportFailures[e.type]}',
      );
    case DioExceptionType.unknown:
      // Dio buckets DNS-resolution + socket + TLS failures under `unknown`,
      // wrapping the underlying dart:io exception. Those are transient network
      // problems (host unreachable, DNS blip, handshake reset) → retry. A
      // wrapped FormatException etc. is a real parse bug → not retryable.
      final err = e.error;
      if (err != null &&
          _dartIoNetworkExceptionNames.contains(err.runtimeType.toString())) {
        AppLog.error('search', 'network error', err);
        return const SearchException(
          SearchErrorKind.transient,
          'Network error: the connection failed.',
        );
      }
      break; // non-network unknown → status/body analysis (usually `other`)
    case DioExceptionType.badCertificate:
    case DioExceptionType.cancel:
    case DioExceptionType.badResponse:
      break; // fall through to status/body analysis
    default:
      break; // any future Dio type → analyze status/body below
  }

  bool bodyMentions(List<String> needles) =>
      needles.any((n) => lower.contains(n));

  final bodyRateLimited = bodyMentions(const [
    'usage limit', // Tavily 432 / Brave 402 detail
    'usage_limit_exceeded', // Brave 402 code
    'rate limit',
    'ratelimit',
    'quota',
    'too many requests',
    'exceeds',
  ]);
  final bodyAuthInvalid = bodyMentions(const [
    'subscription_token_invalid', // Brave 422
    'invalid api key',
    'invalid subscription token',
    'unauthorized',
    'missing or invalid',
  ]);

  final is5xx = status != null && status >= 500 && status <= 599;

  final kind = switch (status) {
    429 => SearchErrorKind.rateLimited,
    401 || 403 => SearchErrorKind.authInvalid,
    // Non-standard provider codes: trust the body. Rate-limit before auth.
    _ when bodyRateLimited => SearchErrorKind.rateLimited,
    _ when bodyAuthInvalid => SearchErrorKind.authInvalid,
    // Server-side hiccup with no cap/auth signal → retryable.
    _ when is5xx => SearchErrorKind.transient,
    _ => SearchErrorKind.other,
  };
  final snippet = body.length > 160 ? body.substring(0, 160) : body;
  final message = 'HTTP ${status ?? e.type.name}: $snippet';
  if (kind == SearchErrorKind.rateLimited) {
    final header = e.response?.headers.value('retry-after');
    final seconds = int.tryParse(header ?? '');
    DateTime? date;
    if (header != null && seconds == null) {
      try {
        date = DateFormat(
          'EEE, dd MMM yyyy HH:mm:ss',
          'en_US',
        ).parseUtc(header.replaceFirst(RegExp(r' GMT$'), ''));
      } on FormatException {
        date = null;
      }
    }
    return SearchRateLimit(
      kind,
      message,
      retryAfter: seconds == null
          ? date?.difference(DateTime.now())
          : Duration(seconds: seconds),
      quota: bodyMentions(const [
        'quota',
        'billing',
        'usage limit',
        'usage_limit_exceeded',
        'insufficient_quota',
      ]),
    );
  }
  return SearchException(kind, message);
}

/// How long an engine's connection may take, as the tool clients' (Weather,
/// Lookup: `toolBaseOptions`, TOOLS-18). Without one a connect nobody
/// answers (a firewall that drops packets) waits for the system's own
/// timeout, about two minutes, on every retry (LLM-51 line 2).
const searchConnectTimeout = Duration(seconds: 8);

Dio _dioWithTimeouts([Dio? dio]) =>
    dio ??
    Dio(
      BaseOptions(
        connectTimeout: searchConnectTimeout,
        sendTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: false,
      ),
    );

String _stripSlash(String s) => s.replaceAll(RegExp(r'/+$'), '');

/// A snippet capped at 1,200 UTF-16 units plus "…", never cut through an
/// emoji: the follow-up request carries it to the model.
String _capSnippet(String text) =>
    text.length > 1200 ? '${prefixKeepingPairs(text, 1200)}…' : text;

/// Tavily — a search API built for LLM/agent use. `POST /search`.
class TavilySearchBackend extends SearchBackend {
  TavilySearchBackend({Dio? dio}) : _dio = _dioWithTimeouts(dio);
  final Dio _dio;

  static const defaultUrl = 'https://api.tavily.com/search';

  @override
  String get id => 'tavily';
  @override
  String get label => 'Tavily';
  @override
  String get defaultEndpoint => defaultUrl;

  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    final base = (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
        ? _stripSlash(baseUrlOverride)
        : defaultUrl;
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        base,
        cancelToken: cancelToken,
        data: {
          'query': query.query,
          'max_results': query.maxResults,
          'include_answer': true,
          'search_depth': 'basic',
        },
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
        ),
      );
      final data = resp.data ?? const {};
      final raw = (data['results'] as List?) ?? const [];
      return SearchResponse(
        results: [
          for (final r in raw)
            if (r is Map)
              SearchResult(
                title: (r['title'] as String?) ?? '',
                url: (r['url'] as String?) ?? '',
                snippet: (r['content'] as String?) ?? '',
              ),
        ],
        answer: data['answer'] as String?,
      );
    } on DioException catch (e) {
      throw classifySearchError(e);
    }
  }
}

/// Brave Search — independent web index. `GET /res/v1/web/search`.
class BraveSearchBackend extends SearchBackend {
  BraveSearchBackend({Dio? dio}) : _dio = _dioWithTimeouts(dio);
  final Dio _dio;

  static const defaultUrl = 'https://api.search.brave.com/res/v1/web/search';

  @override
  String get id => 'brave';
  @override
  String get label => 'Brave Search';
  @override
  String get defaultEndpoint => defaultUrl;

  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    final base = (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
        ? _stripSlash(baseUrlOverride)
        : defaultUrl;
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        base,
        cancelToken: cancelToken,
        queryParameters: {'q': query.query, 'count': query.maxResults},
        options: Options(
          headers: {
            'Accept': 'application/json',
            'X-Subscription-Token': apiKey,
          },
        ),
      );
      final web = (resp.data?['web'] as Map?)?['results'] as List? ?? const [];
      return SearchResponse(
        results: [
          for (final r in web)
            if (r is Map)
              SearchResult(
                title: (r['title'] as String?) ?? '',
                url: (r['url'] as String?) ?? '',
                snippet: (r['description'] as String?) ?? '',
              ),
        ],
      );
    } on DioException catch (e) {
      throw classifySearchError(e);
    }
  }
}

/// Perplexity Search API — the dedicated web-search endpoint (NOT the Sonar
/// chat model). `POST https://api.perplexity.ai/search` with a Bearer key,
/// returning structured `{results: [{title, url, snippet, date}]}`.
///
/// A gateway that proxies this API with the same `{query, max_results}` →
/// `{results}` contract is used by setting this engine's override URL to the
/// gateway endpoint — no separate backend needed.
class PerplexitySearchBackend extends SearchBackend {
  PerplexitySearchBackend({Dio? dio}) : _dio = _dioWithTimeouts(dio);
  final Dio _dio;

  static const defaultUrl = 'https://api.perplexity.ai/search';

  @override
  String get id => 'perplexity';
  @override
  String get label => 'Perplexity Search';
  @override
  String get defaultEndpoint => defaultUrl;

  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    final base = (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
        ? _stripSlash(baseUrlOverride)
        : defaultUrl;
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        base,
        cancelToken: cancelToken,
        data: {'query': query.query, 'max_results': query.maxResults},
        options: Options(
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
        ),
      );
      final raw = (resp.data?['results'] as List?) ?? const [];
      return SearchResponse(
        results: [
          for (final r in raw)
            if (r is Map)
              SearchResult(
                title: (r['title'] as String?) ?? '',
                url: (r['url'] as String?) ?? '',
                snippet:
                    (r['snippet'] as String?) ??
                    (r['content'] as String?) ??
                    '',
              ),
        ],
      );
    } on DioException catch (e) {
      throw classifySearchError(e);
    }
  }
}

/// Exa Search — a keyless MCP engine, tried FIRST.
///
/// Like Parallel it speaks the Model Context Protocol over HTTP and needs no
/// key, but it differs in the two ways that matter for a small local model:
///
///  * It honours a result count (`numResults`), where Parallel's tool has no
///    such argument and always returns its full set — measured at 10 results
///    and ~26 000 characters for one query, more than an 8k on-device context
///    can hold before the conversation is even added.
///  * Its results were materially fresher on the queries this was built
///    against: asked for the latest Dart release, Exa returned the 3.13
///    announcement while Parallel's newest excerpt still described 3.11, and a
///    model answering faithfully from those results reported the stale version.
///
/// Parallel remains second, so a rate-limited or failing Exa costs one round
/// trip and the chain continues — the keyless pair between them means search
/// works with no configuration at all.
///
/// Exa returns its results as PLAIN TEXT (`Title:` / `URL:` / `Highlights:`
/// blocks) rather than the structured payload Parallel provides, so the
/// response is parsed rather than read from `structuredContent`.
class ExaSearchBackend extends SearchBackend {
  ExaSearchBackend({Dio? dio}) : _dio = _dioWithTimeouts(dio);
  final Dio _dio;

  // `?tools=` filters the tool list the server advertises. We only ever call
  // web_search_exa, and the endpoint otherwise also offers web_fetch_exa
  // (verified live: 2 tools without the filter, 1 with it).
  static const defaultUrl = 'https://mcp.exa.ai/mcp?tools=web_search_exa';
  static const _protocolVersion = '2025-06-18';

  @override
  String get id => 'exa';
  @override
  String get label => 'Exa Search (free, no key)';
  @override
  String get defaultEndpoint => defaultUrl;
  @override
  bool get requiresKey => false;

  Options _options(String apiKey) => Options(
    headers: {
      'Content-Type': 'application/json',
      // MCP streamable-HTTP servers require this dual Accept.
      'Accept': 'application/json, text/event-stream',
      'MCP-Protocol-Version': _protocolVersion,
      if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
    },
    // The server answers with an SSE frame; take it as text and parse.
    responseType: ResponseType.plain,
  );

  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    final url = (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
        ? _stripSlash(baseUrlOverride)
        : defaultUrl;
    try {
      // No initialize/notifications handshake: this endpoint accepts a
      // tools/call directly (verified against the live server), so we skip two
      // round trips that Parallel's session-based server requires.
      final res = await _dio.post<String>(
        url,
        cancelToken: cancelToken,
        data: {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'web_search_exa',
            'arguments': {'query': query.query, 'numResults': query.maxResults},
          },
        },
        options: _options(apiKey),
      );

      final payload = _decodeSse(res.data ?? '');
      final err = payload?['error'];
      if (err is Map<String, dynamic>) throw _mcpError(err);
      final result = payload?['result'] as Map<String, dynamic>?;
      if (result == null || result['isError'] == true) {
        throw const SearchException(
          SearchErrorKind.other,
          'Exa MCP returned an error',
        );
      }
      final content = (result['content'] as List?) ?? const [];
      final text = content
          .whereType<Map<String, dynamic>>()
          .map((c) => (c['text'] as String?) ?? '')
          .join('\n');
      return SearchResponse(results: _parseBlocks(text, query.maxResults));
    } on DioException catch (e) {
      throw classifySearchError(e);
    }
  }

  /// Pulls the JSON out of an SSE `data:` frame (or plain JSON, if the server
  /// answers that way for a given request).
  Map<String, dynamic>? _decodeSse(String body) {
    for (final line in const LineSplitter().convert(body)) {
      final t = line.trim();
      if (t.startsWith('data:')) {
        final json = t.substring(5).trim();
        if (json.isEmpty) continue;
        try {
          return jsonDecode(json) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
      }
    }
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Splits Exa's plain-text answer into results.
  ///
  /// Each block starts with `Title: ` and carries `URL:` plus prose. The prose
  /// runs to thousands of characters per result, so it is trimmed to the same
  /// budget the other backends use — an on-device context cannot hold three
  /// full pages of text.
  static List<SearchResult> _parseBlocks(String text, int max) {
    final blocks = text.split(RegExp(r'\n(?=Title: )'));
    final out = <SearchResult>[];
    for (final b in blocks) {
      final title = RegExp(r'^Title: (.*)$', multiLine: true).firstMatch(b);
      final url = RegExp(r'^URL: (.*)$', multiLine: true).firstMatch(b);
      if (title == null || url == null) continue;
      // Everything after the header lines is the excerpt.
      var body = b
          .replaceFirst(RegExp(r'^Title: .*$', multiLine: true), '')
          .replaceFirst(RegExp(r'^URL: .*$', multiLine: true), '')
          .replaceFirst(RegExp(r'^Published: .*$', multiLine: true), '')
          .replaceFirst(RegExp(r'^Author: .*$', multiLine: true), '')
          .replaceFirst(RegExp(r'^Highlights:\s*$', multiLine: true), '')
          .trim();
      body = _capSnippet(body);
      out.add(
        SearchResult(
          title: title.group(1)!.trim(),
          url: url.group(1)!.trim(),
          snippet: body,
        ),
      );
      if (out.length >= max) break;
    }
    return out;
  }

  /// Same shape as Parallel's: free-tier throttling arrives as a JSON-RPC
  /// error, and the chain needs it classified so the next engine is tried.
  SearchException _mcpError(Map<String, dynamic> err) {
    final msg = (err['message'] ?? '').toString();
    final lower = msg.toLowerCase();
    final kind =
        (lower.contains('rate') ||
            lower.contains('limit') ||
            lower.contains('quota'))
        ? SearchErrorKind.rateLimited
        : SearchErrorKind.other;
    return SearchException(kind, msg.isEmpty ? 'Exa MCP error' : msg);
  }
}

/// Parallel Search — a keyless, zero-config fallback used when the user has no
/// API keys for any engine. It talks the **Model Context Protocol** (JSON-RPC
/// 2.0 over HTTP) to Parallel's free hosted endpoint `https://search.parallel.
/// ai/mcp`, which allows anonymous use at a lower rate limit (a stable
/// `session_id`, [runSessionId], is sent for the free-tier limiter). The
/// `web_search` MCP tool takes an `objective` + `search_queries` and returns
/// `structuredContent.results[]` of `{url, title, publish_date, excerpts[]}`.
///
/// Providing an API key (Bearer) lifts the rate limit; since this is the
/// keyless fallback, [requiresKey] is false and an empty [apiKey] is fine.
class ParallelSearchBackend extends SearchBackend {
  ParallelSearchBackend({Dio? dio, String? sessionId})
    : _dio = _dioWithTimeouts(dio),
      _sessionId = sessionId ?? runSessionId;
  final Dio _dio;
  final String _sessionId;

  /// The `session_id` every search sends until Buddy restarts, for the free
  /// tier's rate limiter, which wants a stable id (32+ hex): random and made
  /// once per run, so it carries no clock or device data (owner, 2026-11-26,
  /// PA-api-4 B; it used to be made from the clock).
  @visibleForTesting
  static final String runSessionId = newSessionId(Random.secure());

  /// 128 bits of [random] as 32 lowercase hex digits.
  @visibleForTesting
  static String newSessionId(Random random) => [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  static const defaultUrl = 'https://search.parallel.ai/mcp';
  static const _protocolVersion = '2025-06-18';

  @override
  String get id => 'parallel';
  @override
  String get label => 'Parallel Search (free, no key)';
  @override
  String get defaultEndpoint => defaultUrl;
  @override
  bool get requiresKey => false;

  Options _mcpOptions(String apiKey, {String? sessionId}) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      // MCP streamable-HTTP servers require this dual Accept.
      'Accept': 'application/json, text/event-stream',
      'MCP-Protocol-Version': _protocolVersion,
    };
    if (sessionId != null) headers['mcp-session-id'] = sessionId;
    if (apiKey.isNotEmpty) headers['Authorization'] = 'Bearer $apiKey';
    return Options(headers: headers);
  }

  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    final url = (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
        ? _stripSlash(baseUrlOverride)
        : defaultUrl;
    try {
      // 1. initialize — establishes the MCP session, returns mcp-session-id.
      final init = await _dio.post<Map<String, dynamic>>(
        url,
        cancelToken: cancelToken,
        data: {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'protocolVersion': _protocolVersion,
            'capabilities': <String, dynamic>{},
            // A neutral name: no request names the app (owner, 2026-11-26).
            'clientInfo': {'name': 'app', 'version': '1'},
          },
        },
        options: _mcpOptions(apiKey),
      );
      final sid = init.headers.value('mcp-session-id');

      // 2. notifications/initialized — required before tool calls.
      await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        data: {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        options: _mcpOptions(apiKey, sessionId: sid),
      );

      // 3. tools/call web_search.
      final call = await _dio.post<Map<String, dynamic>>(
        url,
        cancelToken: cancelToken,
        data: {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'web_search',
            'arguments': {
              'objective': query.query,
              'search_queries': [query.query],
              'session_id': _sessionId,
            },
          },
        },
        options: _mcpOptions(apiKey, sessionId: sid),
      );

      final result = call.data?['result'] as Map<String, dynamic>?;
      // A JSON-RPC error (e.g. rate limit) comes back in `error`, not `result`.
      final err = call.data?['error'];
      if (err is Map) {
        throw _mcpError(err);
      }
      if (result == null || result['isError'] == true) {
        throw const SearchException(
          SearchErrorKind.other,
          'Parallel MCP returned an error',
        );
      }
      final structured = result['structuredContent'] as Map<String, dynamic>?;
      final raw = (structured?['results'] as List?) ?? const [];
      // Parallel's MCP tool has no result-count argument, so it always returns
      // its full set — measured at 10 results and ~26 000 characters for one
      // query, which is MORE than an 8k on-device context can hold before the
      // conversation is even added. Every other backend honours maxResults by
      // asking the API for fewer; here we have to trim what came back.
      //
      // Without this the caller's limit was silently ignored, an on-device
      // model got a truncated slice of a payload larger than its window, and
      // answered from whichever fragment survived.
      final capped = raw.length > query.maxResults
          ? raw.sublist(0, query.maxResults)
          : raw;
      return SearchResponse(
        results: [
          for (final r in capped)
            if (r is Map)
              SearchResult(
                title: (r['title'] as String?) ?? '',
                url: (r['url'] as String?) ?? '',
                // Parallel returns markdown excerpts; join the first few.
                snippet: _joinExcerpts(r['excerpts']),
              ),
        ],
      );
    } on DioException catch (e) {
      throw classifySearchError(e);
    }
  }

  /// Maps a JSON-RPC error object to a classified [SearchException]. Parallel
  /// signals free-tier throttling in the error message/code.
  SearchException _mcpError(Map<dynamic, dynamic> err) {
    final msg = (err['message'] ?? '').toString();
    final lower = msg.toLowerCase();
    final kind =
        (lower.contains('rate') ||
            lower.contains('limit') ||
            lower.contains('quota'))
        ? SearchErrorKind.rateLimited
        : SearchErrorKind.other;
    return SearchException(kind, 'Parallel MCP: $msg');
  }

  /// Joins a result's markdown excerpts into a single snippet, trimmed so the
  /// model gets signal without a wall of text.
  static String _joinExcerpts(Object? excerpts) {
    if (excerpts is! List) return '';
    final text = excerpts.whereType<String>().join('\n\n').trim();
    return _capSnippet(text);
  }
}
