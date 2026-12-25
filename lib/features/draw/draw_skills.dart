import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/draw_skill_choice.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/skill_choice.dart';
import '../../services/agents/agent_registry.dart';
import '../agents/agents_controller.dart';

/// The skills on in Draw (its Skills sheet, AGENT_DESIGN §4.1) and which of
/// them came from the Draw agent. Draw's agent is one app-wide choice
/// ([drawAgentIdProvider]), not a drawing's, so this is one too, saved next
/// to it in the settings.
///
/// It follows the Draw agent as a chat's choice follows the chat's: picking
/// an agent turns its skills on beside the user's own, leaving it (another
/// agent, No agent, or the agent deleted) turns off those that came from it,
/// and an edit to the agent's skills applies as in an open chat.
///
/// The state is always the choice for the agent selected now: it is
/// reconciled with [drawAgentIdProvider] when it is built, when that changes
/// and when the agents change, so a request composed before the saved choice
/// has loaded still carries the agent's skills.
class DrawSkillsNotifier extends Notifier<SkillChoice> {
  /// The agent [state] follows, saved with it so a launch can tell the agent
  /// it was left with from one picked since.
  String? _followed;

  /// Bumped by every change the user makes here, so a load that read storage
  /// before it never overwrites it.
  int _version = 0;
  bool _loaded = false;
  Future<void> _inflight = Future.value();

  /// Completes once the saved choice has been read and reconciled.
  late Future<void> ready;

  @override
  SkillChoice build() {
    ref.listen(drawAgentIdProvider, (_, _) => _sync());
    ref.listen(agentsProvider, (_, _) => _sync());
    ready = _load();
    final agent = _selected();
    _followed = agent.$2?.id;
    return _reconciled(SkillChoice.none, null, agent.$2);
  }

  /// The selected Draw agent: `(false, _)` while the selection names an
  /// agent that isn't there (being deleted with Undo pending, or about to be
  /// cleared), when nothing should change yet.
  (bool, Agent?) _selected() {
    final id = ref.read(drawAgentIdProvider);
    if (id == null) return (true, null);
    final agents = ref.read(agentsProvider).asData?.value;
    if (agents == null) return (false, null);
    final agent = agentById(agents, id);
    if (agent == null || agent.surface != AgentSurface.draw) {
      return (false, null);
    }
    return (true, agent);
  }

  /// [choice] as it is for [agent], when it was left following [followed]:
  /// another agent's skills off and [agent]'s on, or [agent]'s edits since
  /// the last sync applied.
  static SkillChoice _reconciled(
    SkillChoice choice,
    String? followed,
    Agent? agent,
  ) {
    if (agent?.id != followed) {
      final left = choice.withoutAgent();
      return agent == null ? left : left.withAgent(agent.skillIds);
    }
    return agent == null ? choice : choice.followAgent(agent.skillIds);
  }

  void _sync() {
    // A restore wrote Draw's choice: this one is from before it, and the
    // restart reloads the restored one (REG-266).
    if (ref.read(settingsRepoProvider).restored) return;
    final (settled, agent) = _selected();
    if (!settled) return;
    final next = _reconciled(state, _followed, agent);
    if (next == state && agent?.id == _followed) return;
    state = next;
    _followed = agent?.id;
    if (_loaded) _save();
  }

  Future<void> _load() async {
    final version = _version;
    final settings = ref.read(settingsRepoProvider);
    try {
      final raw = await settings.getString(DrawSkillChoice.key);
      if (!ref.mounted) return;
      await ref.read(drawAgentIdProvider.notifier).ready;
      if (!ref.mounted) return;
      await ref.read(agentsProvider.future);
      if (!ref.mounted) return;
      final saved = DrawSkillChoice.fromJson(raw);
      // The user changed the skills while storage was read: theirs wins.
      if (saved != null && version == _version) {
        state = saved.skills;
        _followed = saved.agentId;
      }
      _loaded = true;
      _sync();
      if (_encode() != raw) _save();
    } catch (error, stack) {
      _loaded = true;
      AppLog.error('draw', 'skills load failed', error, stack);
    }
  }

  String _encode() => DrawSkillChoice(state, _followed).toJson();

  void _save() {
    final value = _encode();
    final settings = ref.read(settingsRepoProvider);
    final next = _inflight.then(
      (_) => settings.setString(DrawSkillChoice.key, value),
    );
    _inflight = next.then(
      (_) {},
      onError: (Object error, StackTrace stack) =>
          AppLog.error('draw', 'skills save failed', error, stack),
    );
  }

  /// Turns skill [skillId] on or off in Draw (the Skills sheet).
  void setSkill(String skillId, bool on) {
    _version++;
    state = state.toggled(skillId, on);
    _save();
  }

  /// The Skills sheet's Reset to agent: turns the Draw agent's skills that
  /// are still in the library back on and leaves the user's own alone.
  void resetToAgent() {
    final agent = _selected().$2;
    if (agent == null) return;
    _version++;
    state = state.withAgent(
      agentSkillsInLibrary(ref.read(agentLibraryProvider), agent),
    );
    _save();
  }
}

final drawSkillsProvider = NotifierProvider<DrawSkillsNotifier, SkillChoice>(
  DrawSkillsNotifier.new,
);
