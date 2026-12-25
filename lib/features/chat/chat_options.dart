import 'dart:convert';

import '../../data/repos/agent_repo.dart';
import '../../data/repos/skill_choice.dart';
import '../../domain/llm/llm.dart';
import '../../services/agents/agent_registry.dart';
import '../providers/providers_controller.dart';
import 'mcp_chat_tools.dart';

/// A chat option an agent can define (design §4.1).
enum AgentOption { model, temperature, reasoningEffort, web, tools, skills }

/// The options Chat's top bar shows and changes: a chat's, and Call's Free
/// talk ones (owner, 2026-11-24), which the same bar edits.
///
/// The agent rules that act on them (what selecting an agent applies, whether
/// the user has overridden it) live beside it, so Chat and Call follow one
/// set of rules.
class ChatOptions {
  const ChatOptions({
    this.modelRef,
    this.agentId,
    this.incognito = false,
    this.temperature,
    this.reasoningEffort,
    this.keepContext = true,
    this.webEnabled = false,
    this.mcpServerIds = const {},
    this.skills = SkillChoice.none,
    this.showReasoning = true,
    this.agentApplied = const {},
  });

  final String? modelRef;
  final String? agentId;
  final bool incognito;

  /// Sampling temperature (null = provider default).
  final double? temperature;

  /// Reasoning effort for reasoning-capable models (null = provider default).
  final ReasoningEffort? reasoningEffort;

  /// When false, only the latest user turn is sent (no prior history).
  final bool keepContext;

  /// Whether the model may search the web and read public pages.
  final bool webEnabled;

  /// The MCP servers the conversation may use, by `mcp_servers.id`.
  final Set<String> mcpServerIds;

  /// The skills on, and which came from the agent.
  final SkillChoice skills;

  /// Whether the model's reasoning is shown (display only).
  final bool showReasoning;

  /// The options whose current value came from the selected agent.
  final Set<AgentOption> agentApplied;

  ChatOptions copyWith({
    String? modelRef,
    String? agentId,
    bool clearAgentId = false,
    bool? incognito,
    double? temperature,
    bool clearTemperature = false,
    ReasoningEffort? reasoningEffort,
    bool clearReasoningEffort = false,
    bool? keepContext,
    bool? webEnabled,
    Set<String>? mcpServerIds,
    SkillChoice? skills,
    bool? showReasoning,
    Set<AgentOption>? agentApplied,
  }) => ChatOptions(
    modelRef: modelRef ?? this.modelRef,
    agentId: clearAgentId ? null : (agentId ?? this.agentId),
    incognito: incognito ?? this.incognito,
    temperature: clearTemperature ? null : (temperature ?? this.temperature),
    reasoningEffort: clearReasoningEffort
        ? null
        : (reasoningEffort ?? this.reasoningEffort),
    keepContext: keepContext ?? this.keepContext,
    webEnabled: webEnabled ?? this.webEnabled,
    mcpServerIds: mcpServerIds ?? this.mcpServerIds,
    skills: skills ?? this.skills,
    showReasoning: showReasoning ?? this.showReasoning,
    agentApplied: agentApplied ?? this.agentApplied,
  );

  /// The options [agentId] selects ([pinnedModel] its model, when it pins
  /// one the app has): the previous agent's markers go, and skills that came
  /// from it turn off; the option values stay, they are the conversation's.
  /// [applyAgentOptions] then applies the agent's own.
  ChatOptions withAgentSelected(String? agentId, {String? pinnedModel}) =>
      copyWith(
        agentId: agentId,
        clearAgentId: agentId == null,
        modelRef: pinnedModel ?? modelRef,
        skills: skills.withoutAgent(),
        agentApplied: const {},
      );

  /// The parts kept between visits (Call's Free talk keeps them in its
  /// settings): everything but [incognito], which is a chat's alone.
  Map<String, Object?> toJson() => {
    if (modelRef != null) 'modelRef': modelRef,
    if (agentId != null) 'agentId': agentId,
    if (temperature != null) 'temperature': temperature,
    if (reasoningEffort != null) 'reasoningEffort': reasoningEffort!.name,
    'keepContext': keepContext,
    'webEnabled': webEnabled,
    'mcpServerIds': mcpServerIds.toList()..sort(),
    'skills': skills.toJson(),
    'showReasoning': showReasoning,
    'agentApplied': [for (final o in agentApplied) o.name],
  };

  /// [toJson]'s value read back over [fallback]; a missing or unreadable
  /// value keeps [fallback]'s.
  static ChatOptions fromJson(String? raw, {required ChatOptions fallback}) {
    if (raw == null || raw.isEmpty) return fallback;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return fallback;
    }
    if (decoded is! Map<String, dynamic>) return fallback;
    final j = decoded;
    final temperature = j['temperature'];
    final servers = j['mcpServerIds'];
    final applied = j['agentApplied'];
    final skills = j['skills'];
    return ChatOptions(
      modelRef: j['modelRef'] is String ? j['modelRef'] as String : null,
      agentId: j['agentId'] is String ? j['agentId'] as String : null,
      temperature: temperature is num ? temperature.toDouble() : null,
      reasoningEffort: ReasoningEffort.values
          .where((e) => e.name == j['reasoningEffort'])
          .firstOrNull,
      keepContext: j['keepContext'] is bool
          ? j['keepContext'] as bool
          : fallback.keepContext,
      webEnabled: j['webEnabled'] is bool
          ? j['webEnabled'] as bool
          : fallback.webEnabled,
      mcpServerIds: servers is List
          ? {
              for (final id in servers)
                if (id is String) id,
            }
          : fallback.mcpServerIds,
      skills: skills is String
          ? SkillChoice.fromJson(skills) ?? fallback.skills
          : fallback.skills,
      showReasoning: j['showReasoning'] is bool
          ? j['showReasoning'] as bool
          : fallback.showReasoning,
      agentApplied: applied is List
          ? {
              for (final name in applied)
                ...AgentOption.values.where((o) => o.name == name),
            }
          : const {},
    );
  }
}

/// The model [agent] pins, as a `providerId/modelId` the app has and can chat
/// with; null when it pins none, or one the app no longer has (or the list
/// has not loaded).
String? resolvedAgentModel(ProvidersState? providers, Agent agent) => providers
    ?.models
    .where((m) => '${m.providerId}/${m.id}' == agent.modelRef && isChatModel(m))
    .map((m) => '${m.providerId}/${m.id}')
    .firstOrNull;

/// Whether [agent] turns web access on or off; null when it leaves it.
bool? agentWebDefault(Agent agent) => agent.settings.tools[AgentToolIds.web];

/// [options] with each option [agent] defines written in and marked as the
/// agent's (design §4.1); options it leaves unset are not touched. An agent
/// that pins a model the app has ([pinnedModel]) marks the model too (the
/// caller selects it). Its skills turn on beside the user's own unless
/// [skills] is false (a reopened chat keeps the skills it was left with).
/// Incognito keeps every MCP server off, whatever the agent sets (§12).
ChatOptions applyAgentOptions(
  ChatOptions options,
  Agent agent, {
  String? pinnedModel,
  bool skills = true,
}) {
  final s = agent.settings;
  final applied = <AgentOption>{if (pinnedModel != null) AgentOption.model};
  var next = options;
  if (s.temperatureSet) {
    next = s.temperature == null
        ? next.copyWith(clearTemperature: true)
        : next.copyWith(temperature: s.temperature);
    applied.add(AgentOption.temperature);
  }
  if (s.reasoningEffortSet) {
    next = s.reasoningEffort == null
        ? next.copyWith(clearReasoningEffort: true)
        : next.copyWith(reasoningEffort: s.reasoningEffort);
    applied.add(AgentOption.reasoningEffort);
  }
  final search = agentWebDefault(agent);
  if (search != null) {
    next = next.copyWith(webEnabled: search);
    applied.add(AgentOption.web);
  }
  final servers = options.incognito
      ? null
      : mcpAgentServers(agent, next.mcpServerIds);
  if (servers != null) {
    next = next.copyWith(mcpServerIds: servers);
    applied.add(AgentOption.tools);
  }
  if (skills) {
    next = next.copyWith(skills: next.skills.withAgent(agent.skillIds));
  }
  if (agent.skillIds.isNotEmpty) applied.add(AgentOption.skills);
  return next.copyWith(agentApplied: applied);
}

/// Whether the user has changed any option [agent] sets, so the bar offers
/// "Reset to agent".
bool agentOptionsOverridden(
  ChatOptions options,
  Agent agent, {
  String? pinnedModel,
  required AgentLibrary library,
}) {
  final s = agent.settings;
  if (pinnedModel != null && options.modelRef != pinnedModel) return true;
  if (s.temperatureSet && options.temperature != s.temperature) return true;
  if (s.reasoningEffortSet && options.reasoningEffort != s.reasoningEffort) {
    return true;
  }
  final search = agentWebDefault(agent);
  if (search != null && options.webEnabled != search) return true;
  final servers = options.incognito
      ? null
      : mcpAgentServers(agent, options.mcpServerIds);
  if (servers != null &&
      (servers.length != options.mcpServerIds.length ||
          !servers.containsAll(options.mcpServerIds))) {
    return true;
  }
  return options.skills.lacksAny(agentSkillsInLibrary(library, agent));
}
