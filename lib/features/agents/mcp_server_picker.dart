import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../l10n/app_localizations.dart';
import '../../services/mcp/mcp_gallery.dart';
import '../../services/mcp/mcp_providers.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/search_box.dart';
import '../settings/mcp/mcp_widgets.dart' show mcpHost, mcpServerIcon;

/// Picks an MCP server to add to an agent (owner, 2026-11-16, request 32),
/// as [showSkillPicker] picks a skill: every server listed on this device
/// (the built-in ones too) that the agent doesn't name ([exclude]), with
/// search and Add server (a custom server's setup, as the Tools sheet's).
/// Returns the server id.
Future<String?> showMcpServerPicker(
  BuildContext context, {
  Set<String> exclude = const {},
}) => showAppPickerSheet<String>(
  context: context,
  builder: (context) => _McpServerPicker(exclude: exclude),
);

class _McpServerPicker extends ConsumerStatefulWidget {
  const _McpServerPicker({required this.exclude});
  final Set<String> exclude;

  @override
  ConsumerState<_McpServerPicker> createState() => _McpServerPickerState();
}

class _McpServerPickerState extends ConsumerState<_McpServerPicker> {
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

  /// Add server: a custom server's setup over the sheet; one saved there is the
  /// one picked, as New skill's skill is in the skill picker. Leaving it
  /// without saving keeps the sheet open.
  Future<void> _create() async {
    final navigator = Navigator.of(context);
    final repo = ref.read(mcpServerRepoProvider);
    final known = {for (final s in await repo.listed()) s.id};
    if (!mounted) return;
    await GoRouter.of(context).push<Object?>('/settings/mcp/add');
    final added = [
      for (final s in await repo.listed())
        if (!known.contains(s.id)) s.id,
    ];
    if (added.isNotEmpty && mounted) navigator.pop(added.first);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final loaded = ref.watch(mcpServersProvider);
    final all = loaded.asData?.value;
    final available = [
      for (final s in all ?? const <McpServerConfig>[])
        if (!widget.exclude.contains(s.id)) s,
    ];
    final q = _query.trim();
    final servers = [
      for (final s in available)
        if (q.isEmpty ||
            fuzzyMatches(q, s.title) ||
            fuzzyMatches(q, mcpHost(s.url)))
          s,
    ];

    // As the skill picker: while a short on-screen keyboard is up the title
    // folds and the search field is drawn compact at the sheet's top.
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (v) => setState(() => _query = v),
      ),
    );
    // A spinner while the list loads and the general error where it can't
    // be read, as the skill and agent pickers (owner, 2026-11-18, AGT-51.2
    // A); centred, as the skill picker's (REG-303 line 29).
    final message = Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: all == null && !loaded.hasError
          ? const Center(child: CircularProgressIndicator())
          : Text(
              all == null
                  ? l10n.errorGeneral
                  : all.isEmpty
                  ? l10n.mcpChatToolsEmpty
                  : available.isEmpty
                  ? l10n.agentMcpPickerAllAdded
                  : l10n.mcpChatNoMatches,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.appSecondaryText),
            ),
    );
    final rows = [
      for (final s in servers)
        ListTile(
          // Not offered until its address is entered in Settings (a backup
          // made without keys left it out, DATA-50 A).
          enabled: !s.needsAddress,
          leading: SizedBox(width: 32, child: Icon(mcpServerIcon(s.galleryId))),
          title: Text(s.title),
          subtitle: Text(
            s.needsAddress
                ? l10n.mcpSettingsStatusNeedsAddress
                : mcpHost(s.url),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => Navigator.of(context).pop(s.id),
        ),
    ];
    // Nothing to search with none to add: the field comes once there is one.
    final searchable = available.isNotEmpty;
    Widget list() =>
        servers.isEmpty ? Center(child: message) : ListView(children: rows);
    if (folded) {
      return CustomScrollView(
        primary: false,
        slivers: [
          if (searchable) SliverToBoxAdapter(child: search),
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
                AppPickerSheet.headerActionButton(
                  context: context,
                  titleStyle: AppPickerHeader.titleStyleOf(context),
                  icon: const Icon(AppIcons.add),
                  tooltip: l10n.mcpSettingsAdd,
                  onPressed: _create,
                ),
              ],
            ),
          ),
          if (searchable) SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _room,
            list,
            () => servers.isEmpty
                ? SliverToBoxAdapter(child: message)
                : SliverList.list(children: rows),
          ),
        ],
      ),
    );
  }
}
