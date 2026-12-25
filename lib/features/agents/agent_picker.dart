import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/agent_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../models/model_display_name.dart';
import 'agent_editor_screen.dart';
import 'agents_controller.dart';
import 'agents_screen.dart';

/// Picks the agent for one surface.
///
/// "No agent" is a first-class row, not an absent state: it is what every
/// conversation used before agents existed, and the only way back to it.
///
/// [onImprove], when given, puts "Improve from this chat" in the header for
/// the selected agent (Chat, with a conversation to improve it from); the
/// sheet closes before it runs.
Future<void> showAgentPicker(
  BuildContext context, {
  required AgentSurface surface,
  required String? selectedId,
  required ValueChanged<String?> onSelected,
  VoidCallback? onImprove,
}) => showAppPickerSheet<void>(
  context: context,
  builder: (context) => _AgentPicker(
    surface: surface,
    selectedId: selectedId,
    onSelected: onSelected,
    onImprove: onImprove,
  ),
);

class _AgentPicker extends ConsumerWidget {
  const _AgentPicker({
    required this.surface,
    required this.selectedId,
    required this.onSelected,
    required this.onImprove,
  });

  final AgentSurface surface;
  final String? selectedId;
  final ValueChanged<String?> onSelected;
  final VoidCallback? onImprove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final agents = ref.watch(agentsForSurfaceProvider(surface));
    final loaded = ref.watch(agentsProvider);

    final titleStyle = AppPickerHeader.titleStyleOf(context);

    void pick(String? id) {
      Navigator.of(context).pop();
      onSelected(id);
    }

    // The sheet closes BEFORE the editor opens, so the navigator must be
    // captured now — this context is gone once the pop lands.
    Future<void> create() async {
      final navigator = Navigator.of(context);
      navigator.pop();
      final created = await navigator.push<Agent>(
        MaterialPageRoute(
          builder: (_) => AgentEditorScreen(initialSurface: surface),
        ),
      );
      // Selecting what was just written is the point of adding it from here.
      // Only on this surface: the user may have switched the editor to the
      // other one, and that agent could not act here.
      if (created != null && created.surface == surface) {
        onSelected(created.id);
      }
    }

    // Settings › Agents, its page in Settings, so it opens over the bar as
    // there and a Workshop it opens can return to it.
    void manage() {
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      router.push(AgentsScreen.route);
    }

    // A FIXED header over the rows, so only the rows scroll.
    return Column(
      children: [
        AppPickerHeader(
          title: l10n.agentChoose,
          actions: [
            if (onImprove case final improve?)
              AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: titleStyle,
                icon: const Icon(AppIcons.workshop),
                tooltip: l10n.agentImprove,
                onPressed: () {
                  Navigator.of(context).pop();
                  improve();
                },
              ),
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: titleStyle,
              icon: const Icon(AppIcons.add),
              tooltip: l10n.agentNew,
              onPressed: create,
            ),
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: titleStyle,
              icon: const Icon(AppIcons.settingsAgents),
              tooltip: l10n.agentsTitle,
              onPressed: manage,
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            children: [
              _row(
                context,
                icon: AppIcons.agentNone,
                title: l10n.agentNone,
                subtitle: null,
                selected: selectedId == null,
                onTap: () => pick(null),
              ),
              for (final agent in agents)
                _row(
                  context,
                  icon: AppIcons.agent,
                  title: agent.name,
                  // The pinned model by NAME — a raw ref is two opaque ids.
                  subtitle: agentRowModelLabel(
                    l10n,
                    agent,
                    ref.watch(modelDisplayNameProvider(agent.modelRef)),
                  ),
                  selected: agent.id == selectedId,
                  onTap: () => pick(agent.id),
                ),
              if (agents.isEmpty)
                // At the rows' 16 px edge, with the title and the No agent
                // row's icon (owner, 2026-11-11, AGT-38.11).
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: loaded.isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : Text(
                          loaded.hasError
                              ? l10n.errorGeneral
                              : l10n.agentsEmpty,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: context.appSecondaryText,
                          ),
                        ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// A row shaped like the model picker's: glyph leading, name and detail
  /// left-aligned, the chosen row marked by its primary glyph and tick.
  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String? subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Semantics(
      selected: selected,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        minVerticalPadding: AppSpacing.xs,
        leading: Icon(icon, color: selected ? cs.primary : null),
        // The tick alone marks the choice, as in the model and voice pickers
        // and Call's Language and Level tabs (REG-232, XC-41.13, XC-41.19,
        // XC-45.4): the name and the model line keep the rows' colours, where
        // `selected` alone would draw them in the primary blue. `selected`
        // still tells screen readers.
        title: DefaultTextStyle.merge(
          style: TextStyle(
            color: theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface,
          ),
          child: Text(title),
        ),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color:
                      theme.listTileTheme.subtitleTextStyle?.color ??
                      cs.onSurfaceVariant,
                ),
              ),
        trailing: selected
            ? Icon(AppIcons.statusCheck, color: cs.primary)
            : null,
        selected: selected,
        onTap: onTap,
      ),
    );
  }
}
