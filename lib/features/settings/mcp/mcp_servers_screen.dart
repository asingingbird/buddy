import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/fuzzy.dart';
import '../../../data/repos/mcp_server_repo.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/mcp/mcp_server_status.dart';
import '../../../services/mcp/mcp_tool_source.dart';
import '../../../services/notification/durable_removal.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/more_actions_menu.dart';
import '../../agents/agents_search_row.dart';
import '../../agents/library_page.dart';
import '../../agents/workshop/workshop_tab.dart';
import '../../chat/mcp_tool_widgets.dart' show mcpChatServersProvider;
import '../widgets/settings_section.dart';
import 'mcp_sharing.dart';
import 'mcp_widgets.dart';

/// Settings → MCP servers (MCP_PLAN §6.1): the built-in servers, then those
/// the user added, each with its host, status and tools on, and a ⋮ of Share
/// and Delete (a built-in server, never deleted, has Share alone); above
/// them a search that filters them by name or host as the user types
/// (owner, 2026-11-14). It only lists them: each conversation turns a server
/// on or off in its options (owner, 2026-11-16). The page is Settings ›
/// Agents' and Skills' ([LibraryPage]): their search row, kept when there is
/// nothing yet, bare rows, and the round + at the foot (owner, 2026-11-21),
/// whose ways are Import, of a shared server file, Create in the Workshop,
/// and Create from scratch, which is Add: a custom server's setup.
class McpServersScreen extends ConsumerWidget {
  const McpServersScreen({super.key});

  static const route = '/settings/mcp';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    mcpKeepChatServersFresh(ref);
    return LibraryPage(
      title: l10n.mcpSettingsTitle,
      newLabel: l10n.mcpSettingsAdd,
      onNew: () => context.push('/settings/mcp/add'),
      // The Workshop's helper finds servers for an app; Back returns here.
      onWorkshop: () => openWorkshop(context, const WorkshopRequest()),
      import: mcpServerImport(l10n),
      list: (query, search, room) =>
          _ServersList(query: query, search: search, room: room),
    );
  }
}

class _ServersList extends ConsumerWidget {
  const _ServersList({
    required this.query,
    required this.search,
    required this.room,
  });

  final String query;

  /// The page's search row, and the room the Add button takes at its foot
  /// (see [AgentsSearchPage]).
  final Widget search;
  final double room;

  /// Whether [server] matches the search: its name or host, matched as the
  /// model picker matches a model's name.
  bool _matches(McpServerConfig server) {
    final q = query.trim();
    return q.isEmpty ||
        fuzzyMatches(q, server.title) ||
        fuzzyMatches(q, mcpHost(server.url));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    // In place of the rows, as the Agents and Skills pages say it (and,
    // as theirs, read out as it comes: XC-58 line 4).
    Widget message(String text) => AgentsSearchPage(
      search: search,
      buttonRoom: room,
      message: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(
          context,
        ).textTheme.bodyMedium?.copyWith(color: context.appSecondaryText),
      ),
    );
    return switch (ref.watch(mcpServersProvider)) {
      AsyncData(value: final list) when list.isEmpty => message(
        l10n.mcpSettingsEmpty,
      ),
      AsyncData(value: final list) => switch (list.where(_matches).toList()) {
        // Agents' and Skills' words, as their page (UNC-292 B).
        final shown when shown.isEmpty => message(l10n.historyNoMatches),
        final shown => AgentsSearchPage(
          search: search,
          buttonRoom: room,
          list: (header, end) => ListView(
            padding: EdgeInsets.only(bottom: end),
            children: [
              ?header,
              // Clear of a side system bar or cutout, as the search row
              // and the rows (XC-46; REG-267 line 1).
              SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    0,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: SettingsInfoBanner(text: l10n.mcpSettingsIntro),
                ),
              ),
              for (final server in shown)
                SafeArea(
                  top: false,
                  bottom: false,
                  child: _ServerRow(config: server),
                ),
            ],
          ),
        ),
      },
      AsyncError() => message(l10n.errorGeneral),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

class _ServerRow extends ConsumerWidget {
  const _ServerRow({required this.config});

  final McpServerConfig config;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return McpServerTile(
      server: config,
      title: config.title,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            config.builtIn
                ? '${l10n.mcpBuiltInLabel} · ${mcpServerHost(l10n, config)}'
                : mcpServerHost(l10n, config),
          ),
          const SizedBox(height: AppSpacing.xs),
          McpStatusLine(config: config),
        ],
      ),
      // Share and Delete in the row's ⋮, as an agent's row has them; Delete
      // is red, as on the Agents and Skills pages (owner, 2026-11-19,
      // MENU-1 A; two buttons from request 29 until then).
      trailing: MoreActionsMenu(
        tooltip: l10n.moreActionsNamed(config.title),
        actions: [
          MoreAction(
            label: l10n.actionShare,
            icon: AppIcons.share,
            onSelected: () => shareMcpServer(context, ref, config),
          ),
          // Built in: always listed, never deleted (owner, 2026-11-21).
          if (!config.builtIn)
            MoreAction(
              label: l10n.actionDelete,
              icon: AppIcons.delete,
              destructive: true,
              onSelected: () => deleteMcpServer(context, ref, config),
            ),
        ],
      ),
      onTap: () => context.push('/settings/mcp/server/${config.id}'),
    );
  }
}

/// Request removal of [config], once the user confirms.
/// True once hidden with Undo offered; the server and key go when it closes.
Future<bool> deleteMcpServer(
  BuildContext context,
  WidgetRef ref,
  McpServerConfig config,
) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await confirmDestructive(
    context,
    title: l10n.mcpSettingsDelete,
    body: l10n.mcpSettingsDeleteConfirm(config.title),
    actionLabel: l10n.mcpSettingsDelete,
  );
  if (!confirmed || !context.mounted) return false;
  final pending = ref.read(pendingMcpRemovalsProvider.notifier);
  final service = ref.read(mcpServerServiceProvider);
  final deletedNames = ref.read(mcpDeletedServerNamesProvider.notifier);
  // The commit comes 8 s later, often after this page has closed.
  final container = ProviderScope.containerOf(context, listen: false);
  pending.add(config.id);
  unawaited(
    ref
        .read(durableRemovalServiceProvider)
        .offer(
          successMessage: l10n.historyItemDeleted,
          failureMessage: l10n.mcpSettingsDeleteFailed,
          restore: () => pending.remove(config.id),
          commit: () async {
            try {
              await service.delete(config.id);
              // Kept only now, past Undo, and before the agents' rows show
              // the server as missing (owner, 2026-11-18, REG-276.2).
              await deletedNames.remember(config.id, config.title);
              // The lists read before the delete still hold the server. Chat's
              // one-shot list is read again, which the live list's own read of
              // the delete comes before, so neither shows it again once it
              // leaves the pending set (REG-303 line 7). A list Chat shows
              // reads again on a frame: not forever, if none comes. A read
              // that fails leaves the delete done, not reported as failed:
              // Chat's list is read again with the next refresh.
              container.invalidate(mcpChatServersProvider);
              await container
                  .read(mcpChatServersProvider.future)
                  .timeout(
                    const Duration(seconds: 2),
                    onTimeout: () => const <McpServerConfig>[],
                  )
                  .catchError((Object _) => const <McpServerConfig>[]);
            } finally {
              pending.remove(config.id);
            }
          },
        ),
  );
  return true;
}

/// A server's status and the count of its tools that are on (Connected,
/// Connecting…, Needs its address, Needs a key, Error or Not checked yet),
/// then, on lines of their own, why it failed, or how many of its tools the
/// server changed
/// since they were chosen. All of it is what Buddy last learned from the
/// server, saved with it ([McpServerStatus]): showing it asks the server
/// nothing (owner, 2026-11-14). Connecting… is a Refresh tools running now.
class McpStatusLine extends ConsumerWidget {
  const McpStatusLine({super.key, required this.config, this.reason = true});

  /// Whether to say why listing failed; the server's page says it in its
  /// Tools card instead.
  final bool reason;

  final McpServerConfig config;

  (String, Color, String?) _status(
    AppLocalizations l10n,
    ColorScheme cs,
    AsyncValue<List<McpToolInfo>?> listing, {
    required bool keyUnconfirmed,
  }) {
    // Loading with something before it is a Refresh tools running; the
    // first load only reads what is saved.
    if (listing.isLoading && (listing.hasValue || listing.hasError)) {
      return (l10n.mcpSettingsStatusConnecting, cs.onSurfaceVariant, null);
    }
    // The warning tone: something for the user to do. The address first:
    // the page it opens takes the key too (DATA-50 A).
    if (config.needsAddress) {
      return (l10n.mcpSettingsStatusNeedsAddress, AppColors.systemOrange, null);
    }
    if (listing case AsyncError(error: McpMissingSecretException())) {
      // The warning tone: something for the user to do.
      return (l10n.mcpSettingsStatusNeedsKey, AppColors.systemOrange, null);
    }
    // GitHub on a fresh install, its key not confirmed saved yet.
    if (keyUnconfirmed) {
      return (l10n.mcpSettingsStatusNeedsKey, AppColors.systemOrange, null);
    }
    final saved = config.status;
    if (saved.error case final code?) {
      return (
        l10n.mcpSettingsStatusError,
        cs.error,
        reason ? mcpErrorText(l10n, mcpErrorFromCode(code)) : null,
      );
    }
    if (saved.checkedAt == null) {
      return (l10n.mcpSettingsStatusNotChecked, cs.onSurfaceVariant, null);
    }
    return (
      l10n.mcpSettingsStatusConnected,
      cs.primary,
      switch (saved.changedCount(config.toolPolicy)) {
        0 => null,
        final changed => l10n.mcpSettingsChangedCount(changed),
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final on = config.toolPolicy.values.where((p) => p.on).length;
    final tools = l10n.mcpSettingsToolCount(on);
    final listing = ref.watch(mcpServerToolsProvider(config.id));
    // A built-in server known to wait for its key (never set up, needs one:
    // GitHub on a fresh install) reads Needs a key until the key store says
    // its key is saved (a locked keyring retries for seconds; one that can't
    // answer never does), as the chat's count has it and its page's key
    // rows read Add key (owner, 2026-11-28, SET-54.4 A).
    final keyUnconfirmed =
        config.awaitsKey &&
        ref.watch(mcpSecretSavedProvider(config.keyRef)).value != true;
    final (status, color, more) = _status(
      l10n,
      cs,
      listing,
      keyUnconfirmed: keyUnconfirmed,
    );
    // A built-in server not used yet: its first use chooses its tools. A
    // first use that failed reads its error, as the chat's sheet does
    // (REG-312 line 5).
    final ready =
        !keyUnconfirmed &&
        config.builtIn &&
        config.neverListed &&
        config.status.error == null &&
        !listing.isLoading &&
        !listing.hasError &&
        listing.value == null;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    final fontSize = style?.fontSize ?? 12;
    final lineHeight = MediaQuery.textScalerOf(context).scale(fontSize) * 1.4;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The dot on the first line's centre, as the web search pill's.
        SizedBox(
          height: lineHeight,
          child: Center(
            child: Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: ready ? cs.primary : color,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            ready
                ? l10n.mcpBuiltInReady
                : [l10n.mcpSettingsStatusLine(status, tools), ?more].join('\n'),
            style: style?.copyWith(height: 1.4),
          ),
        ),
      ],
    );
  }
}
