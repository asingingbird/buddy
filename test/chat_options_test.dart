import 'dart:convert';

import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_options.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// The options Chat's top bar edits, and the agent rules on them, shared by
/// Chat and Call's Free talk (owner, 2026-11-24).
void main() {
  const agent = Agent(
    id: 'a1',
    name: 'Researcher',
    surface: AgentSurface.chat,
    systemPrompt: 'Research carefully.',
    skillIds: ['s1'],
    settings: AgentSettings(
      temperature: 0.2,
      temperatureSet: true,
      reasoningEffortSet: true,
      tools: {AgentToolIds.web: true, 'mcp:srv': true},
    ),
  );
  const library = AgentLibrary(
    agents: [agent],
    skills: [Skill(id: 's1', name: 'Sources', instructions: 'Cite.')],
  );

  test("an agent's options are applied and marked as its own", () {
    const before = ChatOptions(
      temperature: 0.9,
      reasoningEffort: ReasoningEffort.high,
      skills: SkillChoice(on: {'mine'}),
    );
    final after = applyAgentOptions(
      before.withAgentSelected('a1', pinnedModel: 'p/m'),
      agent,
      pinnedModel: 'p/m',
    );
    expect(after.agentId, 'a1');
    expect(after.modelRef, 'p/m');
    expect(after.temperature, 0.2);
    expect(after.reasoningEffort, isNull, reason: 'the model default');
    expect(after.webEnabled, isTrue);
    expect(after.mcpServerIds, {'srv'});
    expect(after.skills.on, {'mine', 's1'});
    expect(after.agentApplied, {
      AgentOption.model,
      AgentOption.temperature,
      AgentOption.reasoningEffort,
      AgentOption.web,
      AgentOption.tools,
      AgentOption.skills,
    });
    expect(
      agentOptionsOverridden(
        after,
        agent,
        pinnedModel: 'p/m',
        library: library,
      ),
      isFalse,
    );
    // A change the user makes to one of them is an override.
    expect(
      agentOptionsOverridden(
        after.copyWith(temperature: 0.7),
        agent,
        pinnedModel: 'p/m',
        library: library,
      ),
      isTrue,
    );
    expect(
      agentOptionsOverridden(
        after.copyWith(modelRef: 'p/other'),
        agent,
        pinnedModel: 'p/m',
        library: library,
      ),
      isTrue,
    );
  });

  test('Incognito keeps every MCP server off, whatever the agent sets', () {
    final after = applyAgentOptions(const ChatOptions(incognito: true), agent);
    expect(after.mcpServerIds, isEmpty);
    expect(after.agentApplied, isNot(contains(AgentOption.tools)));
  });

  test("selecting another agent drops the last one's skills and marks", () {
    final applied = applyAgentOptions(
      const ChatOptions(skills: SkillChoice(on: {'mine'})),
      agent,
    );
    final cleared = applied.withAgentSelected(null);
    expect(cleared.agentId, isNull);
    expect(cleared.agentApplied, isEmpty);
    expect(cleared.skills.on, {'mine'});
    // The option values stay: they are the conversation's.
    expect(cleared.temperature, 0.2);
  });

  test('the options are kept and read back, a bad value keeping the '
      'fallback', () {
    final options = ChatOptions(
      modelRef: 'p/m',
      agentId: 'a1',
      temperature: 0.4,
      reasoningEffort: ReasoningEffort.low,
      keepContext: false,
      webEnabled: true,
      mcpServerIds: const {'b', 'a'},
      skills: const SkillChoice(on: {'s1'}, fromAgent: {'s1'}),
      agentApplied: const {AgentOption.web},
    );
    final back = ChatOptions.fromJson(
      jsonEncode(options.toJson()),
      fallback: const ChatOptions(),
    );
    expect(back.modelRef, 'p/m');
    expect(back.agentId, 'a1');
    expect(back.temperature, 0.4);
    expect(back.reasoningEffort, ReasoningEffort.low);
    expect(back.keepContext, isFalse);
    expect(back.webEnabled, isTrue);
    expect(back.mcpServerIds, {'a', 'b'});
    expect(back.skills.on, {'s1'});
    expect(back.skills.fromAgent, {'s1'});
    expect(back.agentApplied, {AgentOption.web});

    const fallback = ChatOptions(webEnabled: true);
    for (final raw in [null, '', 'not json', '[1]']) {
      expect(
        ChatOptions.fromJson(raw, fallback: fallback).webEnabled,
        isTrue,
        reason: '$raw',
      );
    }
  });
}
