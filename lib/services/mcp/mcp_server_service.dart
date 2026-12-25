import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../llm/tools/buddy_tool.dart';
import 'mcp_buddy_tools.dart';
import 'mcp_gallery.dart';
import 'mcp_reviewed_tools.dart';
import 'mcp_tool_source.dart';
import 'remote_mcp_server.dart';

/// How long a Chat, Workshop or Free talk message waits for one server's
/// tools before it goes on without them, where Connect and Refresh tools
/// wait the client's 30 s (`McpClient.defaultTimeout`). A list that misses
/// it is recorded as a time-out, and the next message asks again (owner,
/// 2026-11-28, SET-53 A); one Refresh tools waits on too goes on to its
/// 30 s (owner, 2026-11-29, SET53-REFRESH B).
const mcpTurnToolsTimeout = Duration(seconds: 10);

/// What Settings and the chat use for remote MCP servers: the rows in
/// [McpServerRepo], their secrets at `mcp.<id>.key` (read only here, at call
/// time; MCP_PLAN §6.4), and one connected [RemoteMcpServer] per server.
///
/// A server is asked for its tools only when something needs them: Refresh
/// tools, a chat turn that offers them (once per run, then again once the
/// list expires), or Connect. Each ask that reaches a saved server is
/// recorded with its row ([McpServerStatus]), which is all a page shows
/// (owner, 2026-11-14); so is a built-in server's failed first use, which
/// stores it (owner, 2026-11-27, SET-52.2 A).
class McpServerService {
  McpServerService({
    required this._repo,
    required this._keys,
    this._dio,
    DateTime Function()? now,
    Set<String> Function()? removingServers,
    this._turnToolsTimeout = mcpTurnToolsTimeout,
  }) : _now = now ?? DateTime.now,
       _removingServers = removingServers ?? _noRemovals;

  static Set<String> _noRemovals() => const {};
  final Set<String> Function() _removingServers;

  final McpServerRepo _repo;
  final SecureKeyStore _keys;
  final Dio? _dio;
  final DateTime Function() _now;

  /// A turn's wait for one server's tools ([mcpTurnToolsTimeout]).
  final Duration _turnToolsTimeout;
  final _sources =
      <
        String,
        ({String fingerprint, McpServerConfig config, RemoteMcpServer server})
      >{};

  /// Connects to [draft] (saved or not) and lists its tools: Settings'
  /// Connect and Refresh tools. [secret] is what the user typed; null uses the
  /// saved one. [cancel] is Connect's Stop, which ends it with an
  /// [McpCancelledException] (owner, 2026-11-27, SET-52.5 A). Throws an
  /// [McpException], an `EndpointSecurityException` or a [FormatException].
  Future<List<McpToolInfo>> connect(
    McpServerConfig draft, {
    String? secret,
    CancelToken? cancel,
  }) async {
    final server = RemoteMcpServer.fromConfig(
      draft,
      secret: secret ?? await _secret(draft),
      dio: _dio,
    );
    try {
      return await server.listTools(cancel: cancel);
    } finally {
      server.close();
    }
  }

  /// Saves [config] and, when given, its [secret] (a token, a header value,
  /// or for [McpAuthKind.url] the whole URL). The row's `url` never keeps a
  /// query, whatever the auth kind: a query is where a key would be, and keys
  /// live only in the key store (MCP_PLAN §5.1, §6.4). For the URL kind the
  /// row's address is the secret's without its query. A null [secret] keeps
  /// the saved one; a server with no auth has its secret deleted. The secret
  /// is written before the row, so a new row never exists without it. A URL
  /// kind's secret that is no http or https address with a host (a key
  /// typed alone) throws a [FormatException], nothing saved: it would take
  /// the address's place, in clear in the row (owner, 2026-11-27, SET-52.3
  /// A). So does an address a key may not go to (an
  /// `EndpointSecurityException`).
  Future<McpServerConfig> save(McpServerConfig config, {String? secret}) async {
    if (config.authKind == McpAuthKind.url &&
        secret != null &&
        !McpServerConfig.isServerUrl(secret)) {
      throw const FormatException(
        'A URL-kind server\'s secret is its whole address.',
      );
    }
    final address = config.authKind == McpAuthKind.url && secret != null
        ? secret
        : config.url;
    // A server signed in with a key needs HTTPS beyond this device, the key
    // set on one at a plain-HTTP local network address included; one with
    // none may use HTTP there (owner, 2026-11-29, LAN-HTTP C). Nothing is
    // written when it's refused.
    requireSafeRemoteEndpoint(address, withKey: config.hasSecret);
    final row = config.copyWith(url: McpServerConfig.withoutQuery(address));
    if (!config.hasSecret) {
      await _keys.delete(config.keyRef);
    } else if (secret != null) {
      await _keys.write(config.keyRef, secret.trim());
    }
    await _repo.upsert(row);
    _drop(config.id);
    return row;
  }

  /// Takes [config]'s secret off the device, keeping the server and its tool
  /// choices: a built-in server whose key is required (GitHub) then needs a
  /// key again (owner, 2026-11-24, REG-308 A). Its row is written again, so
  /// every page probing for the key sees it gone.
  Future<void> removeSecret(McpServerConfig config) async {
    await _keys.delete(config.keyRef);
    _drop(config.id);
    final row = await _repo.byId(config.id);
    if (row != null) await _repo.upsert(row);
  }

  /// Deletes the server and its secret.
  Future<void> delete(String id) async {
    await _repo.delete(id);
    await _keys.delete(McpServerConfig.keyRefFor(id));
    _drop(id);
  }

  /// The connected server for [config], reused while its address, auth and
  /// secret stay the same. A server without its address
  /// ([McpServerConfig.needsAddress]) throws [McpMissingAddressException]:
  /// nothing connects until the user enters it again.
  Future<RemoteMcpServer> source(McpServerConfig config) async {
    if (config.needsAddress) throw const McpMissingAddressException();
    final secret = await _secret(config);
    // A server waiting to be deleted can no longer be reached, as when its
    // delete has gone through; the user pressed no Stop (REG-303 line 8).
    if (_removingServers().contains(config.id)) {
      throw const McpClosedException();
    }
    final fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              config.url,
              config.authKind.name,
              config.headerName,
              secret,
            ]),
          ),
        )
        .toString();
    final cached = _sources[config.id];
    if (cached != null && cached.fingerprint == fingerprint) {
      return cached.server;
    }
    cached?.server.close();
    final server = RemoteMcpServer.fromConfig(
      config,
      secret: secret,
      dio: _dio,
      now: _now,
      onListed: (tools, error) => _record(config, tools, error),
    );
    _sources[config.id] = (
      fingerprint: fingerprint,
      config: config,
      server: server,
    );
    return server;
  }

  /// [config]'s tools: the connection's list while it is current, else
  /// asked for again; with [refresh], asked for whatever the list's age
  /// (Refresh tools, whose Stop is [cancel]). [timeout] is a message's
  /// shorter wait ([RemoteMcpServer.listTools]). A failure that comes before
  /// any request (an unusable address) is recorded too; a missing secret or
  /// address isn't, as that's this device's state, not the server's.
  Future<List<McpToolInfo>> tools(
    McpServerConfig config, {
    bool refresh = false,
    CancelToken? cancel,
    Duration? timeout,
  }) async => (await _recordedSource(
    config,
  )).listTools(refresh: refresh, cancel: cancel, timeout: timeout);

  Future<RemoteMcpServer> _recordedSource(McpServerConfig config) async {
    try {
      return await source(config);
    } on McpMissingSecretException {
      rethrow;
    } on McpMissingAddressException {
      rethrow;
    } on Object catch (e) {
      _record(config, null, e);
      rethrow;
    }
  }

  /// Sets up built-in server [config] the first time it is used, as its
  /// setup page's Connect and Save would: lists its tools, chooses them
  /// ([mcpDefaultToolPolicy]) and stores the server with them (owner,
  /// 2026-11-21). A built-in server listed before, or a custom one, comes
  /// back as it is. Two at once share one list: the connection's. Throws as
  /// [tools] does: a missing key, a server out of reach, [cancel]'s Stop,
  /// or a message's [timeout].
  Future<McpServerConfig> setUpBuiltIn(
    McpServerConfig config, {
    CancelToken? cancel,
    Duration? timeout,
  }) async {
    if (!config.builtIn || !config.neverListed) return config;
    final tools = await this.tools(
      config,
      refresh: true,
      cancel: cancel,
      timeout: timeout,
    );
    final row = config.copyWith(
      toolPolicy: mcpDefaultToolPolicy(config, tools),
      status: McpServerStatus(
        checkedAt: _now(),
        listedHashes: {for (final t in tools) t.name: t.definitionHash},
      ),
    );
    // Stored as it is: the connection that listed it, its address and key
    // unchanged, stays open for the turn.
    await _repo.upsert(row);
    return row;
  }

  /// The tools this run last listed for [config], without asking the
  /// server: null when nothing has listed them since it was saved or the
  /// app started.
  List<McpToolInfo>? cachedTools(McpServerConfig config) {
    final cached = _sources[config.id];
    if (cached == null ||
        cached.config.url != config.url ||
        cached.config.authKind != config.authKind ||
        cached.config.headerName != config.headerName) {
      return null;
    }
    return cached.server.cachedTools;
  }

  /// Keeps what an ask of server [config] learned with its row: when, and
  /// the listed hashes or why it failed (the earlier hashes kept then). Stop
  /// and Buddy's own cut-off ([McpClosedException]) aren't the server's
  /// doing, so they aren't recorded. A built-in server not
  /// stored yet (Context7 on a fresh install) whose first use failed is
  /// stored with the error, still never listed and with no tool chosen, so
  /// Settings, its page and a chat's sheet read Error with the reason, as a
  /// stored server's do, and its next use sets it up as before (owner,
  /// 2026-11-27, SET-52.2 A); a success is stored by that setup.
  void _record(
    McpServerConfig config,
    List<McpToolInfo>? tools,
    Object? error,
  ) {
    // The user's Stop, and a list Buddy cut off itself (a Save, a key
    // change or a Delete in its Undo window closed the client), say nothing
    // about the server: its status keeps what its last ask found
    // (REG-315 line 4).
    if (error is McpCancelledException || error is McpClosedException) return;
    final id = config.id;
    unawaited(
      Future(() async {
        final current = await _repo.byId(id);
        if (current == null) {
          if (error != null &&
              config.builtIn &&
              config.neverListed &&
              !_removingServers().contains(id)) {
            await _repo.insertIfAbsent(
              config.copyWith(
                status: McpServerStatus(
                  checkedAt: _now(),
                  error: mcpErrorCode(error),
                ),
              ),
            );
          }
          return;
        }
        await _repo.recordStatus(
          id,
          McpServerStatus(
            checkedAt: _now(),
            error: error == null ? null : mcpErrorCode(error),
            listedHashes: tools == null
                ? current.status.listedHashes
                : {for (final t in tools) t.name: t.definitionHash},
          ),
        );
      }).catchError((Object e) {
        AppLog.warn('mcp', 'status not saved (${e.runtimeType})');
      }),
    );
  }

  /// The tools a chat turn offers from the servers in [serverIds] that exist,
  /// have their address and have a tool turned on; a built-in server used
  /// for the first time is set up first ([setUpBuiltIn]). The servers are
  /// asked together, and the turn waits at most [mcpTurnToolsTimeout] for
  /// each (owner, 2026-11-28, SET-53 A): a server that cannot be reached,
  /// refuses its token or doesn't answer in time offers nothing this turn;
  /// the others still do.
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> serverIds, {
    Set<String> reserved = const {},
  }) async {
    final ids = serverIds.toSet();
    final listed = await Future.wait([
      for (final config in mcpWithBuiltIns(await _repo.all()))
        if (ids.contains(config.id) &&
            !_removingServers().contains(config.id) &&
            !config.needsAddress)
          _turnTools(config),
    ]);
    return mcpBuddyTools([...listed.nonNulls], reserved: reserved);
  }

  /// [listed]'s part of a turn: set up first when it is a built-in server
  /// used for the first time, so a silent one no longer holds the other
  /// servers back; then its tools, if one is on.
  Future<McpServerTools?> _turnTools(McpServerConfig listed) async {
    final McpServerConfig config;
    try {
      config = await setUpBuiltIn(listed, timeout: _turnToolsTimeout);
    } on McpMissingSecretException {
      // GitHub before its token: this device's state, said on its row.
      return null;
    } on Object catch (e) {
      // The error type only: messages can carry server text.
      AppLog.warn('mcp', 'built-in setup failed (${e.runtimeType})');
      return null;
    }
    if (!config.toolPolicy.values.any((p) => p.on)) return null;
    return _listed(config);
  }

  /// One server's offered tools. Everything the server sent is handled in
  /// here, the definition hashes included, so a hostile server can only lose
  /// its own tools, never the turn's.
  Future<McpServerTools?> _listed(McpServerConfig config) async {
    try {
      final server = await _recordedSource(config);
      final tools = [
        for (final tool in await server.listTools(timeout: _turnToolsTimeout))
          if (config.toolPolicy[tool.name] case final policy?
              when policy.on && policy.hash == tool.definitionHash)
            tool,
      ];
      return McpServerTools(config: config, source: server, tools: tools);
    } on Object catch (e) {
      // The error type only: messages can carry server text.
      AppLog.warn('mcp', 'tools/list failed (${e.runtimeType})');
      return null;
    }
  }

  /// [config]'s saved secret, or null when it uses none. A missing one is
  /// asked about with `has` first: reading an absent slot would raise the
  /// key store's "couldn't be read" notice, which names other pages and is
  /// shown once per run (REG-263 line 15). A token never saved is this
  /// server's state, shown on its page, not a key the store lost.
  Future<String?> _secret(McpServerConfig config) async {
    if (!config.hasSecret) return null;
    if (!await _keys.has(config.keyRef)) {
      throw const McpMissingSecretException();
    }
    return _keys.read(config.keyRef);
  }

  /// Whether a secret is saved for [config], asked without reading it: what
  /// Share asks about before the user chooses to include it.
  Future<bool> hasSavedSecret(McpServerConfig config) async =>
      config.hasSecret && await _keys.has(config.keyRef);

  /// [config]'s saved secret for a shared server file the user chose to
  /// include it in (owner, 2026-11-16): the token or header value, or for a
  /// key in the URL the whole URL. Null when it uses none or none is saved.
  Future<String?> secretToShare(McpServerConfig config) async {
    if (!config.hasSecret || !await _keys.has(config.keyRef)) return null;
    return _keys.read(config.keyRef);
  }

  /// Detaches a pending removal immediately; Undo never resumes its old work.
  void stopServer(String id) => _drop(id);

  void _drop(String id) => _sources.remove(id)?.server.close();

  /// Closes every connection.
  void dispose() {
    for (final s in _sources.values) {
      s.server.close();
    }
    _sources.clear();
  }
}
