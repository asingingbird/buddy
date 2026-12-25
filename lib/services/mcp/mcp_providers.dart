import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import 'mcp_gallery.dart';
import 'mcp_server_service.dart';

class PendingMcpRemovals extends Notifier<Set<String>> {
  @override
  Set<String> build() => {};
  void add(String id) => state = {...state, id};
  void remove(String id) => state = {...state}..remove(id);
}

final pendingMcpRemovalsProvider =
    NotifierProvider<PendingMcpRemovals, Set<String>>(PendingMcpRemovals.new);

/// The name each MCP server deleted on this device had, by id, kept once
/// its delete is committed (after its Undo window: an undone delete keeps
/// nothing), or a Replace restore removed it, so an agent that still names
/// the server shows that name (owner, 2026-11-18, REG-276.2). One setting
/// per server ([McpServerRepo.deletedNameKey]): a restart keeps it, a
/// backup's settings carry it with the agents that name the server, and a
/// Merge restore adds a file's names without dropping this device's. A
/// server set up again with the same id shows its own title.
class McpDeletedServerNames extends AsyncNotifier<Map<String, String>> {
  static const _prefix = McpServerRepo.deletedNamePrefix;

  @override
  Future<Map<String, String>> build() async {
    try {
      final saved = await ref
          .watch(settingsRepoProvider)
          .entriesWithPrefix(_prefix);
      return {
        for (final MapEntry(:key, :value) in saved.entries)
          if (key.startsWith(_prefix) && value.isNotEmpty)
            key.substring(_prefix.length): value,
      };
    } on Object catch (error, stack) {
      // Unread, such servers read "MCP server · 7d10" (REG-263-3 B).
      AppLog.error('mcp', 'deleted server names unread', error, stack);
      return const {};
    }
  }

  /// Keeps [name] for server [id], whose delete was just committed. One
  /// not saved is only logged: the server is gone either way.
  Future<void> remember(String id, String name) async {
    if (name.trim().isEmpty) return;
    try {
      final settings = ref.read(settingsRepoProvider);
      await future;
      await settings.setString(McpServerRepo.deletedNameKey(id), name);
    } on Object catch (error, stack) {
      AppLog.error('mcp', 'deleted server name not saved', error, stack);
      return;
    }
    if (ref.mounted) state = AsyncData({...?state.value, id: name});
  }
}

final mcpDeletedServerNamesProvider =
    AsyncNotifierProvider<McpDeletedServerNames, Map<String, String>>(
      McpDeletedServerNames.new,
    );

/// Every MCP server listed: the built-in ones first, then those the user
/// added, oldest first ([mcpWithBuiltIns]), updated on each change.
final mcpServersProvider = StreamProvider<List<McpServerConfig>>((ref) {
  final output = StreamController<List<McpServerConfig>>();
  List<McpServerConfig>? latest;
  void emit() {
    final servers = latest;
    if (servers == null) return;
    final pending = ref.read(pendingMcpRemovalsProvider);
    output.add(servers.where((s) => !pending.contains(s.id)).toList());
  }

  ref.listen(pendingMcpRemovalsProvider, (_, _) => emit());
  final subscription = ref.watch(mcpServerRepoProvider).watchListed().listen((
    servers,
  ) {
    latest = servers;
    emit();
  }, onError: output.addError);
  ref.onDispose(() {
    unawaited(subscription.cancel());
    unawaited(output.close());
  });
  return output.stream;
});

/// Saving, deleting and connecting servers, and the tools a chat turn offers
/// (`toolsForTurn` with the servers the chat turned on).
final mcpServerServiceProvider = Provider<McpServerService>((ref) {
  final service = McpServerService(
    repo: ref.watch(mcpServerRepoProvider),
    keys: ref.watch(secureKeyStoreProvider),
    removingServers: () => ref.read(pendingMcpRemovalsProvider),
  );
  ref.listen(pendingMcpRemovalsProvider, (previous, next) {
    for (final id in next.difference(previous ?? const {})) {
      service.stopServer(id);
    }
  });
  ref.onDispose(service.dispose);
  return service;
});
