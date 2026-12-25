import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/list_search.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_registry.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/more_actions_menu.dart';
import '../../ui/widgets/tail_kept_text.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'agent_avatar.dart';
import 'agent_sharing.dart';
import 'agents_search_row.dart';
import 'library_page.dart';
import 'skill_editor_screen.dart';
import 'workshop/workshop_tab.dart';

/// Settings › Skills (design §5.1): the skill library. Browse, create, edit,
/// share and delete skills, and see how many agents have each.
class SkillsScreen extends StatelessWidget {
  const SkillsScreen({super.key});

  /// Its place in Settings, which every link to the library opens.
  static const route = '/settings/skills';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LibraryPage(
      title: l10n.agentsTabSkills,
      newLabel: l10n.skillNew,
      onNew: () => Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const SkillEditorScreen()),
      ),
      // The Workshop's helper writes skills too; Back returns here.
      onWorkshop: () => openWorkshop(context, const WorkshopRequest()),
      import: agentOrSkillImport(l10n),
      list: (query, search, room) =>
          _SkillsList(query: query, search: search, room: room),
    );
  }
}

class _SkillsList extends ConsumerWidget {
  const _SkillsList({
    required this.query,
    required this.search,
    required this.room,
  });
  final String query;

  /// The page's search row, and the room the New button takes at its foot
  /// (see [AgentsSearchPage]).
  final Widget search;
  final double room;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final loaded = ref.watch(agentRegistryProvider);
    // As the Agents page (XC-61 line 11).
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
          style: TextStyle(color: context.appSecondaryText),
        ),
      );
    }
    final lib = ref.watch(agentLibraryProvider);
    // Every word typed, in the name or description (XC-73.6 A).
    final filter = ListSearch(query);
    final skills = [
      for (final s in lib.skills)
        if (filter.matches([s.name, s.description])) s,
    ];

    Future<void> confirmDelete(Skill skill) async {
      final users = lib.agentsUsing(skill.id);
      final ok = await confirmDestructive(
        context,
        title: l10n.skillDelete,
        body: users.isEmpty
            ? l10n.skillDeleteConfirmUnused(skill.name)
            : l10n.skillDeleteConfirm(
                skill.name,
                users.map((a) => a.name).join(l10n.listSeparator),
              ),
        actionLabel: l10n.skillDelete,
      );
      if (ok) {
        ref.read(agentRegistryProvider.notifier).removeSkill(skill.id);
      }
    }

    if (skills.isEmpty) {
      // As the Agents page (AGT-38.14).
      return AgentsSearchPage(
        search: search,
        buttonRoom: room,
        message: Text(
          lib.skills.isEmpty ? l10n.skillsEmpty : l10n.historyNoMatches,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.appSecondaryText),
        ),
      );
    }
    return AgentsSearchPage(
      search: search,
      buttonRoom: room,
      list: (header, end) => ListView(
        padding: EdgeInsets.only(bottom: end),
        children: [
          ?header,
          for (final s in skills)
            SafeArea(
              top: false,
              bottom: false,
              // Its highlight fills the 72 px row, as an agent's and an MCP
              // server's (owner, 2026-11-28, XC-72.1 A).
              child: FilledMinRow(
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => SkillEditorScreen(skill: s),
                  ),
                ),
                merge: false,
                tile: ListTile(
                  leading: AgentAvatar(
                    avatar: s.avatar,
                    name: s.name,
                    fallback: AppIcons.skill,
                  ),
                  // A word too wide for the row is drawn smaller, never split
                  // (DESIGN.md §7); a saved name too complex to display
                  // safely, up to that character (owner, 2026-11-18, AGT-48
                  // A).
                  title: WholeWordsText(drawableName(s.name)),
                  subtitle: TailKeptText(
                    lead: s.description,
                    tail: l10n.skillUsedBy(lib.agentsUsing(s.id).length),
                  ),
                  // Share and a red Delete in the row's ⋮, as an agent's
                  // (owner, 2026-11-19, MENU-1 A).
                  trailing: MoreActionsMenu(
                    tooltip: l10n.moreActionsNamed(drawableName(s.name)),
                    actions: [
                      MoreAction(
                        label: l10n.actionShare,
                        icon: AppIcons.share,
                        onSelected: () => shareSkill(context, ref, s),
                      ),
                      MoreAction(
                        label: l10n.actionDelete,
                        icon: AppIcons.delete,
                        destructive: true,
                        onSelected: () => confirmDelete(s),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
