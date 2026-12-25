import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/llm/llm.dart';
import '../../services/agents/agent_registry.dart';
import '../agents/agents_controller.dart';
import '../chat/chat_options.dart';
import '../providers/providers_controller.dart';

/// Call's Free talk options (owner, 2026-11-24): the model, agent, skills,
/// MCP servers, web access, reasoning, temperature and kept context a Free
/// talk call talks with, set in its top bar as a chat's are in Chat's.
///
/// One set for every Free talk call, kept with the settings, as Call's other
/// options are; Chat's own chats keep theirs. The agent rules are Chat's
/// ([applyAgentOptions], [agentOptionsOverridden]). Show reasoning is not
/// offered: a call shows no reasoning.
///
/// The defaults are Chat's (provider reasoning and temperature, context kept,
/// no agent, skills or servers), but with web access on: the owner asked for
/// a call that can talk about the latest news. A null [ChatOptions.modelRef]
/// means no model is chosen: Free talk follows no other model and doesn't
/// start (owner, 2026-11-26).
class CallFreeTalkOptionsNotifier extends Notifier<ChatOptions> {
  static const _key = 'call.freeTalk.options';

  /// Free talk's options before the user changes any.
  static const defaults = ChatOptions(webEnabled: true);

  Future<void> ready = Future.value();
  int _version = 0;

  @override
  ChatOptions build() {
    final version = _version;
    final settings = ref.read(settingsRepoProvider);
    ready = Future.microtask(() async {
      try {
        final raw = await settings.getString(_key);
        if (!ref.mounted || version != _version) return;
        state = ChatOptions.fromJson(raw, fallback: defaults);
      } catch (error, stack) {
        AppLog.error('call', 'free talk options load failed', error, stack);
      }
    });
    return defaults;
  }

  void _set(ChatOptions next) {
    _version++;
    state = next;
    final settings = ref.read(settingsRepoProvider);
    settings.setString(_key, jsonEncode(next.toJson())).catchError((
      Object error,
      StackTrace stack,
    ) {
      AppLog.error('call', 'free talk options save failed', error, stack);
    });
  }

  void setModel(String modelRef) => _set(state.copyWith(modelRef: modelRef));

  /// The agent steering Free talk, or null when none is selected or the
  /// selected one has been deleted (read fresh, as Chat's is).
  Agent? get activeAgent {
    final agents = ref.read(agentsProvider).asData?.value ?? const <Agent>[];
    final agent = agentById(agents, state.agentId);
    return agent?.surface == AgentSurface.chat ? agent : null;
  }

  String? _pinned(Agent agent) => resolvedAgentModel(
    ref.read(providersControllerProvider).asData?.value,
    agent,
  );

  /// Selects (or clears) the agent, as Chat's bar does: one that pins a model
  /// switches to it, and its options apply.
  void setAgent(String? agentId) {
    final agent = agentById(
      ref.read(agentsProvider).asData?.value ?? const [],
      agentId,
    );
    final pinned = agent == null ? null : _pinned(agent);
    var next = state.withAgentSelected(agentId, pinnedModel: pinned);
    if (agent != null) {
      next = applyAgentOptions(next, agent, pinnedModel: pinned);
    }
    _set(next);
  }

  /// Whether the user changed an option the agent sets.
  bool get agentOverridden {
    final agent = activeAgent;
    if (agent == null) return false;
    return agentOptionsOverridden(
      state,
      agent,
      pinnedModel: _pinned(agent),
      library: ref.read(agentLibraryProvider),
    );
  }

  /// Puts back every option the selected agent defines.
  void resetToAgent() {
    final agent = activeAgent;
    if (agent == null) return;
    final pinned = _pinned(agent);
    _set(
      applyAgentOptions(
        pinned == null ? state : state.copyWith(modelRef: pinned),
        agent,
        pinnedModel: pinned,
      ),
    );
  }

  void setSkill(String skillId, bool on) =>
      _set(state.copyWith(skills: state.skills.toggled(skillId, on)));

  /// Turns the selected agent's skills back on, leaving the rest.
  void resetSkills() {
    final agent = activeAgent;
    if (agent == null) return;
    final library = ref.read(agentLibraryProvider);
    _set(
      state.copyWith(
        skills: state.skills.withAgent(agentSkillsInLibrary(library, agent)),
      ),
    );
  }

  void setMcpServer(String serverId, bool on) {
    final next = {...state.mcpServerIds};
    on ? next.add(serverId) : next.remove(serverId);
    _set(state.copyWith(mcpServerIds: next));
  }

  void setKeepContext(bool value) => _set(state.copyWith(keepContext: value));

  void setReasoningEffort(ReasoningEffort? value) => _set(
    value == null
        ? state.copyWith(clearReasoningEffort: true)
        : state.copyWith(reasoningEffort: value),
  );

  void setTemperature(double? value) => _set(
    value == null
        ? state.copyWith(clearTemperature: true)
        : state.copyWith(temperature: value),
  );

  void setWebEnabled(bool value) => _set(state.copyWith(webEnabled: value));
}

final callFreeTalkOptionsProvider =
    NotifierProvider<CallFreeTalkOptionsNotifier, ChatOptions>(
      CallFreeTalkOptionsNotifier.new,
    );
