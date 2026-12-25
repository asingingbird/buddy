import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../settings/widgets/settings_section.dart';
import 'agent_avatar.dart';
import 'agent_picker.dart';
import 'agents_controller.dart';

/// The Agent row of a tool's options dropdown: shows the picked agent and opens
/// the agent picker.
///
/// The bar's agent cell only says WHETHER an agent is on (its light); this is
/// where the user sees WHICH one and changes it.
class AgentOptionRow extends ConsumerWidget {
  const AgentOptionRow({
    super.key,
    required this.surface,
    required this.selectedId,
    required this.onSelected,
    required this.onPickerClosed,
    this.onImprove,
    this.onReset,
    this.options = const [],
  });

  final AgentSurface surface;
  final String? selectedId;
  final ValueChanged<String?> onSelected;

  /// Called once the agent picker is dismissed, whether or not anything was
  /// picked. The dropdown this row lives in uses it to make sure it is still
  /// open: the user came here from it and may go on to change other options,
  /// but a tap inside the picker sheet counts as an outside tap for the menu
  /// and can close it. Not called after [onImprove], which leaves.
  final VoidCallback onPickerClosed;

  /// The picker's "Improve from this chat" (see [showAgentPicker]); none
  /// when null.
  final VoidCallback? onImprove;

  /// "Reset to agent", a button at the row's end before the chevron, while
  /// the options differ from what the agent sets; none when null.
  final VoidCallback? onReset;

  /// Rows of the agent's card under the agent row, each after a divider:
  /// the options an agent brings with it (MCP servers, Skills; owner,
  /// 2026-11-14, r53).
  final List<Widget> options;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final agents = ref.watch(agentsForSurfaceProvider(surface));
    final selected = agentById(agents, selectedId);

    final tile = ListTile(
      dense: true,
      // 48 px at every density, so Reset to agent's 48 px target fits
      // and the row keeps its height when it comes and goes.
      minTileHeight: 48,
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      // The panel's 24 px icon column, as the switch rows': No agent's
      // icon in it, an agent's 28 px picture centred on it, 2 px past each
      // side, so the name starts in line with the switch labels (owner,
      // 2026-11-11, REG-247.9).
      leading: SizedBox(
        width: 24,
        height: 28,
        child: OverflowBox(
          maxWidth: 28,
          child: selected == null
              ? const Icon(AppIcons.agentNone, size: 20)
              : AgentAvatar(
                  avatar: selected.avatar,
                  name: selected.name,
                  fallback: AppIcons.agent,
                  size: 28,
                ),
        ),
      ),
      // A saved name too complex to display safely, up to that character
      // (owner, 2026-11-18, AGT-48 A).
      title: Text(
        selected == null ? l10n.agentNone : drawableName(selected.name),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onReset case final reset?)
            IconButton(
              icon: Icon(
                AppIcons.resetAgent,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              tooltip: l10n.agentResetToAgent,
              onPressed: reset,
            ),
          const Icon(AppIcons.chevron, size: 18),
        ],
      ),
      onTap: () async {
        // The dropdown is left open. The picker opens from the navigator's
        // context rather than this row's, because this row unmounts if the
        // menu closes while the sheet is up.
        final host = Navigator.of(context).context;
        final improve = onImprove;
        var improving = false;
        await showAgentPicker(
          host,
          surface: surface,
          selectedId: selectedId,
          onSelected: onSelected,
          onImprove: improve == null
              ? null
              : () {
                  improving = true;
                  improve();
                },
        );
        if (!improving) onPickerClosed();
      },
    );
    // The AGENTS card: the agent's row, then the options it brings.
    return StackedRowsCard(rows: [tile, ...options]);
  }
}
