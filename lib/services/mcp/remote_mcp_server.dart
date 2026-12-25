import 'dart:async';

import 'package:dio/dio.dart';

import '../../data/repos/mcp_server_repo.dart';
import 'mcp_client.dart';
import 'mcp_server.dart' show McpToolResult;
import 'mcp_tool_source.dart';

/// How long a tool list stays current when the server gives no `ttlMs`:
/// past it, the next chat turn that needs the tools lists them again
/// (MCP_PLAN §5.0).
const mcpToolListMaxAge = Duration(hours: 24);

/// A remote MCP server the user added, over [McpClient] (MCP_PLAN §5.1).
class RemoteMcpServer implements McpToolSource {
  RemoteMcpServer({
    required this.id,
    required this.title,
    required this._client,
    DateTime Function()? now,
    this._onListed,
  }) : _now = now ?? DateTime.now;

  /// The client for [config], with its [secret] where the auth kind sends one:
  /// a bearer token, a named header's value, or (for [McpAuthKind.url]) the
  /// whole URL. Throws [McpMissingSecretException] when a needed secret is
  /// missing, and a [FormatException] for an unusable address or header name,
  /// or for a URL secret whose address isn't the row's: Settings shows the
  /// row's address, so the secret may only add a query to it, whatever wrote
  /// the key.
  factory RemoteMcpServer.fromConfig(
    McpServerConfig config, {
    String? secret,
    Dio? dio,
    Duration timeout = McpClient.defaultTimeout,
    DateTime Function()? now,
    void Function(List<McpToolInfo>? tools, Object? error)? onListed,
  }) {
    final key = secret?.trim() ?? '';
    if (config.hasSecret && key.isEmpty) {
      throw const McpMissingSecretException();
    }
    if (config.authKind == McpAuthKind.url && !_sameAddress(key, config.url)) {
      throw const FormatException(
        "The saved address doesn't match this server's address.",
      );
    }
    final headers = switch (config.authKind) {
      McpAuthKind.none || McpAuthKind.url => const <String, String>{},
      McpAuthKind.bearer => {'Authorization': 'Bearer $key'},
      McpAuthKind.header => {_headerName(config.headerName): key},
    };
    return RemoteMcpServer(
      id: config.id,
      title: config.title,
      client: McpClient(
        config.authKind == McpAuthKind.url ? key : config.url,
        headers: headers,
        // Every kind but none sends a key, the URL kind's in its address,
        // perhaps in the path, where the address can't show it.
        withKey: config.hasSecret,
        dio: dio,
        timeout: timeout,
      ),
      now: now,
      onListed: onListed,
    );
  }

  /// Whether [a] and [b] name the same endpoint: scheme, host, port and path,
  /// ignoring query and fragment.
  static bool _sameAddress(String a, String b) {
    final x = Uri.tryParse(a.trim());
    final y = Uri.tryParse(b.trim());
    if (x == null || y == null || x.host.isEmpty) return false;
    String path(Uri u) => u.path.isEmpty ? '/' : u.path;
    return x.scheme.toLowerCase() == y.scheme.toLowerCase() &&
        x.host.toLowerCase() == y.host.toLowerCase() &&
        x.port == y.port &&
        path(x) == path(y) &&
        x.userInfo == y.userInfo;
  }

  static String _headerName(String? name) {
    final trimmed = name?.trim() ?? '';
    if (!mcpHeaderNamePattern.hasMatch(trimmed)) {
      throw const FormatException('Enter a header name such as X-API-Key.');
    }
    return trimmed;
  }

  @override
  final String id;
  @override
  final String title;
  final McpClient _client;
  final DateTime Function() _now;

  /// Called each time a list reaches the server: its tools, or why it
  /// failed.
  final void Function(List<McpToolInfo>? tools, Object? error)? _onListed;

  List<McpToolInfo>? _tools;
  DateTime? _expires;

  /// The list under way, which callers share.
  _Listing? _listing;

  /// The protocol era the server answered in, once it has.
  McpEra? get era => _client.era;

  /// Tools the last list left out, by name, with why
  /// ([McpToolList.rejected]).
  Map<String, String> get rejectedTools => _rejected;
  Map<String, String> _rejected = const {};

  /// The tools the last list returned, current or not, without asking the
  /// server; null before one has worked.
  List<McpToolInfo>? get cachedTools => _tools;

  /// Two callers at once share one list, whose request keeps the client's
  /// deadline (30 s) from its start. [cancel] stops this caller's wait with
  /// an [McpCancelledException] (Settings' Stop, owner, 2026-11-27, SET-52.5
  /// A); [timeout] is a message's wait, shorter than the client's (owner,
  /// 2026-11-28, SET-53 A), which ends with an [McpTimeoutException]. The
  /// request itself stops once no caller still waits on it, so a chat turn
  /// or a Refresh tools sharing the list keeps it: when a message was the
  /// last to wait, it is cut off then as a time-out, which is recorded;
  /// while Refresh tools waits too, it goes on to its 30 s (owner,
  /// 2026-11-29, SET53-REFRESH B).
  @override
  Future<List<McpToolInfo>> listTools({
    bool refresh = false,
    CancelToken? cancel,
    Duration? timeout,
  }) {
    final cached = _tools;
    final expires = _expires;
    if (!refresh &&
        cached != null &&
        expires != null &&
        _now().isBefore(expires)) {
      return Future.value(cached);
    }
    if (cancel?.isCancelled ?? false) {
      return Future.error(const McpCancelledException());
    }
    final listing = _listing ??= _startListing();
    if (cancel == null && timeout == null) {
      // A caller that can neither stop nor give up holds the request to
      // its end.
      listing.pinned = true;
      return listing.future;
    }
    listing.waiting++;
    final result = Completer<List<McpToolInfo>>();
    Timer? limit;
    listing.future.then(
      (tools) {
        limit?.cancel();
        if (!result.isCompleted) result.complete(tools);
      },
      onError: (Object e, StackTrace stack) {
        limit?.cancel();
        if (!result.isCompleted) result.completeError(e, stack);
      },
    );
    void leave(McpException why) {
      if (result.isCompleted) return;
      limit?.cancel();
      if (identical(_listing, listing) &&
          --listing.waiting == 0 &&
          !listing.pinned) {
        // Let go at once: the next caller starts a list of its own rather
        // than wait on this one's end.
        listing.timedOut = why is McpTimeoutException;
        listing.cancel.cancel();
        _listing = null;
      }
      result.completeError(why);
    }

    if (timeout != null) {
      limit = Timer(timeout, () => leave(const McpTimeoutException()));
    }
    if (cancel != null) {
      unawaited(
        cancel.whenCancel.then((_) => leave(const McpCancelledException())),
      );
    }
    return result.future;
  }

  _Listing _startListing() {
    final listing = _Listing();
    listing.future = _list(listing).whenComplete(() {
      if (identical(_listing, listing)) _listing = null;
    });
    return listing;
  }

  Future<List<McpToolInfo>> _list(_Listing listing) async {
    final McpToolList list;
    try {
      list = await _client.listTools(cancel: listing.cancel);
    } on McpCancelledException catch (e) {
      // Cut off when a message's wait ran out: the server didn't answer
      // in time.
      final why = listing.timedOut ? const McpTimeoutException() : e;
      _onListed?.call(null, why);
      throw why;
    } on Object catch (e) {
      _onListed?.call(null, e);
      rethrow;
    }
    _tools = list.tools;
    _rejected = list.rejected;
    _expires = _now().add(list.ttl ?? mcpToolListMaxAge);
    _onListed?.call(list.tools, null);
    return list.tools;
  }

  @override
  Future<McpToolResult> callTool(
    String name,
    Map<String, dynamic> args, {
    CancelToken? cancel,
  }) async {
    final tools = _tools ?? await listTools();
    return _client.callTool(
      name,
      args,
      tool: tools.where((t) => t.name == name).firstOrNull,
      cancel: cancel,
    );
  }

  void close() => _client.close();
}

/// One list under way and who waits on it.
class _Listing {
  /// Stops the request: once no caller waits on it any more.
  final cancel = CancelToken();
  late final Future<List<McpToolInfo>> future;

  /// Callers still waiting that can leave: a Stop or a message's wait.
  var waiting = 0;

  /// Whether a caller that can do neither waits too.
  var pinned = false;

  /// Whether the last to leave was a message whose wait ran out.
  var timedOut = false;
}
