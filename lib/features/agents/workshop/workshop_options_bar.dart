import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/repos/mcp_server_repo.dart';
import '../../../domain/entities/provider.dart' as ent;
import '../../../domain/llm/llm_enums.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/agents/agent_registry.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/capability_bar.dart';
import '../../../ui/widgets/config_panel_widgets.dart';
import '../../../ui/widgets/menu_back_entry.dart';
import '../../../ui/widgets/menu_keyboard_focus.dart';
import '../../../ui/widgets/options_dropdown_height.dart';
import '../../chat/chat_skills.dart';
import '../../chat/mcp_tool_widgets.dart';
import '../../models/model_display_name.dart';
import '../../settings/widgets/settings_section.dart';
import '../agent_avatar.dart';
import 'workshop_controller.dart';

/// The Workshop's model options, in the same top bar and panel as Chat's.
///
/// Context is always kept and the helper agent is fixed. Editable options use
/// the same panel controls as Chat; unsupported model knobs stay disabled.
class WorkshopOptionsBar extends ConsumerStatefulWidget {
  const WorkshopOptionsBar({
    super.key,
    required this.showReasoning,
    required this.onShowReasoningChanged,
    this.compact = false,
  });
  final bool showReasoning;
  final ValueChanged<bool> onShowReasoningChanged;

  /// Narrow: every option folds into one button, as Chat's do; the panel it
  /// opens is the same.
  final bool compact;

  @override
  ConsumerState<WorkshopOptionsBar> createState() => _WorkshopOptionsBarState();
}

class _WorkshopOptionsBarState extends ConsumerState<WorkshopOptionsBar> {
  final _menu = MenuController();
  final _menuBack = MenuBackEntry();
  final _keys = MenuKeyboardFocus('Workshop options');

  @override
  void dispose() {
    _menuBack.closed();
    _keys.dispose();
    super.dispose();
  }

  Offset _menuOffset = const Offset(0, 8);

  /// The dropdown's height cap ([optionsDropdownMaxHeight]), so on a phone on
  /// its side it opens under the bar and scrolls instead of covering it
  /// (owner, 2026-11-16, AGT-44.1 A).
  double? _menuMaxHeight;

  void _toggleMenu(BuildContext triggerContext, double width) {
    if (_menu.isOpen) {
      _menu.close();
      return;
    }
    final box = triggerContext.findRenderObject() as RenderBox;
    final left = box.localToGlobal(Offset.zero).dx;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final desiredLeft = (left + (box.size.width - width) / 2).clamp(
      AppSpacing.sm,
      screenWidth - AppSpacing.sm - width,
    );
    final maxHeight = optionsDropdownMaxHeight(context, box);
    setState(() {
      _menuOffset = Offset(desiredLeft - left, 8);
      _menuMaxHeight = maxHeight;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menu.open();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final s = ref.watch(workshopControllerProvider);
    final ctl = ref.read(workshopControllerProvider.notifier);
    final o = s.options;
    final model = ref.watch(modelForRefProvider(s.modelRef));
    final ent.ModelCapabilities? caps = model?.caps;
    final temp = caps?.acceptsTemperature ?? false;
    final effort = caps?.acceptsReasoningEffort ?? false;
    final tools = caps?.tools ?? false;
    final mcpServers = watchMcpServers(ref) ?? const <McpServerConfig>[];
    final skillLibrary = ref.watch(agentLibraryProvider).skills;
    final skillsAgent = ctl.skillsAgent;
    final reasoningLevels =
        caps?.availableReasoningEffortsForModel(model?.apiName ?? '') ??
        const <ReasoningEffort>[];
    final effectiveEffort = caps?.closestReasoningEffort(
      o.reasoningEffort,
      apiName: model?.apiName ?? '',
    );
    final cells = [
      CapCell(
        icon: AppIcons.agent,
        tooltip: l10n.workshopHelperAgent,
        status: const CapDot(true),
      ),
      // As in Chat: right after the agent, as their rows are in its card
      // (Skills, then MCP servers; owner, 2026-11-16), the skills on for
      // the helper and the servers on for it, also with none added yet
      // (owner, 2026-11-16).
      CapCell(
        icon: AppIcons.skill,
        tooltip: l10n.chatSkills,
        status: CapText('${s.skills.countIn(skillLibrary)}'),
        available: true,
      ),
      CapCell(
        icon: AppIcons.mcpServers,
        tooltip: tools ? l10n.mcpChatTools : l10n.mcpChatToolsUnsupported,
        status: tools
            ? CapText(
                '${watchMcpActiveServerIds(ref, o.mcpServerIds, mcpServers).length}',
              )
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: tools,
      ),
      CapCell(
        icon: AppIcons.reasoningEffort,
        tooltip: effort ? l10n.chatReasoningEffort : l10n.chatEffortUnsupported,
        status: effort
            ? CapText(reasoningEffortLabel(l10n, effectiveEffort))
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: effort,
      ),
      CapCell(
        icon: AppIcons.temperature,
        tooltip: temp ? l10n.chatTemperature : l10n.chatTemperatureUnsupported,
        status: temp
            ? CapText(o.temperature?.toStringAsFixed(1) ?? l10n.levelAuto)
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: temp,
      ),
      CapCell(
        icon: AppIcons.webSearch,
        tooltip: tools ? l10n.chatWebToggle : l10n.chatWebUnsupported,
        status: tools
            ? CapDot(o.webEnabled)
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: tools,
      ),
    ];

    final divider = Divider(
      height: 1,
      thickness: 1,
      color: cs.outlineVariant.withValues(alpha: 0.6),
    );

    final popupWidth = (MediaQuery.sizeOf(context).width - AppSpacing.sm * 2)
        .clamp(0.0, 320.0);
    return MenuAnchor(
      controller: _menu,
      alignmentOffset: _menuOffset,
      childFocusNode: _keys.trigger,
      onOpen: () {
        _menuBack.opened(context, _menu.close);
        _keys.opened();
      },
      onClose: () {
        _menuBack.closed();
        _keys.closed();
      },
      style: MenuStyle(
        alignment: Alignment.bottomLeft,
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: context.appHairline),
          ),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        maximumSize: WidgetStatePropertyAll(
          Size(double.infinity, _menuMaxHeight ?? double.infinity),
        ),
      ),
      menuChildren: _keys.scope([
        SizedBox(
          width: popupWidth,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsSectionLabel(label: l10n.agentsTitle),
                const SizedBox(height: AppSpacing.xs),
                StackedRowsCard(
                  rows: [
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                      // The helper's 28 px picture centred on the panel's
                      // 24 px icon column, as in Chat's agent row (owner,
                      // 2026-11-11, REG-247.9).
                      leading: const SizedBox(
                        width: 24,
                        height: 28,
                        child: OverflowBox(
                          maxWidth: 28,
                          child: AgentAvatar(
                            avatar: '',
                            name: '',
                            fallback: AppIcons.workshop,
                            size: 28,
                          ),
                        ),
                      ),
                      title: Text(
                        l10n.workshopHelperAgent,
                        style: theme.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        l10n.workshopFixedNote,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: context.appSecondaryText,
                        ),
                      ),
                      trailing: Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    // The helper's options, in its card under it, as in
                    // Chat (owner, 2026-11-14, r53): Skills, then MCP
                    // servers (owner, 2026-11-16), also with none added yet.
                    SkillsOptionRow(
                      config: SkillsSheetConfig(
                        choice: s.skills,
                        agent: skillsAgent,
                        instructions: ctl.helperInstructions,
                        modelName: model?.displayName,
                        contextWindow: caps?.contextWindow ?? 0,
                        hint: l10n.chatSkillsWorkshopHint,
                        onChanged: ctl.setSkill,
                        onReset: ctl.resetSkills,
                      ),
                      onSheetClosed: () {
                        if (mounted && !_menu.isOpen) _menu.open();
                      },
                      mark:
                          skillsAgent != null &&
                              agentSkillsInLibrary(
                                ref.watch(agentLibraryProvider),
                                skillsAgent,
                              ).isNotEmpty
                          ? const FromAgentMark()
                          : null,
                    ),
                    McpToolsOptionRow(
                      servers: mcpServers,
                      selected: o.mcpServerIds,
                      toolsOk: tools,
                      incognito: false,
                      onChanged: ctl.setMcpServer,
                      onSheetClosed: () {
                        if (mounted && !_menu.isOpen) _menu.open();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.chatReasoningEffort),
                const SizedBox(height: AppSpacing.xs),
                PanelDropdown<ReasoningEffort?>(
                  value: effectiveEffort,
                  options: [null, ...reasoningLevels],
                  label: (value) => reasoningEffortLabel(l10n, value),
                  enabled: effort,
                  disabledLabel: l10n.chatEffortUnsupported,
                  semanticLabel: l10n.chatReasoningEffort,
                  onSelected: ctl.setReasoningEffort,
                  width: popupWidth - AppSpacing.sm * 2,
                  groupId: _menu,
                  leadingIcon: AppIcons.reasoningEffort,
                ),
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.chatTemperature),
                const SizedBox(height: AppSpacing.xs),
                SettingsCard(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PanelTemperatureRow(
                          temperature: o.temperature,
                          enabled: temp,
                          onChanged: ctl.setTemperature,
                        ),
                        if (!temp) const PanelTemperatureNote(),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                SettingsSectionLabel(label: l10n.chatOptions),
                const SizedBox(height: AppSpacing.xs),
                SettingsCard(
                  child: Column(
                    children: [
                      PanelSwitchRow(
                        icon: AppIcons.showReasoning,
                        label: l10n.chatShowReasoning,
                        value: widget.showReasoning,
                        onChanged: widget.onShowReasoningChanged,
                      ),
                      divider,
                      PanelSwitchRow(
                        icon: AppIcons.webSearch,
                        label: l10n.chatWebToggle,
                        value: tools && o.webEnabled,
                        onChanged: tools ? ctl.setWebEnabled : null,
                        note: tools ? null : l10n.chatWebUnsupported,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ]),
      builder: (context, controller, _) {
        void toggle() {
          _keys.pressed();
          _toggleMenu(context, popupWidth);
        }

        return _keys.listen(
          button: widget.compact
              ? FoldedCapabilityButton(
                  icon: AppIcons.modelSettings,
                  tooltip: l10n.chatModelSettings,
                  focusNode: _keys.trigger,
                  onPressed: toggle,
                  expanded: controller.isOpen,
                )
              : CapabilityBar(
                  cells: cells,
                  cellWidth: 44,
                  focusNode: _keys.trigger,
                  onTap: toggle,
                  expanded: controller.isOpen,
                ),
        );
      },
    );
  }
}
