import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import 'mcp_gallery.dart';
import 'mcp_providers.dart';
import 'mcp_tool_source.dart';

/// The tools saved server [id] listed this run, for Settings' status and
/// the server page's rows: null until something lists them (Refresh tools,
/// a chat turn). Building it never contacts the server (owner, 2026-11-14):
/// a page shows what is saved with the server ([McpServerStatus]) and this.
/// Loading is a list running now; a server without its address (a backup
/// made without keys left it out, DATA-50 A) fails with
/// [McpMissingAddressException], and one whose secret is missing (a backup
/// restored without keys) with [McpMissingSecretException], found by
/// probing the key store. Refresh's errors are the service's
/// ([McpException], an `EndpointSecurityException`, a [FormatException]).
class McpServerToolsNotifier extends AsyncNotifier<List<McpToolInfo>?> {
  McpServerToolsNotifier(this.id);

  final String id;

  @override
  Future<List<McpToolInfo>?> build() async {
    final config = await _config();
    return ref.read(mcpServerServiceProvider).cachedTools(config);
  }

  /// What [stop] cancels: each running [refresh]'s; and the state it puts
  /// back, the one before them.
  final _refreshing = <CancelToken>{};
  AsyncValue<List<McpToolInfo>?>? _before;

  /// The latest [refresh]: only its end sets the state, so an earlier one
  /// ending later (the old key's list, closed by a Save that refreshes
  /// again) never replaces the newer one's loading, its Stop included.
  int _generation = 0;

  /// Lists the tools again from the server, past its cache: Refresh tools,
  /// after the key is replaced, and Review of a tool not listed this run.
  /// The new list, or null when it failed (the state has why) or [stop]
  /// ended it (the state is then as it was before).
  Future<List<McpToolInfo>?> refresh() async {
    if (_refreshing.isEmpty) _before = state;
    final generation = ++_generation;
    final cancel = CancelToken();
    _refreshing.add(cancel);
    state = const AsyncLoading();
    final next = await AsyncValue.guard(() async {
      final config = await _config();
      final service = ref.read(mcpServerServiceProvider);
      // A built-in server's first list chooses its tools, as its first use
      // in a chat would.
      if (config.builtIn && config.neverListed) {
        final saved = await service.setUpBuiltIn(config, cancel: cancel);
        return service.cachedTools(saved) ??
            await service.tools(saved, cancel: cancel);
      }
      return service.tools(config, refresh: true, cancel: cancel);
    });
    _refreshing.remove(cancel);
    // Stopped: [stop] has put the state back.
    if (cancel.isCancelled) return null;
    if (ref.mounted && generation == _generation) state = next;
    return next.value;
  }

  /// Refresh tools' Stop: ends the running [refresh] and puts the page back
  /// as it was before it, with no error (owner, 2026-11-27, SET-52.5 A).
  void stop() {
    final before = _before;
    if (_refreshing.isEmpty || before == null) return;
    for (final cancel in _refreshing) {
      cancel.cancel();
    }
    _refreshing.clear();
    state = before;
  }

  Future<McpServerConfig> _config() async {
    final config = await ref.read(mcpServerRepoProvider).listedById(id);
    if (config == null) throw StateError('No MCP server $id');
    // The address first: the setup page it opens takes the key too.
    if (config.needsAddress) throw const McpMissingAddressException();
    // Probed, not read: Settings only needs to know the secret is there.
    if (config.hasSecret &&
        !await ref.read(secureKeyStoreProvider).has(config.keyRef)) {
      throw const McpMissingSecretException();
    }
    return config;
  }
}

final mcpServerToolsProvider = AsyncNotifierProvider.autoDispose
    .family<McpServerToolsNotifier, List<McpToolInfo>?, String>(
      McpServerToolsNotifier.new,
      // A failed listing is the status the user sees; Refresh tools asks
      // again, never a timer.
      retry: (_, _) => null,
    );

/// Whether the secret at key-store slot `keyRef` is saved: the chat sheet's
/// Needs a key, probed, never read, and asking no server. Probed again as
/// servers are saved: a key is saved with its server.
final mcpSecretSavedProvider = FutureProvider.autoDispose.family<bool, String>((
  ref,
  keyRef,
) {
  ref.watch(mcpServersProvider);
  return ref.read(secureKeyStoreProvider).has(keyRef);
});

/// The tools of [config] a chat turn would offer, by what is saved, as name
/// → policy: on, and listed unchanged by the server's last list (a changed
/// tool waits for Review), in the order the server listed them (the saved
/// `listedHashes` keep it), as `McpServerService.toolsForTurn` picks them.
/// Before any list it gives the tools that are on, in the saved order; a
/// server without its address offers none.
/// Chat's Tools sheet counts them; the agent editor's size box sums their
/// definitions (REG-263-4 A).
List<MapEntry<String, McpToolPolicy>> mcpOfferedTools(McpServerConfig config) {
  if (config.needsAddress) return const [];
  final listed = config.status.listedHashes;
  if (listed == null) {
    return [
      for (final e in config.toolPolicy.entries)
        if (e.value.on) e,
    ];
  }
  return [
    for (final MapEntry(key: name, value: hash) in listed.entries)
      if (config.toolPolicy[name] case final policy?
          when policy.on && policy.hash == hash)
        MapEntry(name, policy),
  ];
}
