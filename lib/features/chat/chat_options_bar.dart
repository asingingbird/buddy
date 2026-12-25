import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_registry.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/capability_bar.dart';
import '../../ui/widgets/config_panel_widgets.dart';
import '../../ui/widgets/menu_back_entry.dart';
import '../../ui/widgets/menu_keyboard_focus.dart';
import '../../ui/widgets/options_dropdown_height.dart';
import '../../ui/widgets/tool_app_bar_title.dart';
import '../agents/agent_bar_button.dart';
import '../agents/agent_chat_extras.dart';
import '../agents/agent_picker.dart';
import '../agents/agents_controller.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../settings/widgets/settings_section.dart';
import 'chat_options.dart';
import 'chat_skills.dart';
import 'mcp_tool_widgets.dart';

/// The top bar's model row: the model a conversation talks to, and the
/// picker of chat models a tap opens. Chat's, and Call's Free talk's (owner,
/// 2026-11-24).
class ChatModelBar extends ConsumerWidget {
  const ChatModelBar({
    super.key,
    required this.modelRef,
    required this.onSelected,
    this.pickerInAppTheme = false,
    this.picksDefault = true,
  });

  /// The chosen `providerId/modelId`; null picks a default, as below, unless
  /// [picksDefault] is false.
  final String? modelRef;
  final ValueChanged<String> onSelected;

  /// Whether a default is picked while [modelRef] is null, shown and saved
  /// through [onSelected], as Chat's row does: its chat keeps the model it
  /// shows. Free talk's row picks none: Free talk talks only with a model
  /// the user chose for it (owner, 2026-11-26), so with none its row reads
  /// Select model and saves nothing.
  final bool picksDefault;

  /// Whether the picker opens in the app's theme, from the navigator's
  /// context, rather than in the theme this bar is drawn in: Free talk's bar
  /// is drawn in Call's dark colours, and the sheets it opens follow the
  /// app's appearance, as its agent, Skills and MCP servers rows' do (owner,
  /// 2026-11-25, CALL-53.3 A).
  final bool pickerInAppTheme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final providers = ref.watch(providersControllerProvider);

    return providers.maybeWhen(
      orElse: () => Text(l10n.appTitle),
      data: (data) {
        // Only a chat model can run a chat: an image or speech model must
        // never become the default just for being recent or listed first.
        final chatModels = data.models.where(isChatModel).toList();
        if (chatModels.isEmpty) return Text(l10n.appTitle);

        // Auto-select a default when none chosen: the most-recently-used
        // chat model if any, otherwise the first.
        String? current = modelRef;
        if (current == null && picksDefault) {
          final defaultModel =
              data
                  .recentlyUsedModels(limit: 20)
                  .where(isChatModel)
                  .firstOrNull ??
              chatModels.first;
          final picked = '${defaultModel.providerId}/${defaultModel.id}';
          current = picked;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => onSelected(picked),
          );
        }

        final currentModel = data.models
            .where((m) => '${m.providerId}/${m.id}' == current)
            .firstOrNull;
        final label = currentModel?.displayName ?? l10n.modelSelect;

        return ScrollableModelBar(
          label: label,
          whole: currentModel == null,
          // With none chosen, the picker marks none.
          onTap: () => _showModelPicker(context, current ?? ''),
        );
      },
    );
  }

  void _showModelPicker(BuildContext context, String current) {
    showAppPickerSheet<void>(
      context: pickerInAppTheme ? Navigator.of(context).context : context,
      builder: (context) => ModelPickerSheet(
        currentRef: current,
        // Chat only lists chat models — never image/voice/on-device models.
        modelFilter: isChatModel,
        onSelected: onSelected,
      ),
    );
  }
}

/// The top bar's option row and the dropdown it opens: agent, skills, MCP
/// servers, keep context, reasoning, show reasoning, temperature and web
/// access, for the model [options] name. Chat's, and Call's Free talk's,
/// which the same bar edits (owner, 2026-11-24): each passes its options and
/// what changes them.
class ChatOptionsBar extends ConsumerStatefulWidget {
  const ChatOptionsBar({
    super.key,
    required this.options,
    required this.activeAgent,
    required this.agentOverridden,
    required this.onAgent,
    required this.onSkill,
    required this.onResetSkills,
    required this.onMcpServer,
    required this.onKeepContext,
    required this.onReasoningEffort,
    required this.onTemperature,
    required this.onWebEnabled,
    this.onShowReasoning,
    this.onResetToAgent,
    this.onImprove,
    this.compact = false,
    this.focusName = 'Chat options',
    this.skillsHint,
  });

  final ChatOptions options;

  /// The agent steering the conversation, as the UI should show it.
  final Agent? activeAgent;

  /// Whether the user changed an option [activeAgent] sets, so the agent row
  /// offers Reset to agent ([onResetToAgent]).
  final bool agentOverridden;
  final ValueChanged<String?> onAgent;
  final void Function(String skillId, bool on) onSkill;
  final VoidCallback onResetSkills;
  final void Function(String serverId, bool on) onMcpServer;
  final ValueChanged<bool> onKeepContext;
  final ValueChanged<ReasoningEffort?> onReasoningEffort;
  final ValueChanged<double?> onTemperature;
  final ValueChanged<bool> onWebEnabled;

  /// Null: no Show reasoning option (Call shows no reasoning).
  final ValueChanged<bool>? onShowReasoning;
  final VoidCallback? onResetToAgent;

  /// The agent picker's "Improve from this chat"; null where it can't.
  final VoidCallback? onImprove;
  final bool compact;

  /// Names the dropdown's focus nodes in debug output (`MenuKeyboardFocus`);
  /// never shown to the user.
  final String focusName;

  /// What the Skills sheet says a change there affects; null for Chat's
  /// ("changes only this chat"). Free talk's options are one set for every
  /// Free talk call, so it says its own (owner, 2026-11-25, CHAT-54.2 A).
  final String? skillsHint;

  @override
  ConsumerState<ChatOptionsBar> createState() => _ChatOptionsBarState();
}

class _ChatOptionsBarState extends ConsumerState<ChatOptionsBar> {
  final MenuController _menuController = MenuController();
  final _menuBack = MenuBackEntry();
  late final _keys = MenuKeyboardFocus(widget.focusName);

  @override
  void dispose() {
    _menuBack.closed();
    _keys.dispose();
    super.dispose();
  }

  /// Opens the config popover centered horizontally in the chat panel (the
  /// Scaffold body area, which on desktop excludes the nav rail). Computes the
  /// offset from the trigger's global center to the panel's center.
  void _toggleMenu(BuildContext triggerContext, double popupWidth) {
    if (_menuController.isOpen) {
      _menuController.close();
      return;
    }
    final box = triggerContext.findRenderObject() as RenderBox?;
    final panel = Scaffold.maybeOf(triggerContext)?.context;
    final panelBox = panel?.findRenderObject() as RenderBox?;
    double dx = 0;
    if (box != null && box.hasSize && panelBox != null && panelBox.hasSize) {
      // MenuAnchor anchors the menu's left edge at the trigger's left edge
      // (+offset). Shift so the popup's left lands at the panel's centered slot.
      final triggerLeft = box.localToGlobal(Offset.zero).dx;
      final panelLeft = panelBox.localToGlobal(Offset.zero).dx;
      // On the visible page: beside the rail a side bar the page keeps clear
      // of is not its overlay's (owner, 2026-11-15, CHAT-37.1 A).
      final page = MediaQuery.paddingOf(panel!);
      final overlay = MediaQuery.paddingOf(Overlay.of(panel).context);
      final barLeft = page.left - overlay.left;
      final visible =
          panelBox.size.width - barLeft - (page.right - overlay.right);
      final desiredLeft = panelLeft + barLeft + (visible - popupWidth) / 2;
      dx = desiredLeft - triggerLeft;
    }
    // The height cap ([optionsDropdownMaxHeight]): on a phone on its side it
    // opens under the bar and scrolls instead of covering it, as the
    // Workshop's (owner, 2026-11-16, AGT-44.1 A for Chat).
    final maxHeight = box != null && box.hasSize
        ? optionsDropdownMaxHeight(context, box)
        : null;
    // Rebuild the MenuAnchor with the new offset FIRST, then open — open()
    // alone won't pick up a changed alignmentOffset.
    setState(() {
      _menuOffset = Offset(dx, 8);
      _menuMaxHeight = maxHeight;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menuController.open();
    });
  }

  Offset _menuOffset = const Offset(0, 8);
  double? _menuMaxHeight;

  /// Keeps the options dropdown open after the agent picker, which is opened
  /// from inside it. The user may go on to change another option; a tap in
  /// the picker sheet can close the menu, so it is reopened where it was.
  void _reopenMenu() {
    if (mounted && !_menuController.isOpen) _menuController.open();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = widget.options;
    final activeAgent = widget.activeAgent;
    final showReasoning = widget.onShowReasoning;
    final mcpServers = watchMcpServers(ref) ?? const <McpServerConfig>[];
    final skillLibrary = ref.watch(agentLibraryProvider).skills;

    final modelRef = state.modelRef;
    ent.ModelCapabilities? caps;
    String? modelApiName;
    String? modelName;
    if (modelRef != null) {
      final slash = modelRef.indexOf('/');
      if (slash >= 0) {
        final modelId = modelRef.substring(slash + 1);
        final data = ref.watch(providersControllerProvider).asData?.value;
        final model = data?.models.where((m) => m.id == modelId).firstOrNull;
        caps = model?.caps;
        modelApiName = model?.apiName;
        modelName = model?.displayName;
      }
    }

    final reasoningLevels =
        caps?.availableReasoningEffortsForModel(modelApiName ?? '') ??
        const <ReasoningEffort>[];
    final effectiveEffort = caps?.closestReasoningEffort(
      state.reasoningEffort,
      apiName: modelApiName ?? '',
    );

    final agentName = agentById(
      ref.watch(agentsForSurfaceProvider(AgentSurface.chat)),
      state.agentId,
    )?.name;
    // Agent first: a green light means a persona is steering the turn.
    final agentCell = CapCell(
      icon: AppIcons.agent,
      tooltip: agentName ?? l10n.agentNone,
      status: CapDot(agentName != null),
      available: true,
    );

    // The picker's "Improve from this chat", where the conversation offers
    // it. The dropdown closes first; the Workshop opens over Chat.
    final onImprove = widget.onImprove;
    final VoidCallback? improve = onImprove == null
        ? null
        : () {
            _menuController.close();
            onImprove();
          };
    // No model capabilities yet (none selected, or still loading): the other
    // options have nothing to act on, but the agent does, so it stays — and
    // tapping it goes straight to the agent picker.
    void pickAgent() => showAgentPicker(
      context,
      surface: AgentSurface.chat,
      selectedId: state.agentId,
      onSelected: widget.onAgent,
      onImprove: improve,
    );
    if (caps == null) {
      // Narrow: folded into the one settings button, as with a model and as
      // in Draw, so the bar does not change shape when a model loads. Named
      // for what a tap opens, the agent picker (REG-247.37).
      if (widget.compact) {
        return FoldedCapabilityButton(
          icon: AppIcons.modelSettings,
          tooltip: l10n.agentChoose,
          onPressed: pickAgent,
        );
      }
      return CapabilityBar(
        cells: [agentCell],
        cellWidth: 44,
        onTap: pickAgent,
        label: agentName ?? l10n.agentNone,
        hint: l10n.agentChoose,
      );
    }

    // Config bar: only editable settings live here. Read-only capabilities
    // (vision/documents/tools) are shown in the Providers → model list instead.
    final cells = [
      agentCell,
      // Right after the agent, as their rows are in its card (Skills, then
      // MCP servers; owner, 2026-11-16): how many skills are on (skills are
      // text, so every model takes them) and the count of MCP servers on
      // for this chat (MCP_PLAN §6.2). Both show with none added yet, as
      // the agent does, so the user finds them (owner, 2026-11-16).
      CapCell(
        icon: AppIcons.skill,
        tooltip: l10n.chatSkills,
        status: CapText('${state.skills.countIn(skillLibrary)}'),
        available: true,
      ),
      CapCell(
        icon: AppIcons.mcpServers,
        tooltip: caps.tools ? l10n.mcpChatTools : l10n.mcpChatToolsUnsupported,
        status: caps.tools
            ? CapText(
                '${watchMcpActiveServerIds(ref, state.mcpServerIds, mcpServers).length}',
              )
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: caps.tools,
      ),
      CapCell(
        icon: AppIcons.keepContext,
        tooltip: l10n.chatKeepContext,
        status: CapDot(state.keepContext),
        available: true,
      ),
      CapCell(
        icon: AppIcons.reasoningEffort,
        tooltip: caps.acceptsReasoningEffort
            ? l10n.chatReasoningEffort
            : l10n.chatEffortUnsupported,
        status: caps.acceptsReasoningEffort
            // Resolved from the enum, so this reads the same as the picker one
            // tap away (which is already localized) — `.name` is the wire value.
            ? CapText(reasoningEffortLabel(l10n, effectiveEffort))
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: caps.acceptsReasoningEffort,
      ),
      if (showReasoning != null)
        CapCell(
          icon: AppIcons.showReasoning,
          tooltip: caps.reasoningOutput
              ? l10n.chatShowReasoning
              : l10n.chatNoReasoningSupport,
          status: caps.reasoningOutput
              ? CapDot(state.showReasoning)
              : CapText(l10n.chatCapNotAvailable, muted: true),
          available: caps.reasoningOutput,
        ),
      CapCell(
        icon: AppIcons.temperature,
        tooltip: caps.acceptsTemperature
            ? l10n.chatTemperature
            : l10n.chatTemperatureUnsupported,
        status: caps.acceptsTemperature
            ? CapText(state.temperature?.toStringAsFixed(1) ?? l10n.levelAuto)
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: caps.acceptsTemperature,
      ),
      CapCell(
        icon: AppIcons.webSearch,
        tooltip: caps.tools ? l10n.chatWebToggle : l10n.chatWebUnsupported,
        status: caps.tools
            ? CapDot(state.webEnabled)
            : CapText(l10n.chatCapNotAvailable, muted: true),
        available: caps.tools,
      ),
    ];

    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final popupWidth = (MediaQuery.sizeOf(context).width - AppSpacing.sm * 2)
        .clamp(0.0, 320.0);

    return MenuAnchor(
      controller: _menuController,
      alignmentOffset: _menuOffset,
      childFocusNode: _keys.trigger,
      onOpen: () {
        _menuBack.opened(context, _menuController.close);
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
                AgentOptionRow(
                  surface: AgentSurface.chat,
                  selectedId: state.agentId,
                  onSelected: widget.onAgent,
                  onPickerClosed: _reopenMenu,
                  onImprove: improve,
                  onReset: widget.agentOverridden
                      ? widget.onResetToAgent
                      : null,
                  // The options an agent brings, in its card under it
                  // (owner, 2026-11-14, r53): Skills, then MCP servers
                  // (owner, 2026-11-16), also with none added yet.
                  options: [
                    SkillsOptionRow(
                      config: SkillsSheetConfig(
                        choice: state.skills,
                        agent: activeAgent,
                        instructions: activeAgent?.instruction ?? '',
                        modelName: modelName,
                        contextWindow: caps.contextWindow,
                        incognito: state.incognito,
                        hint: widget.skillsHint ?? l10n.chatSkillsHint,
                        onChanged: widget.onSkill,
                        onReset: widget.onResetSkills,
                      ),
                      onSheetClosed: _reopenMenu,
                      mark:
                          activeAgent != null &&
                              agentSkillsInLibrary(
                                ref.watch(agentLibraryProvider),
                                activeAgent,
                              ).isNotEmpty
                          ? const FromAgentMark()
                          : null,
                    ),
                    McpToolsOptionRow(
                      servers: mcpServers,
                      selected: state.mcpServerIds,
                      toolsOk: caps.tools,
                      incognito: state.incognito,
                      onChanged: widget.onMcpServer,
                      onSheetClosed: _reopenMenu,
                      mark: state.agentApplied.contains(AgentOption.tools)
                          ? const FromAgentMark()
                          : null,
                    ),
                  ],
                ),
                AgentChatExtras(agent: activeAgent, caps: caps),
                const SizedBox(height: AppSpacing.sm),
                // Both controls are always shown; each is disabled (greyed)
                // when the selected model doesn't support it (auto-detected).
                SettingsSectionLabel(label: l10n.chatReasoningEffort),
                const SizedBox(height: AppSpacing.xs),
                PanelDropdown<ReasoningEffort?>(
                  value: effectiveEffort,
                  options: [null, ...reasoningLevels],
                  label: (value) => reasoningEffortLabel(l10n, value),
                  enabled: caps.acceptsReasoningEffort,
                  disabledLabel: l10n.chatEffortUnsupported,
                  semanticLabel: l10n.chatReasoningEffort,
                  onSelected: widget.onReasoningEffort,
                  width: popupWidth - AppSpacing.sm * 2,
                  groupId: _menuController,
                  leadingIcon: AppIcons.reasoningEffort,
                  // The agent's value, while applied, as Web access has it
                  // (owner, 2026-11-28, CHAT-57.6 A).
                  mark: state.agentApplied.contains(AgentOption.reasoningEffort)
                      ? const FromAgentMark()
                      : null,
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
                          temperature: state.temperature,
                          enabled: caps.acceptsTemperature,
                          onChanged: widget.onTemperature,
                          mark:
                              state.agentApplied.contains(
                                AgentOption.temperature,
                              )
                              ? const FromAgentMark()
                              : null,
                        ),
                        // Why it is greyed, as the Workshop's panel says it
                        // (owner, 2026-11-25, XC-70.3 A).
                        if (!caps.acceptsTemperature)
                          const PanelTemperatureNote(),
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
                        icon: AppIcons.keepContext,
                        label: l10n.chatKeepContext,
                        value: state.keepContext,
                        onChanged: widget.onKeepContext,
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.6),
                      ),
                      PanelSwitchRow(
                        icon: AppIcons.webSearch,
                        label: l10n.chatWebToggle,
                        tooltip: caps.tools
                            ? l10n.chatWebToggle
                            : l10n.chatWebUnsupported,
                        mark: state.agentApplied.contains(AgentOption.web)
                            ? const FromAgentMark()
                            : null,
                        value: caps.tools && state.webEnabled,
                        onChanged: caps.tools ? widget.onWebEnabled : null,
                      ),
                      if (showReasoning != null) ...[
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.6),
                        ),
                        PanelSwitchRow(
                          icon: AppIcons.showReasoning,
                          label: l10n.chatShowReasoning,
                          value: caps.reasoningOutput && state.showReasoning,
                          onChanged: caps.reasoningOutput
                              ? showReasoning
                              : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ]),
      builder: (context, controller, child) {
        void toggle() {
          _keys.pressed();
          _toggleMenu(context, popupWidth);
        }

        if (widget.compact) {
          // Narrow: every option, the agent included, folds into one
          // button; the dropdown it opens shows the agent.
          return _keys.listen(
            button: FoldedCapabilityButton(
              icon: AppIcons.modelSettings,
              tooltip: l10n.chatModelSettings,
              focusNode: _keys.trigger,
              onPressed: toggle,
              expanded: controller.isOpen,
            ),
          );
        }
        return _keys.listen(
          button: CapabilityBar(
            cells: cells,
            cellWidth: 44, // Slightly wider for text
            focusNode: _keys.trigger,
            onTap: toggle,
            expanded: controller.isOpen,
          ),
        );
      },
    );
  }
}
