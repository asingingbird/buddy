import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/more_actions_menu.dart';
import '../../ui/widgets/reader_focus.dart';
import '../../ui/widgets/tail_kept_text.dart';
import '../../ui/widgets/whole_words_text.dart';
import '../models/model_display_name.dart';
import 'agent_avatar.dart';
import 'agent_editor_screen.dart';
import 'agent_sharing.dart';
import 'agents_controller.dart';
import 'agents_search_row.dart';
import 'check_issue_text.dart';
import 'library_page.dart';
import 'name_with_mark.dart';
import 'workshop/workshop_tab.dart';

/// The model an agent's row names, here and in the agent picker: a Draw
/// agent's pin as History names it, a Chat agent's model or "Any model".
String agentRowModelLabel(
  AppLocalizations l10n,
  Agent agent,
  String? modelName,
) => agent.surface == AgentSurface.draw
    ? agentModelPinLabel(l10n, agent.surface, agent.modelRef, modelName)
    : modelName ?? l10n.agentModelAny;

/// Whether an agent row [width] wide holds its ⋮ beside its name with room
/// for about ten of the name's characters: its padding and gaps, drag
/// handle, avatar and the ⋮'s 48 px, and the name at the current text size.
/// Only very large text on a narrow phone (a 320 px one at ×2) puts the ⋮
/// under the text.
bool _menuFitsBeside(BuildContext context, double width) {
  final tiles = ListTileTheme.of(context);
  final gap = tiles.horizontalTitleGap ?? 16;
  final padding = tiles.contentPadding?.horizontal ?? 2 * AppSpacing.md;
  final fixed =
      padding +
      24 +
      AppSpacing.sm +
      AgentAvatar.defaultSize +
      2 * gap +
      kMinInteractiveDimension;
  final name = MediaQuery.textScalerOf(context).scale(16) * 5;
  return width >= fixed + name;
}

/// Settings › Agents (design §5.1): the agents, each opening the agent
/// editor. The skill library is Settings › Skills; the Workshop, where the
/// built-in helper builds agents, is a tool of its own.
///
/// One agent list for both surfaces: an agent's surface is a FIELD on it,
/// shown on its row, and the surface pickers already filter to their own.
class AgentsScreen extends ConsumerStatefulWidget {
  const AgentsScreen({super.key});

  /// Its place in Settings.
  static const route = '/settings/agents';

  @override
  ConsumerState<AgentsScreen> createState() => _AgentsScreenState();
}

class _AgentsScreenState extends ConsumerState<AgentsScreen> {
  /// The agent row a screen reader's focus goes to after a Move: the
  /// reorderable list rebuilds the moved row, which dropped the focus
  /// (XC-50 line 11).
  final _readerFocus = ReaderFocus();

  @override
  void dispose() {
    _readerFocus.dispose();
    super.dispose();
  }

  /// From scratch: the editor on a new agent.
  Future<void> _newAgent() => Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => const AgentEditorScreen()));

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LibraryPage(
      title: l10n.agentsTitle,
      newLabel: l10n.agentNew,
      onNew: _newAgent,
      // Describe it: the Workshop tool, on a new agent; Back returns here.
      onWorkshop: () => openWorkshop(context, const WorkshopRequest()),
      import: agentOrSkillImport(l10n),
      list: (query, search, room) => _AgentsList(
        query: query,
        search: search,
        room: room,
        readerFocus: _readerFocus,
      ),
    );
  }
}

class _AgentsList extends ConsumerWidget {
  const _AgentsList({
    required this.query,
    required this.search,
    required this.room,
    required this.readerFocus,
  });
  final String query;

  /// The page's search row, and the room the New button takes at its foot
  /// (see [AgentsSearchPage]).
  final Widget search;
  final double room;

  /// Where a screen reader's focus goes after a Move.
  final ReaderFocus readerFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final loaded = ref.watch(agentsProvider);
    // Until the library is read, and when it can't be, as the MCP servers
    // page shows it: never "No agents yet" (XC-61 line 11).
    if (!loaded.hasValue) {
      if (!loaded.hasError) {
        return const Center(child: CircularProgressIndicator());
      }
      return AgentsSearchPage(
        search: search,
        buttonRoom: room,
        message: Text(
          l10n.errorGeneral,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
      );
    }
    final all = loaded.asData?.value ?? const <Agent>[];
    // Every word typed, in the name or description (XC-73.6 A).
    final filter = ListSearch(query);
    final agents = [
      for (final a in all)
        if (filter.matches([a.name, a.description])) a,
    ];

    Future<void> edit(Agent? agent) => Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AgentEditorScreen(agent: agent)),
    );

    Future<void> confirmDelete(Agent agent) async {
      final ok = await confirmDestructive(
        context,
        title: l10n.agentDelete,
        body: l10n.agentDeleteConfirm(agent.name),
        actionLabel: l10n.agentDelete,
      );
      if (ok) {
        await ref.read(agentsProvider.notifier).delete(agent.id);
      }
    }

    Future<void> duplicate(Agent agent) async {
      try {
        await ref
            .read(agentsProvider.notifier)
            .duplicate(agent, l10n.agentCopyName);
      } on AgentLoadException catch (error) {
        if (!context.mounted) return;
        Report.errorFrom(
          ref,
          'agents',
          withTooComplexReason(l10n, l10n.agentDuplicateFailed, error.issues),
          error: error,
        );
      }
    }

    if (all.isEmpty || agents.isEmpty) {
      // An empty library says so; a search that matches no agent says "No
      // matches", as the Skills page does (owner, 2026-11-11, AGT-38.14).
      return AgentsSearchPage(
        search: search,
        buttonRoom: room,
        message: Text(
          all.isEmpty ? l10n.agentsEmpty : l10n.historyNoMatches,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
      );
    }
    final searching = query.trim().isNotEmpty;
    final cs = theme.colorScheme;
    Widget row(BuildContext context, int index) {
      final agent = agents[index];
      // A saved name too complex to display safely is drawn up to that
      // character (owner, 2026-11-18, AGT-48 A).
      final name = drawableName(agent.name);
      final model = ref.watch(modelDisplayNameProvider(agent.modelRef));
      final isDraw = agent.surface == AgentSurface.draw;
      // Duplicate, Share and Delete in the row's ⋮, each after the icon its
      // button had, so the name and description get the buttons' room;
      // Delete is red, as on the Skills and MCP servers pages (owner,
      // 2026-11-19, MENU-1 A and its note; three buttons from request 33
      // until then). Edit with AI is the agent editor's.
      final actions = MoreActionsMenu(
        tooltip: l10n.moreActionsNamed(name),
        actions: [
          MoreAction(
            label: l10n.actionDuplicate,
            icon: AppIcons.copy,
            onSelected: () => duplicate(agent),
          ),
          MoreAction(
            label: l10n.actionShare,
            icon: AppIcons.share,
            onSelected: () => shareAgent(context, ref, agent),
          ),
          MoreAction(
            label: l10n.actionDelete,
            icon: AppIcons.delete,
            destructive: true,
            onSelected: () => confirmDelete(agent),
          ),
        ],
      );
      final details = TailKeptText(
        lead: agent.description,
        tail: [
          // The pinned model by NAME — a raw ref is two opaque ids.
          agentRowModelLabel(l10n, agent, model),
          if (agent.skillIds.isNotEmpty)
            l10n.agentSkillCount(agent.skillIds.length),
        ].join(' · '),
        // Where the model and count would leave the description no room,
        // its first words keep the first line and the model is drawn
        // smaller (owner, 2026-11-18, REG-303.30 C).
        leadFirst: true,
      );
      return ReaderFocusTarget(
        key: ValueKey(agent.id),
        id: agent.id,
        focus: readerFocus,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Where the ⋮ would leave the name less than about ten
            // characters (a narrow phone at very large text), it goes below
            // the text.
            final below = !_menuFitsBeside(context, constraints.maxWidth);
            // A wrapped compact tile keeps a 72 px row, its text centred,
            // its highlight filling the row as an MCP server's does; its ⋮
            // stays a control of its own (owner, 2026-11-28, XC-72.1 A).
            return FilledMinRow(
              onTap: () => edit(agent),
              merge: false,
              tile: ListTile(
                // Handle on the leading edge, as in every other reorderable list:
                // the app's drag icon at the same size and tone. Hidden while
                // searching, since a filtered list cannot be reordered.
                leading: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 24,
                      child: searching
                          ? null
                          : ReorderableDragStartListener(
                              index: index,
                              child: Center(
                                widthFactor: 1,
                                child: Icon(
                                  AppIcons.dragHandle,
                                  size: 20,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.5,
                                  ),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AgentAvatar(
                      avatar: agent.avatar,
                      name: agent.name,
                      fallback: isDraw ? AppIcons.settingsDraw : AppIcons.agent,
                    ),
                  ],
                ),
                // The name wraps between words as a skill's does, and its
                // Chat or Draw mark follows its last word (owner,
                // 2026-11-30, AGT-59.4 A; one line cut with "…" until then).
                title: NameWithMark(
                  name: WholeWordsText(name),
                  mark: Icon(
                    isDraw ? AppIcons.settingsDraw : AppIcons.settingsChat,
                    size: 14,
                    color: context.appSecondaryText,
                  ),
                ),
                // A long description is cut to "…" so the model and skill count
                // after it always show.
                subtitle: below
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          details,
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: actions,
                          ),
                        ],
                      )
                    : details,
                trailing: below ? null : actions,
              ),
            );
          },
        ),
      );
    }

    // Once the new order is saved and the moved row rebuilt in its place, a
    // screen reader's focus goes to it; a row moved to an end the list
    // hasn't built yet is brought into view first.
    void reorder(BuildContext listContext, int oldIndex, int newIndex) {
      final ids = [for (final a in agents) a.id];
      final moved = ids.removeAt(oldIndex);
      ids.insert(newIndex, moved);
      unawaited(
        ref.read(agentsProvider.notifier).reorder(ids).then((_) {
          if (!listContext.mounted) return;
          readerFocus.request(
            moved,
            reveal: MediaQuery.accessibleNavigationOf(listContext),
            ifUnbuilt: () {
              if (!listContext.mounted) return;
              final position = Scrollable.maybeOf(listContext)?.position;
              if (position == null) return;
              if (newIndex == 0) position.jumpTo(position.minScrollExtent);
              if (newIndex == ids.length - 1) {
                position.jumpTo(position.maxScrollExtent);
              }
            },
          );
        }),
      );
    }

    return AgentsSearchPage(
      search: search,
      buttonRoom: room,
      list: (header, end) => CustomScrollView(
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          SliverSafeArea(
            top: false,
            bottom: false,
            sliver: SliverPadding(
              // Clears the New button, which floats over the last row.
              padding: EdgeInsets.only(bottom: end),
              // Reordering a filtered list would scramble the hidden rows, so
              // it is offered only unfiltered: while searching the rows are a
              // plain list, which gives a screen reader no Moves (a reorderable
              // list gives every row Move up, down, to the start and to the
              // end, handles or not). Each row stays a node of its own, as the
              // reorderable list makes it; the scroll view, the search row in
              // it and their place stay as they are.
              sliver: searching
                  ? SliverList.builder(
                      itemCount: agents.length,
                      itemBuilder: (context, index) => Semantics(
                        container: true,
                        child: row(context, index),
                      ),
                    )
                  // Inside the scroll view, for a moved row's way into view.
                  : Builder(
                      builder: (listContext) => SliverReorderableList(
                        itemCount: agents.length,
                        // The same lifted, rounded feedback as the other
                        // reorderable lists (Settings → Web access's search engines).
                        proxyDecorator: (child, index, animation) => MediaQuery(
                          // The overlay must retain the list's consumed side
                          // insets, not add the system bar a second time.
                          data: MediaQuery.of(listContext),
                          child: Material(
                            elevation: 4,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            child: child,
                          ),
                        ),
                        // `onReorderItem` (not `onReorder`) hands back a
                        // destination already adjusted for the removed row, so
                        // the list is rebuilt by a plain remove-then-insert.
                        onReorderItem: (oldIndex, newIndex) =>
                            reorder(listContext, oldIndex, newIndex),
                        itemBuilder: row,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
