import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/tools/buddy_tool.dart';
import '../../services/mcp/mcp_gallery.dart';
import '../../services/mcp/mcp_images.dart';
import '../../services/mcp/mcp_providers.dart';
import '../../services/mcp/mcp_server_status.dart';
import '../../services/mcp/mcp_tool_source.dart'
    show McpInputRequiredException, McpProtocolException, mcpErrorFromCode;
import '../../ui/app_icons.dart';
import '../../ui/file_type_groups.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_markdown.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_switch.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/config_panel_widgets.dart' show OptionMark;
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/reduced_motion.dart';
import '../../ui/widgets/scroll_column.dart';
import '../../ui/widgets/search_box.dart';
import '../../ui/widgets/searches_block.dart' show ReplyCardRow;
import '../settings/backup/widgets/backup_layout.dart' show BackupNotice;
import '../settings/mcp/mcp_widgets.dart'
    show mcpNeedsKeyNotice, McpBadge, mcpErrorText, mcpServerIcon;
import '../settings/widgets/settings_section.dart';
import 'mcp_chat_tools.dart';
import 'tool_output_language.dart';

/// The MCP servers Chat and the Workshop list, read once and
/// again whenever it is invalidated: by the Tools sheet as it opens and by
/// Settings › MCP servers after each change. A future rather than the
/// database's live query ([mcpServersProvider]), as the app's other
/// always-on screens read theirs.
final mcpChatServersProvider = FutureProvider<List<McpServerConfig>>((
  ref,
) async {
  return ref.watch(mcpServerRepoProvider).listed();
});

/// The MCP servers a Tools option lists: every server added, or null while
/// they load. The option shows with none too, so the user finds it (owner,
/// 2026-11-16).
List<McpServerConfig>? watchMcpServers(WidgetRef ref) {
  final pending = ref.watch(pendingMcpRemovalsProvider);
  // Keep the cached rows during a Settings refresh as well as during Undo.
  return ref
      .watch(mcpChatServersProvider)
      .value
      ?.where((s) => !pending.contains(s.id))
      .toList();
}

/// [mcpActiveServerIds] of [chosen], counting a server whose key the key
/// store lacks (a custom server restored without keys) as off, and a
/// built-in one never listed whose key it holds (Context7 given a key whose
/// first listing failed) as on, as the chat's MCP servers sheet shows them:
/// probed, never read (REG-309 line 5, REG-312 line 5).
Set<String> watchMcpActiveServerIds(
  WidgetRef ref,
  Set<String> chosen,
  List<McpServerConfig> servers,
) {
  final keyMissing = <String>{};
  final keySaved = <String>{};
  for (final s in servers) {
    if (!chosen.contains(s.id) || !s.hasSecret) continue;
    switch (ref.watch(mcpSecretSavedProvider(s.keyRef)).value) {
      case true:
        keySaved.add(s.id);
      case false:
        keyMissing.add(s.id);
      case null:
    }
  }
  return mcpActiveServerIds(
    chosen,
    servers,
    keyMissing: keyMissing,
    keySaved: keySaved,
  );
}

/// The Tools row of a tool's options dropdown (Chat, the Workshop): how
/// many servers are on, opening the Tools sheet. Disabled for a model that
/// can't use tools: its name, greyed, the reason in a tooltip.
class McpToolsOptionRow extends ConsumerWidget {
  const McpToolsOptionRow({
    super.key,
    required this.servers,
    required this.selected,
    required this.toolsOk,
    required this.incognito,
    required this.onChanged,
    this.onSheetClosed,
    this.mark,
  });

  final List<McpServerConfig> servers;
  final Set<String> selected;
  final bool toolsOk;
  final bool incognito;
  final void Function(String serverId, bool on) onChanged;

  /// Called once the sheet closes; a dropdown uses it to stay open.
  final VoidCallback? onSheetClosed;

  /// The "from the agent" mark, as the Web row has; the row is read with it.
  final OptionMark? mark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final on = watchMcpActiveServerIds(ref, selected, servers).length;
    final value = !toolsOk
        ? null
        : on == 0
        ? l10n.mcpChatToolsOff
        : l10n.mcpChatToolsOn(on);
    final tile = ListTile(
      dense: true,
      enabled: toolsOk,
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      leading: const SizedBox(
        width: 24,
        child: Icon(AppIcons.mcpServers, size: 20),
      ),
      // Off for a model that can't use tools: its name, greyed, as Chat's
      // Web access row (C67-7 A, owner, 2026-11-15).
      title: Text(
        l10n.mcpChatTools,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: toolsOk ? null : theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?mark,
          if (value != null)
            Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: context.appSecondaryText,
              ),
            ),
          const SizedBox(width: AppSpacing.xs),
          const Icon(AppIcons.chevron, size: 18),
        ],
      ),
      onTap: !toolsOk
          ? null
          : () async {
              // From the navigator's context: this row unmounts if its
              // dropdown closes while the sheet is up.
              final host = Navigator.of(context).context;
              await showMcpToolsSheet(
                host,
                selected: selected,
                incognito: incognito,
                onChanged: onChanged,
              );
              onSheetClosed?.call();
            },
    );
    // Read with its mark (owner, 2026-11-29, AGENT-MARK-SR A).
    final read = Semantics(hint: mark?.semanticsHint(context), child: tile);
    // The reason, a long press (or the mouse) away.
    return toolsOk
        ? read
        : Tooltip(message: l10n.mcpChatToolsUnsupported, child: read);
  }
}

/// The Tools sheet: one switch per MCP server added in Settings, for this
/// chat only (MCP_PLAN §6.2). As tall as the model picker, with its search
/// field (owner, 2026-11-14, r53).
Future<void> showMcpToolsSheet(
  BuildContext context, {
  required Set<String> selected,
  required bool incognito,
  required void Function(String serverId, bool on) onChanged,
}) => showAppPickerSheet<void>(
  context: context,
  builder: (_) => McpToolsSheet(
    selected: selected,
    incognito: incognito,
    onChanged: onChanged,
  ),
);

class McpToolsSheet extends ConsumerStatefulWidget {
  const McpToolsSheet({
    super.key,
    required this.selected,
    required this.incognito,
    required this.onChanged,
  });

  final Set<String> selected;
  final bool incognito;
  final void Function(String serverId, bool on) onChanged;

  @override
  ConsumerState<McpToolsSheet> createState() => _McpToolsSheetState();
}

class _McpToolsSheetState extends ConsumerState<McpToolsSheet> {
  late final _selected = {...widget.selected};
  String _query = '';

  /// The page that scrolls as one where the list has no room of its own; the
  /// list keeps the sheet's primary scroll.
  final _page = ScrollController();

  /// Keeps the search field, its text and its focus (so the keyboard) as it
  /// moves between the folded and the full layout.
  final _searchKey = GlobalKey();

  /// The least room the list keeps under the title and search before the
  /// three scroll as one: a row's target.
  static const double _room = kMinInteractiveDimension;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Opened from a screen that may have read the list before a server was
    // added or deleted in Settings: read it again.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(mcpChatServersProvider);
    });
  }

  void _set(String id, bool on) {
    setState(() => on ? _selected.add(id) : _selected.remove(id));
    widget.onChanged(id, on);
  }

  /// Whether [server] is found by the search: its name or its address's
  /// host, matched as the model picker matches a model's name.
  bool _found(McpServerConfig server) {
    final q = _query.trim();
    return q.isEmpty ||
        fuzzyMatches(q, server.title) ||
        fuzzyMatches(q, Uri.tryParse(server.url)?.host ?? '');
  }

  /// Add server, as the agent picker's New agent: a custom server's setup
  /// over the screen the sheet was opened on, and each server saved there
  /// turned on for this conversation once it closes, as New skill turns its
  /// skill on (owner, 2026-11-16). Leaving it without saving changes
  /// nothing; the tools' approval is Settings' as ever.
  Future<void> _addServer() async {
    final router = GoRouter.of(context);
    // The sheet is gone once the setup opens: what runs after it is read
    // from the app's container.
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = container.read(mcpServerRepoProvider);
    final onChanged = widget.onChanged;
    final before = repo.listed();
    Navigator.of(context).pop();
    final closed = router.push<Object?>('/settings/mcp/add');
    final known = {for (final s in await before) s.id};
    await closed;
    final added = [
      for (final s in await repo.listed())
        if (!known.contains(s.id)) s.id,
    ];
    if (added.isEmpty) return;
    container.invalidate(mcpChatServersProvider);
    for (final id in added) {
      onChanged(id, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final servers = watchMcpServers(ref);
    final found = (servers ?? const []).where(_found).toList();
    final note = theme.textTheme.bodySmall?.copyWith(
      color: context.appSecondaryText,
    );
    // Laid out as the model picker: the title folds and the search field is
    // drawn compact at the top while a short on-screen keyboard is up; else
    // the title and search stay above the list while they leave it a row,
    // and everything scrolls as one page where they don't (XC-50.9).
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (v) => setState(() => _query = v),
      ),
    );
    final rows = <Widget>[
      // While a query is typed the explanation steps aside, so what it finds
      // (or "No matching servers") starts right under the field, as in the
      // model picker, also at 320 px with OS text ×2 (ChkChatUi58).
      if (_query.trim().isEmpty) ...[
        Text(l10n.mcpChatToolsHint, style: note),
        if (widget.incognito) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(l10n.mcpChatToolsIncognito, style: note),
        ],
        const SizedBox(height: AppSpacing.sm),
      ],
      // None listed: say so and where to add one, as the agent picker
      // does, the + above opening a custom server's setup (owner,
      // 2026-11-16); the built-in servers are always listed. Nothing while
      // the list loads.
      if (servers == null)
        const SizedBox.shrink()
      else if (servers.isEmpty)
        Text(l10n.mcpChatToolsEmpty, style: theme.textTheme.bodyMedium)
      else if (found.isEmpty)
        Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Text(
            l10n.mcpChatNoMatches,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.appSecondaryText),
          ),
        )
      else
        StackedRowsCard(
          rows: [
            for (final s in found)
              _ServerSwitch(
                server: s,
                value: _selected.contains(s.id),
                onChanged: (on) => _set(s.id, on),
              ),
          ],
        ),
      const SizedBox(height: AppSpacing.md),
    ];
    const inset = EdgeInsets.symmetric(horizontal: AppSpacing.md);
    Widget list() => ListView(
      padding: inset,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: rows,
    );
    if (folded) {
      return CustomScrollView(
        primary: false,
        slivers: [
          if (servers?.isNotEmpty ?? false) SliverToBoxAdapter(child: search),
          SliverFillRemaining(child: list()),
        ],
      );
    }
    return Scrollbar(
      controller: _page,
      child: CustomScrollView(
        controller: _page,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: AppPickerHeader(
              title: l10n.mcpChatTools,
              actions: [
                // As the agent picker's New agent: a custom server's setup,
                // over this screen, which it returns to once one is
                // saved, with that server on here (owner, 2026-11-16).
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.add),
                  tooltip: l10n.mcpSettingsAdd,
                  onPressed: _addServer,
                ),
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.navSettings),
                  tooltip: l10n.mcpChatManageServers,
                  onPressed: () {
                    final router = GoRouter.of(context);
                    Navigator.of(context).pop();
                    router.push('/settings/mcp');
                  },
                ),
              ],
            ),
          ),
          // Nothing to search with no server added: the field comes once
          // there is one (owner, 2026-11-16, request 22).
          if (servers?.isNotEmpty ?? false) SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _room,
            list,
            () => SliverPadding(
              padding: inset,
              sliver: SliverList.list(children: rows),
            ),
          ),
        ],
      ),
    );
  }
}

/// One server of the sheet: its host and the tools a turn would offer from
/// it (on, and not changed since the user chose them), or why it offers
/// none (Needs its address, Needs a key, Error), as Settings lists them:
/// what is saved with the server, so opening the sheet asks no server
/// anything (owner, 2026-11-14). A built-in server not used yet is Ready to
/// use: its first turn chooses its tools. A server without its address (a
/// backup made without keys left it out, DATA-50 A) is off and can't be
/// turned on until it is entered in Settings. One without its key (GitHub
/// until its token is added) is off with its switch greyed; the row says
/// it needs a key, with Add key (owner, 2026-11-21).
class _ServerSwitch extends ConsumerWidget {
  const _ServerSwitch({
    required this.server,
    required this.value,
    required this.onChanged,
  });

  final McpServerConfig server;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final noAddress = server.needsAddress;
    // Probed in the key store, not asked of the server. Until it answers,
    // a built-in server known to wait for its key (GitHub on a fresh
    // install) reads as missing it, as the chat's count has it (owner,
    // 2026-11-28, SET-54.4 A).
    final keySaved = server.hasSecret
        ? ref.watch(mcpSecretSavedProvider(server.keyRef)).value
        : null;
    final keyMissing =
        server.hasSecret &&
        (keySaved == false || (keySaved == null && server.awaitsKey));
    final tools = noAddress
        ? l10n.mcpSettingsStatusNeedsAddress
        : keyMissing
        ? l10n.mcpSettingsStatusNeedsKey
        : server.status.error != null
        ? l10n.mcpSettingsStatusError
        : server.builtIn && server.neverListed
        ? l10n.mcpBuiltInReady
        : l10n.mcpChatServerTools(mcpOfferedTools(server).length);
    final on = value && !noAddress && !keyMissing;
    return MergeSemantics(
      child: ListTile(
        enabled: !noAddress,
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        leading: SizedBox(
          width: 24,
          child: Icon(mcpServerIcon(server.galleryId), size: 20),
        ),
        title: Text(server.title, style: theme.textTheme.bodyMedium),
        subtitle: Text(
          [
            Uri.tryParse(server.url)?.host ?? '',
            tools,
          ].where((s) => s.isNotEmpty).join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
        // The row is the one Tab stop and toggles; the switch only takes a
        // tap, as in a SwitchListTile (XC-56).
        trailing: ExcludeFocus(
          child: AppSwitch(
            // The row's title reads the name; merged, the switch adds only
            // its state, so the row is read once.
            label: '',
            value: on,
            onChanged: noAddress || keyMissing ? null : onChanged,
            activeTrackColor: theme.colorScheme.primary,
          ),
        ),
        onTap: noAddress
            ? null
            : keyMissing
            ? () => mcpNeedsKeyNotice(context, ref, server)
            : () => onChanged(!value),
      ),
    );
  }
}

/// What an approval card's notes call the conversation it is in.
enum McpApprovalWord {
  /// Chat's card: "This chat …".
  chat,

  /// The Workshop's: "This session …" (owner, 2026-11-16, AGT-44 line 3).
  session,

  /// A Free talk call's: "This call …" in English; Chinese keeps 此对话,
  /// which fits a call (owner, 2026-11-25, CHAT-54.2 A).
  call,
}

/// The approval card inline in a streaming reply (MCP_PLAN §6.2): "Allow
/// Context7 to run Query Documentation?", the arguments, the server's
/// "may change or delete data" warning, and Allow once, Allow for this reply
/// and Deny. A `web_fetch` asked for after MCP output reads "Allow Buddy to
/// open example.org?" with the full URL and offers Allow once and Deny; a
/// tool on Ask when risky, asked only because the chat took in outside
/// content, also says so (§6.3). When it appears, the list scrolls so its
/// answers show. The reply waits here without a timeout; Stop answers Deny.
class McpApprovalCard extends StatefulWidget {
  const McpApprovalCard({
    super.key,
    required this.pending,
    required this.fontSize,
    this.word = McpApprovalWord.chat,
  });

  final PendingToolApproval pending;
  final double fontSize;

  /// What its notes call the conversation: Chat's chat, the Workshop's
  /// session or a call.
  final McpApprovalWord word;

  @override
  State<McpApprovalCard> createState() => _McpApprovalCardState();

  /// [text] with each of [names] in bold where it appears.
  static TextSpan _boldNames(
    String text,
    List<String> names,
    TextStyle? style,
  ) {
    final spans = <TextSpan>[];
    var rest = text;
    for (final name in names) {
      final at = name.isEmpty ? -1 : rest.indexOf(name);
      if (at < 0) continue;
      spans
        ..add(TextSpan(text: rest.substring(0, at)))
        ..add(
          TextSpan(
            text: name,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        );
      rest = rest.substring(at + name.length);
    }
    spans.add(TextSpan(text: rest));
    return TextSpan(style: style, children: spans);
  }
}

class _McpApprovalCardState extends State<McpApprovalCard> {
  @override
  void initState() {
    super.initState();
    // The card lands at the reply's end, often below the window's foot (a
    // phone on its side showed only its title): bring its answers into view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: reducedMotion(context)
            ? Duration.zero
            : const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final pending = widget.pending;
    final fontSize = widget.fontSize;
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final request = pending.request;
    final tool = request.tool;
    final input = request.input;
    final url = request.fetchUrl;
    final body = theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize);
    final small = theme.textTheme.bodySmall?.copyWith(
      fontSize: fontSize - 2,
      color: context.appSecondaryText,
    );
    final host = url == null || url.host.isEmpty ? '${input['url']}' : url.host;
    final title = tool == null
        ? l10n.mcpApprovalOpenTitle(host)
        : l10n.mcpApprovalTitle(request.serverTitle ?? '', request.toolTitle);
    final names = tool == null
        ? [host]
        : [request.serverTitle ?? '', request.toolTitle];
    // On Ask when risky: asked only by the outside-content rule.
    final askedForRisk = tool?.approval == ToolApprovalPolicy.askWhenRisky;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: SettingsCard(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          // Its own node, each line a node of its own in reading order: the
          // heading and the live region are the title and the waiting line
          // alone, not the card's other lines or the reply above, and the
          // warning and notes come after the title (REG-267 line 11).
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FirstLineIcon(
                        AppIcons.mcpServers,
                        style: body,
                        size: 20,
                        color: context.appAccentText,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text.rich(
                          McpApprovalCard._boldNames(title, names, body),
                          semanticsLabel: title,
                        ),
                      ),
                    ],
                  ),
                ),
                if (tool?.destructiveHint ?? false) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _WarningLabel(
                    text: l10n.mcpApprovalMayChange,
                    fontSize: fontSize,
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                if (tool == null) ...[
                  Text(
                    '${input['url'] ?? ''}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: fontSize - 1,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(switch (widget.word) {
                    McpApprovalWord.chat => l10n.mcpApprovalOpenNote,
                    McpApprovalWord.session => l10n.mcpApprovalOpenNoteSession,
                    McpApprovalWord.call => l10n.mcpApprovalOpenNoteCall,
                  }, style: small),
                ] else ...[
                  _FoldedArguments(input: input, fontSize: fontSize),
                  if (askedForRisk) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(switch (widget.word) {
                      McpApprovalWord.chat => l10n.mcpApprovalOutsideNote,
                      McpApprovalWord.session =>
                        l10n.mcpApprovalOutsideNoteSession,
                      McpApprovalWord.call => l10n.mcpApprovalOutsideNoteCall,
                    }, style: small),
                  ],
                ],
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    // The spinner centred in the title icon's 20 px, so the
                    // text starts where the title's does (C67-3 A, owner,
                    // 2026-11-15).
                    const SizedBox(
                      width: 20,
                      child: Center(
                        child: SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(l10n.mcpApprovalWaiting, style: small),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    FilledButton(
                      onPressed: () =>
                          pending.answer(ToolApprovalAnswer.allowOnce),
                      child: Text(l10n.mcpApprovalAllowOnce),
                    ),
                    if (tool != null)
                      OutlinedButton(
                        onPressed: () =>
                            pending.answer(ToolApprovalAnswer.allowForReply),
                        child: Text(l10n.mcpApprovalAllowForReply),
                      ),
                    TextButton(
                      onPressed: () => pending.answer(ToolApprovalAnswer.deny),
                      child: Text(l10n.mcpApprovalDeny),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WarningLabel extends StatelessWidget {
  const _WarningLabel({required this.text, required this.fontSize});

  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(
      context,
    ).textTheme.labelMedium?.copyWith(color: cs.error, fontSize: fontSize - 2);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 2,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FirstLineIcon(
              AppIcons.statusWarning,
              style: style,
              size: 16,
              color: cs.error,
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(child: Text(text, style: style)),
          ],
        ),
      ),
    );
  }
}

/// The approval card's arguments (C67-2 B, owner, 2026-11-15): each value
/// cut to [McpArguments.foldedLines] lines, as on a finished call, and,
/// when any is cut, a button under them that says how many drawn lines are
/// hidden ("Show all (21 more lines)") and shows every line in place; "Show
/// less" folds them again. So what Allow sends can all be read first.
class _FoldedArguments extends StatefulWidget {
  const _FoldedArguments({required this.input, required this.fontSize});

  final Map<String, dynamic> input;
  final double fontSize;

  @override
  State<_FoldedArguments> createState() => _FoldedArgumentsState();
}

class _FoldedArgumentsState extends State<_FoldedArguments> {
  bool _open = false;

  /// The drawn lines past the fold in every value, at [width], with the
  /// style [McpArguments] draws them in.
  int _hidden(BuildContext context, double width) {
    var style = DefaultTextStyle.of(
      context,
    ).style.merge(McpArguments.valueStyle(context, widget.fontSize));
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    var hidden = 0;
    for (final value in widget.input.values) {
      final painter = TextPainter(
        text: TextSpan(text: mcpArgumentText(value), style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      )..layout(maxWidth: width);
      final lines = painter.computeLineMetrics().length;
      painter.dispose();
      if (lines > McpArguments.foldedLines) {
        hidden += lines - McpArguments.foldedLines;
      }
    }
    return hidden;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final hidden = _hidden(context, constraints.maxWidth);
        final arguments = McpArguments(
          input: widget.input,
          fontSize: widget.fontSize,
          maxLines: _open ? null : McpArguments.foldedLines,
        );
        if (hidden == 0) return arguments;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            arguments,
            _FoldToggle(
              label: _open
                  ? l10n.mcpApprovalShowLess
                  : l10n.mcpApprovalShowAll(hidden),
              onPressed: () => setState(() => _open = !_open),
            ),
          ],
        );
      },
    );
  }
}

/// Show all (or Show less) under folded arguments: the text buttons' pill
/// and inside padding, moved out by that padding so the label starts under
/// the arguments (DESIGN.md §2).
class _FoldToggle extends StatelessWidget {
  const _FoldToggle({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final padding =
        (TextButton(
                  onPressed: null,
                  child: const SizedBox.shrink(),
                ).defaultStyleOf(context).padding?.resolve(const {}) ??
                EdgeInsets.zero)
            .resolve(direction);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Transform.translate(
        offset: Offset(
          direction == TextDirection.rtl ? padding.right : -padding.left,
          0,
        ),
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.standard,
            alignment: AlignmentDirectional.centerStart,
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

/// A tool call's arguments as key/value rows (long values are cut to
/// [foldedLines] lines; the details sheet shows them whole, the approval
/// card on a tap).
class McpArguments extends StatelessWidget {
  const McpArguments({
    super.key,
    required this.input,
    required this.fontSize,
    this.maxLines = foldedLines,
  });

  /// How many lines a value shows before it is cut.
  static const foldedLines = 6;

  /// The style a value is drawn in.
  static TextStyle? valueStyle(BuildContext context, double fontSize) =>
      Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: fontSize - 1);

  final Map<String, dynamic> input;
  final double fontSize;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final key = theme.textTheme.labelMedium?.copyWith(
      fontSize: fontSize - 2,
      color: context.appSecondaryText,
    );
    final value = valueStyle(context, fontSize);
    if (input.isEmpty) {
      return Text(
        AppLocalizations.of(context).mcpApprovalNoArguments,
        style: key,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final e in input.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(e.key, style: key),
                  Text(
                    mcpArgumentText(e.value),
                    style: value,
                    maxLines: maxLines,
                    overflow: maxLines == null ? null : TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The tool-step card under a reply (MCP_PLAN §6.2), "MCP tools · 3 calls":
/// one compact row per MCP call, its tool at the start and its server at the
/// end, as the Web access card's rows have their engine (owner, 2026-11-20,
/// REPLY-1 A); a tap shows its inputs and its (cut) output, images included.
class McpToolStepsBlock extends StatelessWidget {
  const McpToolStepsBlock({
    super.key,
    required this.steps,
    required this.fontSize,
    required this.replyFontSize,
    this.initiallyExpanded = false,
  });

  final List<ToolStep> steps;

  /// The card's size, the reply's meta size.
  final double fontSize;

  /// The reply's Text size: a call's details open at it, as the approval
  /// card shows the same inputs (owner, 2026-11-24, XC-69 line 2 A).
  final double replyFontSize;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    // A declined or stopped call is the user's doing, not a failure.
    final anyFailed = steps.any((s) => !s.ok && !s.declined && !s.stopped);
    final headerStyle = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: fontSize,
    );
    return Material(
      color: Colors.transparent,
      child: Theme(
        data: theme.copyWith(
          dividerColor: Colors.transparent,
          listTileTheme: theme.listTileTheme.copyWith(
            visualDensity: VisualDensity.compact,
            minVerticalPadding: 0,
          ),
        ),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          dense: true,
          minTileHeight: 32,
          tilePadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 0,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          collapsedShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          // A row's icon and text line up with the header's and with the web
          // searches card's rows (SearchesBlock: 8 px in): 4 px here and the
          // row's own 4 px inside its highlight, which keeps 4 px of room
          // around them.
          childrenPadding: const EdgeInsets.only(
            left: AppSpacing.xs,
            right: AppSpacing.xs,
            bottom: AppSpacing.sm,
          ),
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FirstLineIcon(
                AppIcons.mcpServers,
                style: headerStyle,
                size: 16,
                color: anyFailed
                    ? theme.colorScheme.error
                    : theme.colorScheme.outline,
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  '${l10n.mcpStepsTitle} · ${l10n.mcpStepCount(steps.length)}',
                  style: headerStyle,
                ),
              ),
            ],
          ),
          children: [
            for (final step in steps)
              _StepRow(
                step: step,
                fontSize: fontSize,
                detailsFontSize: replyFontSize,
              ),
          ],
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.fontSize,
    required this.detailsFontSize,
  });

  final ToolStep step;
  final double fontSize;

  /// The size the details open at ([McpToolStepsBlock.replyFontSize]).
  final double detailsFontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurface,
      fontSize: fontSize,
    );
    final status = _stepStatus(l10n, step);
    final label = _stepLabel(step);
    // The server, at the end as a web row's engine; a call the user declined
    // or stopped says so before it: "Declined · GitHub" (owner, 2026-11-20).
    final source = [
      if (step.declined || step.stopped) status,
      if (step.server.isNotEmpty) step.server,
    ].join(' · ');
    void open() => showAppPickerSheet<void>(
      context: context,
      builder: (_) => McpToolStepDetails(step: step, fontSize: detailsFontSize),
    );
    // One node that a screen reader activates to open the details. The
    // whole row is the target: 24 px, as compact as a web row (DESIGN.md
    // XC-25's exception, owner, 2026-11-20, REPLY-1 A).
    return Semantics(
      button: true,
      label: l10n.mcpStepSpoken(label, status),
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.xs),
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: ReplyCardRow.minHeight),
          // Centred in the row; a tool on several lines stays beside the
          // icon's first line.
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: 2,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FirstLineIcon(
                    step.declined
                        ? AppIcons.keyBlocked
                        : step.stopped
                        ? AppIcons.stop
                        : step.ok
                        ? AppIcons.statusSuccess
                        : AppIcons.statusError,
                    style: style,
                    size: 14,
                    color: step.ok
                        ? AppColors.systemGreen
                        : step.declined || step.stopped
                        ? theme.colorScheme.outline
                        : theme.colorScheme.error,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  // The source keeps a web row's 8 px from a wrapped tool
                  // and sits on its first line (CHAT-38 line 1), in the
                  // secondary grey (REG-267 line 12).
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(child: Text(step.tool, style: style)),
                        if (source.isNotEmpty) ...[
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            source,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: context.appSecondaryText,
                              fontSize: fontSize,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  FirstLineIcon(
                    AppIcons.chevron,
                    style: style,
                    size: ReplyCardRow.chevronSize,
                    color: theme.colorScheme.outline,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _stepLabel(ToolStep step) =>
    step.server.isEmpty ? step.tool : '${step.server} · ${step.tool}';

String _stepStatus(AppLocalizations l10n, ToolStep step) => step.declined
    ? l10n.mcpStepDeclined
    : step.stopped
    ? l10n.mcpStepStopped
    : step.ok
    ? l10n.mcpStepOk
    : l10n.mcpStepFailed;

/// Why a call failed, from its code: Settings' sentence, except that an
/// unreadable answer to a call is the reply's fault, not the address's
/// (Settings' "doesn't look like an MCP server" is for a server it can't
/// list; coordinator, 2026-11-15), and that a call can ask for input Buddy
/// can't collect yet (owner, 2026-11-18, REG-263.31 A).
String _stepFailureText(AppLocalizations l10n, String code) =>
    switch (mcpErrorFromCode(code)) {
      McpProtocolException() => l10n.mcpStepErrorUnreadable,
      McpInputRequiredException() => l10n.mcpStepErrorInputRequired,
      final error => mcpErrorText(l10n, error),
    };

/// One tool call's details, in a sheet (owner, 2026-11-20, TOOL-1 B): the
/// tool as its title, its server and a badge for how it ended under it, then
/// an Input | Output switch, opening on Output. Input is a table of what was
/// sent, with Copy and Save for it as JSON (CHAT-54.3 B, 2026-11-26);
/// Output is what came back as Markdown, as a reply draws it, with
/// Copy and Save, and code (JSON laid out, YAML, Python and so on) as a code
/// block (no Raw switch since the owner's CHAT-54 line 3 A note,
/// 2026-11-25; CHAT-54.3, 2026-11-26), then its
/// images; or that the user declined or stopped it, or why Buddy couldn't
/// run it, in the app's language (C67-8).
class McpToolStepDetails extends StatefulWidget {
  const McpToolStepDetails({
    super.key,
    required this.step,
    required this.fontSize,
  });

  final ToolStep step;
  final double fontSize;

  @override
  State<McpToolStepDetails> createState() => _McpToolStepDetailsState();
}

class _McpToolStepDetailsState extends State<McpToolStepDetails> {
  bool _output = true;

  /// The gap between the Input | Output switch's 48 px box and the 40 px
  /// outline it draws, above and below.
  static const _switchInset = AppSpacing.xs;

  /// The room above a tab's first content: the layer rule's 16 px under the
  /// switch's drawn outline (owner, 2026-11-27, XC-71.12 A), less the
  /// outline's inset in its box, and less the 8 px a Markdown output's or
  /// a code block's first block keeps above itself, so every tab's first
  /// content stands at the same place.
  double get _contentTop {
    final step = widget.step;
    final markdown =
        _output &&
        !step.declined &&
        !step.stopped &&
        step.failure == null &&
        step.output.trim().isNotEmpty;
    return AppSpacing.md - _switchInset - (markdown ? AppSpacing.sm : 0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final step = widget.step;
    final note = theme.textTheme.bodySmall?.copyWith(
      color: context.appSecondaryText,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: step.tool),
        // The layer rule's 8 px from the status line to the switch's drawn
        // outline, which stands 4 px inside its 48 px box (owner,
        // 2026-11-27, XC-71.12 A).
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            AppSpacing.sm - _switchInset,
          ),
          child: Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (step.server.isNotEmpty) Text(step.server, style: note),
              McpBadge(
                label: _stepStatus(l10n, step),
                color: step.ok
                    ? AppColors.systemGreen
                    : step.declined || step.stopped
                    ? cs.outline
                    : cs.error,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: false,
                label: Text('${l10n.mcpStepInput} · ${step.input.length}'),
              ),
              ButtonSegment(value: true, label: Text(l10n.mcpStepOutput)),
            ],
            selected: {_output},
            onSelectionChanged: (s) => setState(() => _output = s.first),
          ),
        ),
        Expanded(
          child: SelectionArea(
            contextMenuBuilder: appSelectionContextMenu,
            child: ScrollColumn(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                _contentTop,
                AppSpacing.md,
                AppSpacing.md,
              ),
              children: _output ? _outputTab(context, l10n, note) : _inputTab(),
            ),
          ),
        ),
      ],
    );
  }

  /// The input as a table, with Copy and Save under it, as under the
  /// Output, both giving the input as indented JSON (a value's line breaks
  /// written `\n`); Save offers the stamped name a JSON code block's Save
  /// gives (owner, 2026-11-26, CHAT-54.3 B).
  List<Widget> _inputTab() {
    final input = widget.step.input;
    final json = _json(input);
    return [
      _StepInputTable(input: input, fontSize: widget.fontSize),
      if (input.isNotEmpty)
        // Copy's highlight box on the table's edge, as under a reply
        // (owner, 2026-11-27, XC-71.13 A).
        MessageActions(
          edge: MessageActionsEdge.start,
          children: [
            CopyButton(text: json),
            SaveToFileButton(
              text: json,
              suggestedName: 'code.json',
              stamped: true,
            ),
          ],
        ),
    ];
  }

  List<Widget> _outputTab(
    BuildContext context,
    AppLocalizations l10n,
    TextStyle? note,
  ) {
    final step = widget.step;
    final output = step.output;
    // The output's text size, as the sheet drew it before.
    final fontSize = widget.fontSize - 1;
    return [
      if (step.declined)
        BackupNotice(text: l10n.mcpStepDeclinedDetail, warning: false)
      else if (step.stopped)
        BackupNotice(text: l10n.mcpStepStoppedDetail, warning: false)
      else if (step.failure case final code?)
        BackupNotice(
          text:
              '${l10n.mcpStepCouldNotRun(step.server, step.tool)}\n'
              '${_stepFailureText(l10n, code)}',
        )
      else ...[
        if (output.trim().isEmpty && step.images.isEmpty)
          Text(l10n.mcpStepNoOutput, style: note)
        else if (output.trim().isNotEmpty)
          ..._outputView(output, fontSize, step: step, l10n: l10n),
        if (step.outputCut)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              l10n.mcpStepOutputCut(ToolStep.maxOutputChars),
              style: note,
            ),
          ),
        for (final (i, image) in step.images.indexed)
          Padding(
            // A first picture with no text above it heads the tab.
            padding: EdgeInsets.only(
              top: i == 0 && output.trim().isEmpty ? 0 : AppSpacing.sm,
            ),
            child: _StepImage(image: image, number: i + 1),
          ),
        if (step.imagesLeftOut > 0)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              l10n.mcpStepImagesLeftOut(step.imagesLeftOut),
              style: note,
            ),
          ),
      ],
    ];
  }

  /// Every output is Markdown, drawn by [AppMarkdown] as a Chat reply is,
  /// with Copy and Save under it; only code is a code block, as in a reply,
  /// with its own language label, Copy and Save (owner, 2026-11-26,
  /// CHAT-54.3: [toolOutputCodeLanguage] says when). JSON is laid out
  /// first. An output cut at [ToolStep.maxOutputChars] no longer parses: it
  /// stays in the JSON block when the whole was JSON, decided before the
  /// cut, and is Markdown when it only started with a bracket (CHAT-54
  /// line 3 A, owner, 2026-11-25).
  List<Widget> _outputView(
    String output,
    double fontSize, {
    required ToolStep step,
    required AppLocalizations l10n,
  }) {
    // Whole, not folded: the sheet is there to show it, and it is cut at
    // [ToolStep.maxOutputChars] anyway.
    Widget code(String text, String language) => AppMarkdown(
      data: markdownCodeFence(text, language),
      fontSize: fontSize,
      selectable: false,
    );
    final trimmed = output.trim();
    final language = step.outputCut
        ? (step.cutOutputIsJson
              ? 'json'
              : toolOutputCodeLanguage(output, json: false))
        : toolOutputCodeLanguage(output);
    if (language == 'json' && !step.outputCut) {
      return [code(layoutJson(trimmed), 'json')];
    }
    if (language != null) {
      // The code as the server sent it, but for the blank lines around it.
      return [
        code(
          output.replaceFirst(RegExp(r'^(?:[ \t]*\n)+'), '').trimRight(),
          language,
        ),
      ];
    }
    return [
      AppMarkdown(data: output, fontSize: fontSize, selectable: false),
      // Copy and Save, as a code block's header has them, with the text
      // exactly as the server sent it; Save offers the code block's
      // stamped name for Markdown (owner, 2026-11-26, CHAT-54.3). Copy's
      // highlight box stands on the text's edge, as under a reply (owner,
      // 2026-11-27, XC-71.13 A).
      MessageActions(
        edge: MessageActionsEdge.start,
        children: [
          CopyButton(text: output),
          SaveToFileButton(
            text: output,
            suggestedName: 'code.md',
            stamped: true,
            mimeType: 'text/markdown',
            acceptedTypeGroups: [
              FileTypeGroups.labeled(
                FileTypeGroups.markdown,
                l10n.fileFilterMarkdown,
              ),
            ],
          ),
        ],
      ),
    ];
  }
}

/// [json], text `jsonDecode` reads, laid out as `JsonEncoder.withIndent`
/// lays it out, two spaces a level (owner, 2026-11-26: a tool's JSON output
/// laid out), by its whitespace alone: every string, number and literal
/// stays as the tool sent it, never decoded and written again, which would
/// change `1e3` to `1000.0` and a 20-digit integer's last digits (CHAT-56).
@visibleForTesting
String layoutJson(String json) {
  const space = ' \t\n\r';
  final out = StringBuffer();
  var depth = 0;
  void newline() => out
    ..write('\n')
    ..write('  ' * depth);
  int skip(int at) {
    while (at < json.length && space.contains(json[at])) {
      at++;
    }
    return at;
  }

  var i = skip(0);
  while (i < json.length) {
    final c = json[i];
    switch (c) {
      case '{' || '[':
        final close = c == '{' ? '}' : ']';
        final next = skip(i + 1);
        if (next < json.length && json[next] == close) {
          out.write('$c$close');
          i = next + 1;
        } else {
          out.write(c);
          depth++;
          newline();
          i++;
        }
      case '}' || ']':
        depth--;
        newline();
        out.write(c);
        i++;
      case ',':
        out.write(',');
        newline();
        i++;
      case ':':
        out.write(': ');
        i++;
      case '"':
        final start = i;
        var end = i + 1;
        while (end < json.length && json[end] != '"') {
          end += json[end] == '\\' ? 2 : 1;
        }
        i = math.min(end + 1, json.length);
        out.write(json.substring(start, i));
      default:
        var end = i;
        while (end < json.length && !'$space,:]}'.contains(json[end])) {
          end++;
        }
        out.write(json.substring(i, end));
        i = end;
    }
    i = skip(i);
  }
  return out.toString();
}

/// [value] as indented JSON, or as Dart writes it where it isn't JSON.
String _json(Object? value) {
  try {
    return const JsonEncoder.withIndent('  ').convert(value);
  } on JsonUnsupportedObjectError {
    return '$value';
  }
}

/// A call's inputs as a table, each name beside its value, a value cut to
/// [McpArguments.foldedLines] lines until Show all, as on the approval card
/// (owner, 2026-11-20, TOOL-1 B), at its sizes, each name on its value's
/// first line (owner, 2026-11-24, XC-69 line 2 A).
class _StepInputTable extends StatefulWidget {
  const _StepInputTable({required this.input, required this.fontSize});

  final Map<String, dynamic> input;
  final double fontSize;

  @override
  State<_StepInputTable> createState() => _StepInputTableState();
}

class _StepInputTableState extends State<_StepInputTable> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final keyStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
      fontSize: widget.fontSize - 2,
      color: context.appSecondaryText,
    );
    final valueStyle = McpArguments.valueStyle(context, widget.fontSize);
    if (widget.input.isEmpty) {
      return Text(l10n.mcpApprovalNoArguments, style: keyStyle);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        final bold = MediaQuery.boldTextOf(context);
        final base = DefaultTextStyle.of(context).style;
        TextPainter painter(String text, TextStyle? style) {
          var drawn = base.merge(style);
          if (bold) {
            drawn = drawn.merge(const TextStyle(fontWeight: FontWeight.bold));
          }
          return TextPainter(
            text: TextSpan(text: text, style: drawn),
            textDirection: direction,
            textScaler: scaler,
            locale: Localizations.maybeLocaleOf(context),
          );
        }

        // The names' column is as wide as the widest name, at most a third
        // of the row; a longer name wraps.
        var keyWidth = 0.0;
        for (final key in widget.input.keys) {
          final p = painter(key, keyStyle)..layout();
          keyWidth = math.max(keyWidth, p.width);
          p.dispose();
        }
        keyWidth = math.min(keyWidth.ceilToDouble(), constraints.maxWidth / 3);
        final valueWidth = constraints.maxWidth - keyWidth - AppSpacing.md;
        var hidden = 0;
        for (final value in widget.input.values) {
          final p = painter(mcpArgumentText(value), valueStyle)
            ..layout(maxWidth: valueWidth);
          final lines = p.computeLineMetrics().length;
          p.dispose();
          if (lines > McpArguments.foldedLines) {
            hidden += lines - McpArguments.foldedLines;
          }
        }
        final cut = _open ? null : McpArguments.foldedLines;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final e in widget.input.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: MergeSemantics(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      SizedBox(
                        width: keyWidth,
                        child: Text(e.key, style: keyStyle),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Text(
                          mcpArgumentText(e.value),
                          style: valueStyle,
                          maxLines: cut,
                          overflow: cut == null ? null : TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (hidden > 0)
              _FoldToggle(
                label: _open
                    ? l10n.mcpApprovalShowLess
                    : l10n.mcpApprovalShowAll(hidden),
                onPressed: () => setState(() => _open = !_open),
              ),
          ],
        );
      },
    );
  }
}

class _StepImage extends StatelessWidget {
  const _StepImage({required this.image, required this.number});

  final ToolImage image;
  final int number;

  static const _maxHeight = 320.0;

  /// Each picture's bytes, decoded once while its [ToolImage] lives (empty
  /// when they aren't base64), so every build draws the same [MemoryImage],
  /// which the image cache keys by the bytes' identity: decoding them again
  /// on each build, each return to Output and each opening of the sheet,
  /// added a cache entry per picture holding its whole file (CHAT-57 line
  /// 7, as CHAT-52 for stored pictures).
  static final _bytes = Expando<Uint8List>('ToolImage bytes');

  static Uint8List _decoded(ToolImage image) => _bytes[image] ??= () {
    try {
      return base64Decode(image.data);
    } on FormatException {
      return Uint8List(0);
    }
  }();

  @override
  Widget build(BuildContext context) {
    final bytes = _decoded(image);
    // A picture over the pixel cap, or whose size its header doesn't give,
    // saved before steps checked it, is shown as nothing, like one that
    // can't be read: decoding it would take width × height × 4 bytes at
    // once, a PNG having no scaled decode.
    if (bytes.isEmpty || !mcpImageFits(bytes)) return const SizedBox.shrink();
    final memory = MemoryImage(bytes);
    // Kept no larger than the box it is drawn in, at this screen's pixel
    // ratio (REG-260). The box and the painting are the same as for the
    // whole image: BoxFit.contain scales to the box.
    final ratio = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 8.0);
    return Semantics(
      image: true,
      label: AppLocalizations.of(context).mcpStepImage(number),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: _maxHeight),
          child: LayoutBuilder(
            builder: (context, constraints) => Image(
              image: ResizeImage(
                memory,
                width: constraints.hasBoundedWidth
                    ? (constraints.maxWidth * ratio).ceil()
                    : null,
                height: (_maxHeight * ratio).ceil(),
                policy: ResizeImagePolicy.fit,
              ),
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
