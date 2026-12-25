import 'dart:async';
import 'dart:convert';

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/nav_registry.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_checker.dart';
import '../../services/agents/agent_composer.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/agents/agent_registry.dart';
import '../../services/agents/agent_schema.dart';
import '../../services/mcp/mcp_providers.dart';
import '../../services/mcp/mcp_server_status.dart';
import '../../services/mcp/mcp_tool_source.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_switch.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/named_slider.dart';
import '../../ui/widgets/one_line_paste.dart';
import '../../ui/widgets/scroll_column.dart';
import '../../ui/widgets/tail_kept_text.dart';
import '../../ui/widgets/top_bar.dart';
import '../chat/chat_controller.dart';
import '../chat/mcp_chat_tools.dart';
import '../draw/draw_controller.dart';
import '../models/model_display_name.dart';
import '../models/model_picker_sheet.dart';
import '../providers/providers_controller.dart';
import '../settings/mcp/mcp_widgets.dart' show mcpNeedsKeyNotice, mcpServerIcon;
import '../settings/widgets/settings_section.dart';
import 'agent_avatar.dart';
import 'agent_diff.dart';
import 'agent_history_screen.dart';
import 'agents_controller.dart';
import 'check_issue_text.dart';
import 'draw_agent_settings_editor.dart';
import 'editor_back.dart';
import 'mcp_server_picker.dart';
import 'skill_editor_screen.dart';
import 'skill_picker.dart';
import 'workshop/workshop_controller.dart' show workshopAppliesSettled;
import 'workshop/workshop_screen.dart';

/// The manual agent editor (design §5.2): one page in the five parts —
/// identity, instructions, model, settings, skills — then its MCP servers,
/// with the size it sends, its history, and Test this agent, which opens a
/// new chat (or Draw) with it selected.
///
/// Draw agents use model-aware image defaults and the same live Markdown skills;
/// Chat controls and tool grants never apply to image generation.
class AgentEditorScreen extends ConsumerStatefulWidget {
  const AgentEditorScreen({
    super.key,
    this.agent,
    this.initialSurface,
    this.draft,
    this.newSkills = const [],
  });

  /// The agent being edited, or null to create one.
  final Agent? agent;

  /// The surface a NEW agent starts on. Creating one from a surface's picker
  /// should not make the user re-state where they already are. Ignored when
  /// editing: an existing agent keeps its own surface.
  final AgentSurface? initialSurface;

  /// Unsaved values to start from (the Workshop's "Open in editor"). Saving
  /// still writes [agent] when it is set.
  final Agent? draft;

  /// Proposed skills linked by [draft], not yet in the library. They can be
  /// removed here; Save creates the selected skills and agent together.
  final List<Skill> newSkills;

  @override
  ConsumerState<AgentEditorScreen> createState() => _AgentEditorScreenState();
}

/// One setting's three states (design §5.2).
enum _Tri { leave, modelDefault, value }

class _AgentEditorScreenState extends ConsumerState<AgentEditorScreen>
    with MeasuredTopBarTitle {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _instruction;

  /// Whether the name or description holds a character too complex to
  /// display safely (saved before round 80, or restored from a backup): the
  /// field gives way to a notice and Replace, and Save waits for a
  /// replacement, as a skill's description does (owner, 2026-11-18, AGT-48
  /// A).
  late bool _unsafeName;
  late bool _unsafeDescription;
  late AgentSurface _surface;
  late String _avatar;
  String? _modelRef;
  late List<String> _skillIds;
  late final Map<String, Skill> _newSkills;

  late _Tri _tempState;
  double _temp = 0.7;
  late _Tri _effortState;
  ReasoningEffort _effort = ReasoningEffort.medium;

  /// Tool id → on/off; absent = leave as is.
  late Map<String, bool> _tools;
  late Map<String, Object?> _drawSettings;

  /// What the editor started from, to tell whether anything changed.
  late Agent _initial;
  Agent? _existing;
  late String _id;
  bool _externalSaved = false;

  /// Set once the user tries to save with a blank name, so the field does not
  /// scold them for emptiness they have not finished filling.
  bool _showNameError = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final agent = widget.draft ?? widget.agent;
    _existing = widget.agent;
    _id = agent?.id ?? ref.read(agentLoaderProvider).newId('ag');
    _surface = agent?.surface ?? widget.initialSurface ?? AgentSurface.chat;
    _name = TextEditingController(text: agent?.name ?? '');
    _description = TextEditingController(text: agent?.description ?? '');
    _instruction = TextEditingController(text: agent?.instruction ?? '');
    _avatar = agent?.avatar ?? '';
    _modelRef = agent?.modelRef;
    _skillIds = [...?agent?.skillIds];
    _newSkills = {for (final skill in widget.newSkills) skill.id: skill};
    final s = agent?.settings ?? AgentSettings.empty;
    _tempState = !s.temperatureSet
        ? _Tri.leave
        : (s.temperature == null ? _Tri.modelDefault : _Tri.value);
    if (s.temperature != null) _temp = s.temperature!;
    _effortState = !s.reasoningEffortSet
        ? _Tri.leave
        : (s.reasoningEffort == null ? _Tri.modelDefault : _Tri.value);
    if (s.reasoningEffort != null) _effort = s.reasoningEffort!;
    _tools = {...s.tools};
    _drawSettings = {...s.draw};
    _initial = _build();
    _unsafeName = hasOversizedCharacter(_name.text);
    _unsafeDescription = hasOversizedCharacter(_description.text);
    _name.addListener(() => _unsafeName = hasOversizedCharacter(_name.text));
    _description.addListener(
      () => _unsafeDescription = hasOversizedCharacter(_description.text),
    );
    for (final c in [_name, _description, _instruction]) {
      c.addListener(_changed);
    }
    EditorBack.add(this, _leave);
  }

  bool get _unsafe => _unsafeName || _unsafeDescription;

  void _changed() => setState(() {});

  @override
  void dispose() {
    EditorBack.remove(this);
    _name.dispose();
    _description.dispose();
    _instruction.dispose();
    for (final node in _rowFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// The rows' focus, out of Tab's way: a row's tap does what one of its
  /// controls does, and Tab goes to those (REG-275 A).
  final _rowFocus = <String, FocusNode>{};
  FocusNode _rowNode(String key) =>
      _rowFocus.putIfAbsent(key, () => FocusNode(skipTraversal: true));

  bool get _isDraw => _surface == AgentSurface.draw;

  AgentSettings get _settings => _isDraw
      ? AgentSettings(draw: _drawSettings)
      : AgentSettings(
          temperatureSet: _tempState != _Tri.leave,
          temperature: _tempState == _Tri.value ? _temp : null,
          reasoningEffortSet: _effortState != _Tri.leave,
          reasoningEffort: _effortState == _Tri.value ? _effort : null,
          tools: _tools,
        );

  /// The agent the editor currently describes.
  Agent _build() {
    final existing = _existing;
    final text = _instruction.text.trim();
    return Agent(
      id: _id,
      name: _name.text.trim(),
      surface: _surface,
      // The instruction is stored in the field its surface reads. The OTHER
      // field is preserved, so switching surface twice does not silently
      // discard text the user wrote under the first one.
      systemPrompt: !_isDraw ? text : (existing?.systemPrompt ?? ''),
      promptPrefix: _isDraw ? text : (existing?.promptPrefix ?? ''),
      modelRef: _modelRef,
      sortOrder: existing?.sortOrder ?? 0,
      createdAt: existing?.createdAt,
      avatar: _avatar,
      description: _description.text.trim(),
      settings: _settings,
      origin: existing?.origin ?? AgentOrigin.user,
      skillIds: _skillIds,
    );
  }

  bool get _dirty => _differs(_build(), _initial);

  /// Texts compare trimmed, as the editor saves them: a stored agent's may
  /// keep the spaces a Workshop Apply or an import gave it (REG-269).
  static bool _differs(Agent now, Agent a) =>
      now.name.trim() != a.name.trim() ||
      now.surface != a.surface ||
      now.instruction.trim() != a.instruction.trim() ||
      now.modelRef != a.modelRef ||
      now.avatar != a.avatar ||
      now.description.trim() != a.description.trim() ||
      now.settings != a.settings ||
      now.skillIds.join(',') != a.skillIds.join(',');

  /// Opened on a Workshop proposal (Open in editor), the editor shows values
  /// the saved agent doesn't have: Test this agent counts them as unsaved
  /// edits and asks "Save changes?" first (REG-269). Back still leaves
  /// without asking, as Open in editor saves nothing.
  bool get _showsUnsavedDraft {
    final saved = _existing;
    return widget.draft != null && saved != null && _differs(_build(), saved);
  }

  /// Saves the editor's values: the saved agent, or null when the name is
  /// blank or the check refused it (said in a notice).
  Future<Agent?> _write() async {
    if (_unsafe) return null;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _showNameError = true);
      return null;
    }
    var agent = _build();
    setState(() => _saving = true);
    try {
      // A skill deleted from the library is left out, not saved as a
      // reference to nothing: one whose removal had not committed when this
      // editor opened is still in its list, unseen (AGT-47 line 4).
      final stored = {
        for (final s in await ref.read(agentRepoProvider).allSkills()) s.id,
      };
      final kept = [
        for (final id in agent.skillIds)
          if (stored.contains(id) || _newSkills.containsKey(id)) id,
      ];
      if (kept.length != agent.skillIds.length) {
        agent = agent.copyWith(skillIds: kept);
        _skillIds = kept;
      }
      final selectedNewSkills = {
        for (final id in _skillIds)
          if (_newSkills[id] != null) id: _newSkills[id]!,
      };
      if (selectedNewSkills.isEmpty) {
        await ref.read(agentsProvider.notifier).save(agent);
      } else {
        agent = await ref
            .read(agentLoaderProvider)
            .applyAgentDocument(
              AgentSchema.emitAgent(
                agent,
                skills: selectedNewSkills,
                inlineSkills: true,
                includeModel: false,
              ),
              targetId: _existing?.id,
              modelRef: agent.modelRef,
              keepModelRef: false,
              promptPrefix: agent.promptPrefix,
              mode: CheckMode.editor,
              source: RevisionSource.manual,
            );
        await ref.read(agentRegistryProvider.notifier).refresh();
      }
    } on AgentLoadException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        final l10n = AppLocalizations.of(context);
        Report.errorFrom(
          ref,
          'agents',
          l10n.agentSaveFailed(
            e.issues
                .map((i) => _issueText(l10n, agent, i))
                .join(l10n.sentenceSeparator),
          ),
          error: e,
        );
      }
      return null;
    } catch (error, stack) {
      // Anything else (a full disk, a locked database): Save comes back and
      // says so, as for a refusal (AGT-59 line 1).
      if (mounted) {
        setState(() => _saving = false);
        final l10n = AppLocalizations.of(context);
        Report.errorFrom(
          ref,
          'agents',
          l10n.agentSaveFailed(l10n.errorGeneral),
          error: error,
          stack: stack,
        );
      }
      return null;
    }
    if (mounted) _initial = agent;
    return agent;
  }

  /// Saves, and closes the editor with what it saved: true once it did.
  Future<bool> _save() async {
    final agent = await _write();
    if (agent == null || !mounted) return false;
    // Pops WITH the saved agent, so a caller that opened the editor to make
    // one (the picker's quick add) can select it straight away.
    Navigator.of(context).pop(agent);
    return true;
  }

  /// [issue] of saving [agent], in words. A name clash on a skill Save would
  /// create (one staged from a proposal, AGT-33.4) names what this editor can
  /// do about it: such a skill can be removed before Save, not renamed
  /// (AGT-33 line 6). Any other issue reads as everywhere else.
  String _issueText(AppLocalizations l10n, Agent agent, CheckIssue issue) {
    final index = RegExp(
      r'^agent\.skills\[(\d+)\]\.new\.name$',
    ).firstMatch(issue.path)?.group(1);
    final pending = index == null
        ? null
        : _newSkills[agent.skillIds.elementAtOrNull(int.parse(index))];
    if (pending == null || !issue.message.startsWith('A skill named')) {
      return checkIssueText(l10n, issue);
    }
    // The checker names the library skill as the ref that would reuse it.
    final libraryId = RegExp(
      r'\{"ref": "([^"]+)"\}',
    ).firstMatch(issue.message)?.group(1);
    return _skillIds.contains(libraryId)
        ? l10n.skillNameClashPending(pending.name)
        : l10n.skillNameClashPendingAdd(pending.name);
  }

  /// "Save changes?", as Back and Test this agent ask with edits unsaved:
  /// true to save, false to discard, null when dismissed.
  Future<bool?> _askSave() {
    final l10n = AppLocalizations.of(context);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.agentUnsavedTitle),
        content: Text(l10n.agentUnsavedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.agentDiscard),
          ),
          FilledButton.icon(
            onPressed: _unsafe ? null : () => Navigator.of(context).pop(true),
            icon: const Icon(AppIcons.statusCheck, size: 18),
            label: Text(l10n.actionSave),
          ),
        ],
      ),
    );
  }

  /// A save made elsewhere is no save of the proposal Open in editor shows:
  /// the Workshop records what this editor closes with as that proposal's,
  /// so it gets nothing then (REG-271).
  Object? get _savedElsewhere =>
      _externalSaved && widget.draft == null ? _existing : null;

  /// Back: true once it closed this editor itself; false when the editor
  /// stays (its question dismissed, or its save refused) or something else
  /// took it away meanwhile, where Test this agent's walk stops (REG-270 A).
  Future<bool> _leave() async {
    // What a page closed over this editor saved is read back first: its
    // Keep or Reload comes before this question, as one at a time.
    if (_reading case final reading?) {
      await reading;
      if (!mounted) return false;
    }
    if (!_dirty) {
      Navigator.of(context).pop(_savedElsewhere);
      return true;
    }
    final route = ModalRoute.of(context);
    final choice = await _askSave();
    if (choice == null || !mounted || route?.isActive == false) return false;
    if (!choice) {
      Navigator.of(context).pop();
      return true;
    }
    final saved = await _save();
    return saved && (route == null || !route.isActive);
  }

  void _pickModel() {
    final l10n = AppLocalizations.of(context);
    showAppPickerSheet<void>(
      context: context,
      builder: (context) => ModelPickerSheet(
        currentRef: _modelRef ?? '',
        title: l10n.agentModel,
        modelFilter: _isDraw ? (m) => m.caps.imageGen : isChatModel,
        onSelected: (modelRef) => setState(() => _modelRef = modelRef),
      ),
    );
  }

  Future<void> _addSkill() async {
    final picked = await showSkillPicker(context, exclude: _skillIds.toSet());
    if (picked != null && mounted) {
      setState(() => _skillIds = [..._skillIds, picked]);
    }
  }

  /// A skill in its editor; on Back this agent is read again, as after
  /// History: that editor's Used by can open this agent's editor again,
  /// and what it saved there must not be undone by a Save here (REG-271).
  Future<void> _editSkill(Skill skill) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => SkillEditorScreen(skill: skill)),
    );
    await _reloadExternal(_existing?.id);
  }

  /// Tool [id] on or off for the agent; null leaves it as the chat has it.
  void _setTool(String id, bool? on) => setState(() {
    final next = {..._tools};
    if (on == null) {
      next.remove(id);
    } else {
      next[id] = on;
    }
    _tools = next;
  });

  /// Adds a server to the agent, turned on: the reason to add it.
  Future<void> _addMcpServer() async {
    final picked = await showMcpServerPicker(
      context,
      exclude: {for (final id in _tools.keys) ?AgentToolIds.mcpServerId(id)},
    );
    if (picked != null && mounted) _setTool(AgentToolIds.mcp(picked), true);
  }

  /// The server's page in Settings › MCP servers, over the editor; Back
  /// returns here with the edits kept.
  Future<void> _editMcpServer(String id) =>
      GoRouter.of(context).push<void>('/settings/mcp/server/$id');

  Future<void> _openHistory() async {
    final agent = _existing;
    if (agent == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AgentHistoryScreen.agent(agent: agent)),
    );
    await _reloadExternal(agent.id);
  }

  /// Test this agent (owner, 2026-11-16, request 31): a new chat, or a new
  /// Draw canvas for a Draw agent, with the agent selected there as its
  /// picker selects it, so its model, options and skills apply as they
  /// would; there is no test page of its own. Unsaved edits are saved first,
  /// or discarded, as Back asks: what is tested is the saved agent. A new
  /// agent discarded has nothing to test, and the editor closes as Back's
  /// Discard closes it. A proposal opened here from the Workshop is
  /// unsaved too (REG-269). Where the chat's `go` would close the pages
  /// under the editor (those on the router's own navigator, opened from
  /// Settings), each goes back first as Back would, so an editor there with
  /// unsaved changes asks its own "Save changes?"; where one stays
  /// (dismissed, or its save refused), the test stops, with no chat opened
  /// (owner, 2026-11-18, REG-270 A). A tab's pages, which `go` keeps (the
  /// Workshop's), stay as they are.
  Future<void> _openTest() async {
    var agent = _existing;
    Object? result = _savedElsewhere;
    if (agent == null || _dirty || _showsUnsavedDraft) {
      final save = await _askSave();
      if (save == null || !mounted) return;
      if (save) {
        agent = await _write();
        if (agent == null || !mounted) return;
        result = agent;
      } else if (agent == null) {
        Navigator.of(context).pop();
        return;
      }
    }
    final draw = agent.surface == AgentSurface.draw;
    final router = GoRouter.of(context);
    final navigator = Navigator.of(context);
    // This editor is closed while the pages under it answer.
    final container = ProviderScope.containerOf(context, listen: false);
    navigator.pop(result);
    if (navigator == router.routerDelegate.navigatorKey.currentState &&
        !await EditorBack.toRouterPage(navigator)) {
      return;
    }
    if (draw) {
      container.read(drawControllerProvider.notifier).newCanvas();
      unawaited(container.read(drawAgentIdProvider.notifier).set(agent.id));
    } else {
      container.read(chatControllerProvider.notifier)
        ..newSession()
        ..setAgent(agent.id);
    }
    router.go(navDestinationOf(draw ? 'draw' : 'chat')!.route);
  }

  Future<void> _editWithAi() async {
    Object? saved;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkshopScreen.forAgent(
          targetId: _existing?.id,
          draft: _build(),
          // A proposal's new skills, not saved yet: the helper gets them
          // whole, as they have no library id to refer to.
          draftNewSkills: {
            for (final id in _skillIds)
              if (_newSkills[id] case final Skill skill) id: skill,
          },
          onSaved: (value) {
            if (value is Agent) saved = value;
          },
        ),
      ),
    );
    if (!mounted) return;
    // An Apply still saving when the Workshop closed lands first, and
    // names what it made (AGT-59 line 6).
    final settled = workshopAppliesSettled(ref);
    await _reloadExternal(() async {
      await settled;
      return _existing?.id ?? (saved is Agent ? (saved as Agent).id : null);
    }());
  }

  /// [_readExternal] while it runs, which Back waits for ([_leave]).
  Future<void>? _reading;

  Future<void> _reloadExternal(FutureOr<String?> id) async {
    final read = Completer<void>();
    _reading = read.future;
    try {
      await _readExternal(await id);
    } finally {
      read.complete();
      if (_reading == read.future) _reading = null;
    }
  }

  Future<void> _readExternal(String? id) async {
    if (id == null || !mounted) return;
    await ref.read(agentRegistryProvider.notifier).refresh();
    if (!mounted) return;
    final saved = ref.read(agentLibraryProvider).agent(id);
    if (saved == null || saved.updatedAt == _existing?.updatedAt) return;
    _externalSaved = true;
    if (_dirty) {
      final l10n = AppLocalizations.of(context);
      final reload = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.agtEditorChangedTitle),
          content: Text(l10n.agtEditorChangedBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.agtKeepLocal),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.agtReload),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (reload != true) {
        setState(() {
          _existing = saved;
          _id = saved.id;
          _surface = saved.surface;
        });
        return;
      }
    }
    setState(() {
      _existing = saved;
      _id = saved.id;
      _surface = saved.surface;
      _name.text = saved.name;
      _description.text = saved.description;
      _instruction.text = saved.instruction;
      _avatar = saved.avatar;
      _modelRef = saved.modelRef;
      _skillIds = [...saved.skillIds];
      final s = saved.settings;
      _tempState = !s.temperatureSet
          ? _Tri.leave
          : s.temperature == null
          ? _Tri.modelDefault
          : _Tri.value;
      _temp = s.temperature ?? 0.7;
      _effortState = !s.reasoningEffortSet
          ? _Tri.leave
          : s.reasoningEffort == null
          ? _Tri.modelDefault
          : _Tri.value;
      _effort = s.reasoningEffort ?? ReasoningEffort.medium;
      _tools = {...s.tools};
      _drawSettings = {...s.draw};
      _initial = _build();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final library = ref.watch(agentLibraryProvider);
    final model = ref.watch(modelForRefProvider(_modelRef));
    final caps = model?.caps;
    final skills = [
      for (final id in _skillIds)
        if ((_newSkills[id] ?? library.skill(id)) case final Skill skill) skill,
    ];
    final agent = _build();
    final systemText = AgentComposer.systemText(agent, skills);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          centerTitle: true,
          leading: TopBarBackButton(onPressed: _leave),
          leadingWidth: topBarLeadingWidth(1),
          // Drawn smaller where Edit with AI and Save leave it little room,
          // on a row of its own where less than a button's width (AGT-35).
          title: measuredTopBarTitle(
            _existing == null ? l10n.agentNew : l10n.agentEdit,
          ),
          bottom: measuredTopBarTitleRow(
            _existing == null ? l10n.agentNew : l10n.agentEdit,
          ),
          actions: [
            TopBarCluster.actions(
              children: [
                TextButton.icon(
                  onPressed: _editWithAi,
                  icon: const Icon(AppIcons.workshop, size: 18),
                  label: Text(l10n.agentEditWithAi),
                ),
                TextButton.icon(
                  onPressed: _saving || _unsafe ? null : _save,
                  icon: const Icon(AppIcons.statusCheck, size: 18),
                  label: Text(l10n.actionSave),
                ),
              ],
            ),
          ],
        ),
        // Clear of a side system bar or cutout, as the top bar (XC-46), and
        // its end 16 px above the navigation bar (AGT-40.2).
        body: SafeArea(
          top: false,
          bottom: false,
          child: ScrollColumn(
            padding: withSystemBarBelow(
              context,
              const EdgeInsets.all(AppSpacing.md),
            ),
            children: [
              _section(l10n.agentSectionIdentity, null, [_identity(l10n)]),
              if (_existing == null) ...[
                const SizedBox(height: AppSpacing.md),
                _surfacePicker(l10n),
              ],
              const SizedBox(height: AppSpacing.md),
              _section(
                _isDraw
                    ? l10n.agentPromptPrefix
                    : l10n.agentSectionInstructions,
                TokenEstimate.of(_instruction.text),
                [_instructions(l10n)],
                // Above the instructions, as the skill editor's History,
                // Import and Preview (owner, 2026-11-20; they were at the
                // page's foot).
                actions: [
                  if (_existing != null)
                    TextButton.icon(
                      onPressed: _openHistory,
                      icon: const Icon(AppIcons.pastItems, size: 18),
                      label: Text(l10n.agentHistory),
                      style: instructionsRowButtonStyle,
                    ),
                  TextButton.icon(
                    onPressed: _openTest,
                    icon: const Icon(AppIcons.testAgent, size: 18),
                    label: Text(l10n.agentTest),
                    style: instructionsRowButtonStyle,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              if (_isDraw)
                DrawAgentSettingsEditor(
                  settings: _settings,
                  modelRef: _modelRef,
                  onChanged: (settings) =>
                      setState(() => _drawSettings = {...settings.draw}),
                  onModelChanged: (modelRef) =>
                      setState(() => _modelRef = modelRef),
                )
              else ...[
                _section(l10n.agentSectionModel, null, [_modelRow(l10n)]),
                const SizedBox(height: AppSpacing.md),
                _section(l10n.agentSectionSettings, null, [
                  _settingsBody(
                    l10n,
                    caps?.acceptsTemperature ?? true,
                    caps?.acceptsReasoningEffort ?? true,
                    model?.displayName,
                  ),
                ]),
              ],
              const SizedBox(height: AppSpacing.md),
              _section(l10n.agentSectionSkills, null, [
                _skillsBody(l10n, skills),
              ]),
              if (_isDraw) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(l10n.agentDrawSkillsHint),
              ] else ...[
                // Right under Skills and drawn as it is (owner, 2026-11-16,
                // request 32); Draw has no MCP servers.
                const SizedBox(height: AppSpacing.md),
                _section(l10n.mcpChatTools, null, [_mcpBody(l10n)]),
              ],
              const SizedBox(height: AppSpacing.md),
              _sizeBox(
                l10n,
                systemText,
                caps?.contextWindow ?? 0,
                model?.displayName,
                // A pinned model that takes no tools is sent none; with no
                // pin the chat's model decides, so they count (REG-263-4 A).
                _isDraw || (model != null && !model.caps.tools)
                    ? const []
                    : _mcpToolTokens(
                        ref.watch(mcpServersProvider).asData?.value ?? const [],
                        _tools,
                        // Probed in the key store, as the Tools sheet's
                        // Needs a key.
                        keyMissing: _keyMissing,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A section: its label, the label's [tokens] at the row's end, then
  /// [children]. With [actions] the tokens follow the label and the actions
  /// take the row's end, as the skill editor's Instructions row: they go
  /// below the label where the row can't hold them all, and below one
  /// another where one line can't.
  Widget _section(
    String label,
    int? tokens,
    List<Widget> children, {
    List<Widget> actions = const [],
  }) {
    final count = tokens != null && tokens > 0
        ? Text(
            AppLocalizations.of(context).agentTokens(_fmt(tokens)),
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: context.appSecondaryText),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (actions.isEmpty)
          Row(
            children: [
              Expanded(child: SettingsSectionLabel(label: label)),
              ?count,
            ],
          )
        else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: SettingsSectionLabel(label: label)),
                  if (count != null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    count,
                  ],
                ],
              ),
              Wrap(children: actions),
            ],
          ),
        const SizedBox(height: AppSpacing.xs),
        ...children,
      ],
    );
  }

  Widget _identity(AppLocalizations l10n) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Tooltip(
        message: l10n.agentAvatar,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () async {
            final picked = await pickAvatar(context, current: _avatar);
            if (picked != null && mounted) setState(() => _avatar = picked);
          },
          child: AgentAvatar(
            avatar: _avatar,
            name: _name.text,
            fallback: AppIcons.agent,
            size: 52,
            // The button reads its emoji: the setting's value.
            excludeFromSemantics: false,
          ),
        ),
      ),
      const SizedBox(width: AppSpacing.md),
      Expanded(
        child: Column(
          // A notice and its Replace are centred under the fields, as the
          // skill editor's are (owner, 2026-11-19, AGT-52.4 B).
          children: [
            // A saved name or description too complex to display safely
            // never reaches a field: Replace opens an empty one, and the
            // original stays saved until a replacement is (owner,
            // 2026-11-18, AGT-48 A).
            if (_unsafeName) ...[
              Text(l10n.agentUnsafeName),
              TextButton(
                onPressed: _name.clear,
                child: Text(l10n.agentReplaceName),
              ),
            ] else
              // One line: a pasted line break is a space, as in the skill
              // editor (owner, 2026-11-28, AGT-57.2 A).
              OneLinePaste(
                child: TextField(
                  controller: _name,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    labelText: l10n.agentName,
                    hintText: l10n.agentNameHint,
                    errorText: _showNameError ? l10n.agentNameRequired : null,
                  ),
                  onChanged: (_) {
                    if (_showNameError) setState(() => _showNameError = false);
                  },
                  contextMenuBuilder: (context, state) => appTextContextMenu(
                    context,
                    state,
                    buttonItems: OneLinePaste.menuItems(state),
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            if (_unsafeDescription) ...[
              Text(l10n.skillUnsafeDescription),
              TextButton(
                onPressed: _description.clear,
                child: Text(l10n.skillReplaceDescription),
              ),
            ] else
              OneLinePaste(
                child: TextField(
                  controller: _description,
                  maxLength: 160,
                  decoration: InputDecoration(
                    labelText: l10n.agentDescription,
                    hintText: l10n.agentDescriptionHint,
                    counterText: '',
                  ),
                  contextMenuBuilder: (context, state) => appTextContextMenu(
                    context,
                    state,
                    buttonItems: OneLinePaste.menuItems(state),
                  ),
                ),
              ),
          ],
        ),
      ),
    ],
  );

  Widget _surfacePicker(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(l10n.agentSurface, style: Theme.of(context).textTheme.labelLarge),
      const SizedBox(height: AppSpacing.xs),
      SegmentedButton<AgentSurface>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          minimumSize: const Size(40, 32),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        segments: [
          ButtonSegment(
            value: AgentSurface.chat,
            label: Text(l10n.agentSurfaceChat),
          ),
          ButtonSegment(
            value: AgentSurface.draw,
            label: Text(l10n.agentSurfaceDraw),
          ),
        ],
        selected: {_surface},
        onSelectionChanged: (next) {
          final surface = next.first;
          if (surface == _surface) return;
          setState(() {
            _surface = surface;
            // A pinned model is surface-specific — a chat model cannot
            // draw. Dropping the pin is the honest move.
            _modelRef = null;
          });
        },
      ),
    ],
  );

  Widget _instructions(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _instruction,
        maxLines: null,
        minLines: _isDraw ? 3 : 6,
        textCapitalization: TextCapitalization.sentences,
        keyboardType: TextInputType.multiline,
        decoration: InputDecoration(
          labelText: _isDraw ? l10n.agentPromptPrefix : l10n.agentSystemPrompt,
          hintText: _isDraw
              ? l10n.agentPromptPrefixHint
              : l10n.agentInstructionsHint,
          alignLabelWithHint: true,
        ),
        contextMenuBuilder: appTextContextMenu,
      ),
      if (_isDraw) ...[
        const SizedBox(height: AppSpacing.sm),
        Text(
          l10n.agentPromptPrefixInfo,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: context.appSecondaryText),
        ),
      ],
    ],
  );

  Widget _modelRow(AppLocalizations l10n) {
    final model = ref.watch(modelForRefProvider(_modelRef));
    final data = ref.watch(providersControllerProvider).asData?.value;
    return SettingsCard(
      child: ListTile(
        title: Text(
          // A ref is two opaque ids; the NAME is what the user chose from, as
          // Model · Provider with the provider named as the model picker names
          // it. An unresolvable ref (the model was removed) displays "any
          // model"; the saved ref can still be stale until the user clears it.
          model == null || data == null
              ? l10n.agentModelAny
              : '${model.displayName} · '
                    '${modelProviderName(l10n, data, model.providerId)}',
        ),
        trailing: _modelRef == null
            ? const Icon(AppIcons.chevron)
            : IconButton(
                tooltip: l10n.agentModelAny,
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => _modelRef = null),
              ),
        onTap: _pickModel,
      ),
    );
  }

  Widget _settingsBody(
    AppLocalizations l10n,
    bool tempOk,
    bool effortOk,
    String? modelName,
  ) {
    final unsupported = modelName == null
        ? null
        : l10n.agentSettingUnsupported(modelName);
    final model = ref.watch(modelForRefProvider(_modelRef));
    final reasoningLevels = model == null
        ? ReasoningEffort.values
        : model.caps.availableReasoningEffortsForModel(model.apiName);
    final effectiveEffort = model == null
        ? _effort
        : model.caps.closestReasoningEffort(_effort, apiName: model.apiName);
    return SettingsCard(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _triRow(
              label: l10n.chatTemperature,
              state: _tempState,
              enabled: tempOk,
              reason: unsupported,
              onState: (s) => setState(() => _tempState = s),
              value: _tempState == _Tri.value
                  ? NamedSlider(
                      label: l10n.chatTemperature,
                      child: Slider(
                        value: _temp,
                        min: 0,
                        max: 2,
                        divisions: 20,
                        label: _temp.toStringAsFixed(1),
                        semanticFormatterCallback: (v) => v.toStringAsFixed(1),
                        onChanged: tempOk
                            ? (v) => setState(() => _temp = v)
                            : null,
                      ),
                    )
                  : null,
            ),
            const Divider(height: AppSpacing.lg),
            _triRow(
              label: l10n.chatReasoningEffort,
              state: _effortState,
              enabled: effortOk,
              reason: unsupported,
              onState: (s) => setState(() => _effortState = s),
              value: _effortState == _Tri.value
                  ? Wrap(
                      spacing: AppSpacing.xs,
                      children: [
                        for (final e in reasoningLevels)
                          ChoiceChip(
                            label: Text(reasoningEffortLabel(l10n, e)),
                            selected: effectiveEffort == e,
                            onSelected: effortOk
                                ? (_) => setState(() => _effort = e)
                                : null,
                          ),
                      ],
                    )
                  : null,
            ),
            const Divider(height: AppSpacing.lg),
            _toolRow(l10n, AgentToolIds.web, l10n.chatWebToggle),
          ],
        ),
      ),
    );
  }

  Widget _triRow({
    required String label,
    required _Tri state,
    required bool enabled,
    required String? reason,
    required ValueChanged<_Tri> onState,
    Widget? value,
  }) {
    final l10n = AppLocalizations.of(context);
    // One group per row, named by its label (and its note), so a screen
    // reader says which row each choice is in (AGT-42).
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.sm),
          SegmentedButton<_Tri>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: _Tri.leave,
                label: Text(l10n.agentSettingLeave),
              ),
              ButtonSegment(
                value: _Tri.modelDefault,
                label: Text(l10n.agentSettingModelDefault),
              ),
              ButtonSegment(
                value: _Tri.value,
                label: Text(l10n.agentSettingSet),
              ),
            ],
            selected: {state},
            onSelectionChanged: (s) => onState(s.first),
          ),
          if (!enabled && reason != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                reason,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: context.appSecondaryText,
                ),
              ),
            ),
          // The value control (slider or effort chips) sits apart from the
          // three-state bar above it, not flush against it.
          if (value != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: value,
            ),
        ],
      ),
    );
  }

  Widget _toolRow(AppLocalizations l10n, String id, String label) {
    final current = _tools[id];
    final state = current == null ? 0 : (current ? 1 : 2);
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.xs),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 0, label: Text(l10n.agentSettingLeave)),
              ButtonSegment(value: 1, label: Text(l10n.agentSettingOn)),
              ButtonSegment(value: 2, label: Text(l10n.agentSettingOff)),
            ],
            selected: {state},
            onSelectionChanged: (s) => _setTool(id, switch (s.first) {
              0 => null,
              1 => true,
              _ => false,
            }),
          ),
        ],
      ),
    );
  }

  /// A section's card of rows, each after a divider as in the chat's Skills
  /// and MCP servers sheets, then its add row: a row and the add row
  /// highlight across the card, edge to edge, where the pointer rests
  /// (owner, 2026-11-21). [empty] stands in for no rows.
  Widget _rowsCard({
    String? empty,
    required List<Widget> rows,
    required String addLabel,
    required VoidCallback onAdd,
  }) {
    final divider = Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(
        context,
      ).colorScheme.outlineVariant.withValues(alpha: 0.6),
    );
    return SettingsCard(
      child: StackedRows(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (empty != null)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(
                  empty,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: context.appSecondaryText,
                  ),
                ),
              ),
            for (final (i, row) in rows.indexed) ...[if (i > 0) divider, row],
            divider,
            TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                shape: const RoundedRectangleBorder(),
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              onPressed: onAdd,
              icon: const Icon(AppIcons.add, size: 18),
              label: Text(addLabel),
            ),
          ],
        ),
      ),
    );
  }

  Widget _skillsBody(AppLocalizations l10n, List<Skill> skills) => _rowsCard(
    empty: skills.isEmpty ? l10n.agentNoSkills : null,
    addLabel: l10n.agentAddFromLibrary,
    onAdd: _addSkill,
    rows: [
      for (final s in skills)
        ListTile(
          // Opens the skill, as its Edit does.
          focusNode: _rowNode('skill:${s.id}'),
          onTap: _newSkills.containsKey(s.id) ? null : () => _editSkill(s),
          leading: AgentAvatar(
            avatar: s.avatar,
            name: s.name,
            fallback: AppIcons.skill,
            size: 32,
          ),
          title: Text(s.name),
          subtitle: Text(
            _newSkills.containsKey(s.id)
                ? l10n.agentNewSkillDraft
                : _isDraw && s.description.isNotEmpty
                ? TailKeptText.shownHead(s.description)
                : l10n.agentTokens(
                    _fmt(TokenEstimate.of(AgentComposer.skillSection(s))),
                  ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: l10n.skillEdit,
                icon: const Icon(AppIcons.edit, size: 20),
                onPressed: _newSkills.containsKey(s.id)
                    ? null
                    : () => _editSkill(s),
              ),
              IconButton(
                tooltip: l10n.agentRemoveSkill,
                icon: const Icon(AppIcons.close, size: 20),
                onPressed: () => setState(
                  () => _skillIds = [
                    for (final id in _skillIds)
                      if (id != s.id) id,
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );

  /// The agent's MCP servers (owner, 2026-11-16, request 32), drawn as its
  /// Skills: each server it names (`mcp:<id>`), on or off in the chats it is
  /// picked in, with Edit (the server's page in Settings › MCP servers) and
  /// Remove (the chat's own choice again, as "Leave as is" was); Add lists
  /// the servers on this device it doesn't name yet. One it names that isn't
  /// on this device stays listed, greyed and "Not added", until removed.
  Widget _mcpBody(AppLocalizations l10n) {
    final configs = ref.watch(mcpServersProvider).asData?.value;
    final titles = ref.watch(agentToolServersProvider);
    final pending = ref.watch(pendingMcpRemovalsProvider);
    final named = {for (final id in _tools.keys) ?AgentToolIds.mcpServerId(id)};
    // In the order Settings and Chat list them; until the list has loaded,
    // none is known to be missing, and until the names of servers deleted
    // here have, a missing one waits rather than show "MCP server · 7d10".
    final deleted = configs == null
        ? null
        : watchDeletedServerNames(
            ref,
            named.where((id) => !pending.contains(id)),
            titles,
          );
    final loaded = configs != null && deleted != null;
    final rows = <(String, McpServerConfig?)>[
      for (final c in configs ?? const <McpServerConfig>[])
        if (named.contains(c.id)) (c.id, c),
      if (loaded)
        for (final id in named.toList()..sort())
          if (!pending.contains(id) && !configs.any((c) => c.id == id))
            (id, null),
    ];
    return _rowsCard(
      empty: rows.isEmpty && loaded ? l10n.agentNoMcpServers : null,
      addLabel: l10n.agentAddMcpServer,
      onAdd: _addMcpServer,
      rows: [
        for (final (id, config) in rows)
          _mcpRow(
            l10n,
            id,
            config,
            config?.title ??
                agentMissingServerLabel(
                  l10n,
                  id,
                  toolServers: titles,
                  deletedNames: deleted ?? const {},
                ),
          ),
      ],
    );
  }

  /// Whether [server] is held back for want of its key, probed in the key
  /// store: the store says none is saved or, for a built-in server waiting
  /// for its key (GitHub on a fresh install), hasn't yet said one is (a
  /// locked keyring retries for seconds; one that can't answer never does),
  /// as a chat's MCP servers sheet and a chat with this agent have it
  /// (owner, 2026-11-29, AGENT-GITHUB-SWITCH A).
  bool _keyMissing(McpServerConfig server) {
    if (!server.hasSecret) return false;
    final saved = ref.watch(mcpSecretSavedProvider(server.keyRef)).value;
    return saved == false || (saved == null && server.awaitsKey);
  }

  /// Whether an MCP server row [width] wide keeps Edit and Remove beside its
  /// switch: there they must leave the line under the name about 14
  /// characters, 14 px each at the current text size, past the row's padding,
  /// icon and gaps, the switch (Material's 52 px) and the two 48 px buttons.
  static bool _mcpButtonsFitBeside(BuildContext context, double width) {
    final tiles = ListTileTheme.of(context);
    final gap = tiles.horizontalTitleGap ?? 16;
    final padding = tiles.contentPadding?.horizontal ?? 2 * AppSpacing.md;
    final fixed = padding + 32 + 2 * gap + 52 + 2 * kMinInteractiveDimension;
    return width >= fixed + MediaQuery.textScalerOf(context).scale(14) * 14;
  }

  /// One of the agent's MCP servers, named [title]: [config] is null for one
  /// not on this device. Where Edit and Remove beside the switch would leave
  /// the text less than about 14 characters (every phone), they go under the
  /// text at the row's end, with the switch still at the row's end; the line
  /// under the name wraps, never cut (owner, 2026-11-19, REG-275 A).
  Widget _mcpRow(
    AppLocalizations l10n,
    String id,
    McpServerConfig? config,
    String title,
  ) {
    final tool = AgentToolIds.mcp(id);
    final on = _tools[tool] ?? false;
    final missing = config == null;
    final noAddress = config?.needsAddress ?? false;
    // Match Chat's server sheet: a missing address or key locks the switch
    // off, keeping the saved choice; without a key, a tap says so and where
    // it is added (owner, 2026-11-21; 2026-11-28, XC-72.3 A). An error is a
    // warning; it still toggles.
    final keyMissing = config != null && _keyMissing(config);
    // The tile greys its trailing buttons too; Edit (the way to enter the
    // address) and Remove still work there, so they keep an enabled row's
    // colour (DESIGN: grey means can't). A server not added on this device
    // can only be removed: its Edit, disabled, stays grey (owner,
    // 2026-11-18, REG-276.2).
    final buttonColor = noAddress || missing
        ? ListTileTheme.of(context).iconColor ??
              Theme.of(context).colorScheme.onSurfaceVariant
        : null;
    final status = Text(
      missing
          ? l10n.mcpAgentServerNotAdded
          : noAddress
          ? l10n.mcpSettingsStatusNeedsAddress
          : keyMissing
          ? l10n.mcpSettingsStatusNeedsKey
          : config.status.error != null
          ? l10n.mcpSettingsStatusError
          : on
          ? l10n.agentMcpServerOn
          : l10n.agentMcpServerOff,
    );
    final locked = noAddress || missing || keyMissing;
    // Heard and reached with Tab in one order wherever Edit and Remove are:
    // the switch, then Edit, then Remove, as beside the switch (REG-275 A).
    Widget inOrder(double order, Widget child) => Semantics(
      container: true,
      sortKey: OrdinalSortKey(order),
      child: FocusTraversalOrder(order: NumericFocusOrder(order), child: child),
    );
    // Locked where it can't apply: Off while the address or the key is
    // missing; the agent's saved On or Off for a server not added.
    final toggle = inOrder(
      0,
      AppSwitch(
        value: on && !noAddress && !keyMissing,
        label: l10n.agentUseMcpServer(title),
        // The theme paints an On track in the accent even when disabled;
        // this one takes Material's disabled On track, so it reads as greyed
        // (REG-276.2).
        activeTrackColor: missing
            ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12)
            : null,
        onChanged: locked ? null : (v) => _setTool(tool, v),
      ),
    );
    final edit = inOrder(
      1,
      IconButton(
        color: buttonColor,
        tooltip: l10n.agentEditMcpServer,
        icon: const Icon(AppIcons.edit, size: 20),
        onPressed: missing ? null : () => _editMcpServer(id),
      ),
    );
    final remove = inOrder(
      2,
      IconButton(
        color: buttonColor,
        tooltip: l10n.agentRemoveSkill,
        icon: const Icon(AppIcons.close, size: 20),
        onPressed: () => _setTool(tool, null),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final below = !_mcpButtonsFitBeside(context, constraints.maxWidth);
        // A wrapped compact tile keeps a 72 px row, its text centred, its
        // highlight filling the row as an MCP server's on its page does;
        // its switch and buttons stay controls of their own (owner,
        // 2026-11-28, XC-72.1 A).
        return FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: FilledMinRow(
            // Turns the server on or off, as its switch does and as a row
            // of the chat's MCP servers sheet does.
            focusNode: _rowNode('mcp:$id'),
            onTap: keyMissing
                ? () => mcpNeedsKeyNotice(context, ref, config)
                : locked
                ? null
                : () => _setTool(tool, !on),
            merge: false,
            tile: ListTile(
              enabled: !noAddress && !missing,
              leading: SizedBox(
                width: 32,
                child: Icon(mcpServerIcon(config?.galleryId)),
              ),
              title: Text(title),
              subtitle: below
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        status,
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [edit, remove],
                          ),
                        ),
                      ],
                    )
                  : status,
              trailing: below
                  ? toggle
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [toggle, edit, remove],
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _sizeBox(
    AppLocalizations l10n,
    String systemText,
    int contextWindow,
    String? modelName,
    List<(String, int)> mcpTools,
  ) {
    final theme = Theme.of(context);
    final tokens =
        TokenEstimate.of(systemText) +
        mcpTools.fold<int>(0, (sum, server) => sum + server.$2);
    final note = theme.textTheme.bodySmall?.copyWith(
      color: context.appOptionText,
    );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A Draw agent's prefix and skills go in front of every image
          // prompt (owner, 2026-11-16, DRAW-30.1); it has no MCP servers.
          Text(
            _isDraw
                ? l10n.drawSkillsSizeEveryPrompt(_fmt(tokens))
                : l10n.agentSizeEveryMessage(_fmt(tokens)),
            style: theme.textTheme.bodyMedium,
          ),
          Text(
            _isDraw
                ? l10n.agentDrawSizeExplain
                : mcpTools.isEmpty
                ? l10n.agentSizeExplain
                : l10n.agentSizeExplainMcp,
            style: note,
          ),
          for (final (server, serverTokens) in mcpTools)
            Text(
              l10n.mcpAgentServerTokens(server, _fmt(serverTokens)),
              style: note,
            ),
          if (contextWindow > 0 && modelName != null)
            Text(
              l10n.agentSizeContext(modelName, _fmt(contextWindow)),
              style: note,
            ),
        ],
      ),
    );
  }

  /// Per MCP server the agent turns on, the
  /// tokens of the tool definitions it sends with every message: those a
  /// message offers ([mcpOfferedTools]: on, not changed since chosen, in the
  /// server's list order), in the servers' order, the first
  /// [mcpMaxToolsPerTurn], as Chat picks them (MCP_PLAN §7 "Size warning";
  /// REG-263-4 A). A server whose saved key is missing ([keyMissing]) sends
  /// none and takes none of the cap. From the saved choices; no server is
  /// contacted.
  static List<(String, int)> _mcpToolTokens(
    List<McpServerConfig> servers,
    Map<String, bool> tools, {
    required bool Function(McpServerConfig server) keyMissing,
  }) {
    var room = mcpMaxToolsPerTurn;
    final out = <(String, int)>[];
    for (final server in servers) {
      if (room == 0) break;
      if (tools[AgentToolIds.mcp(server.id)] != true || keyMissing(server)) {
        continue;
      }
      final offered = mcpOfferedTools(server).take(room).toList();
      room -= offered.length;
      final defined = [
        for (final e in offered) ?McpToolInfo.fromJson(e.value.definition),
      ];
      if (defined.isEmpty) continue;
      out.add((
        server.title,
        defined.fold<int>(
          0,
          (sum, t) =>
              sum +
              TokenEstimate.of(
                jsonEncode({
                  'name': t.name,
                  'description': t.description,
                  'parameters': t.inputSchema,
                }),
              ),
        ),
      ));
    }
    return out;
  }

  static String _fmt(int n) {
    final s = n.toString();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }
}
