import 'dart:async';

import 'package:characters/characters.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../services/agents/agent_checker.dart';
import '../../services/agents/agent_loader.dart';
import '../../services/agents/agent_registry.dart';
import '../draw/draw_controller.dart';
import '../providers/providers_controller.dart';

/// Every user-authored agent, ordered as the user arranged them.
///
/// The list is the single source of truth for "does this agent id still name
/// something": both surface selections resolve against it, so a deleted agent
/// cannot leave a screen pointing at an instruction that no longer exists.
///
/// It mirrors [agentRegistryProvider], so a change from ANY writer (an editor,
/// a Workshop Apply, an import, a restore) reaches every screen without a
/// restart. Its own writes go through [AgentLoader], the one code path that
/// checks a change and records a revision before saving it.
class AgentsNotifier extends AsyncNotifier<List<Agent>> {
  AgentRepo get _repo => ref.read(agentRepoProvider);
  AgentLoader get _loader => ref.read(agentLoaderProvider);

  /// Mutation serialization. Without it a create parked on its await can land
  /// AFTER a later delete, and storage then disagrees with the user's last
  /// action.
  Future<void> _inflight = Future.value();

  @override
  Future<List<Agent>> build() async {
    // Listened, not watched: a watch would REBUILD this notifier on every
    // registry change, dropping it back to loading — and a reader that looks
    // at `.asData` in that gap sees no agents at all.
    ref.listen(agentRegistryProvider, (_, next) {
      final lib = next.asData?.value;
      if (lib != null) state = AsyncData(lib.agents);
    });
    return _repo.all();
  }

  Future<void> _mutate(Future<void> Function() write) {
    final next = _inflight.then((_) async {
      await write();
      // The caller sees its own write when this returns, not a frame later.
      final rows = await _repo.all();
      if (ref.mounted) state = AsyncData(rows);
      await ref.read(agentRegistryProvider.notifier).refresh();
    });
    _inflight = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Saves [agent] through the loader: checked, with the previous version
  /// kept as a revision. Throws [AgentLoadException] when the check fails.
  Future<void> save(
    Agent agent, {
    RevisionSource source = RevisionSource.manual,
    String note = '',
  }) => _mutate(() => _loader.saveAgent(agent, source: source, note: note));

  Future<void> delete(String id) async {
    await _inflight;
    ref.read(agentRegistryProvider.notifier).removeAgent(id);
  }

  Future<void> duplicate(Agent agent, String Function(String) copyName) => save(
    Agent(
      id: _loader.newId('ag'),
      name: copyName(
        agent.name.characters
            .take(
              (AgentChecker.maxNameLength - copyName('').characters.length)
                  .clamp(0, AgentChecker.maxNameLength),
            )
            .toString(),
      ),
      surface: agent.surface,
      systemPrompt: agent.systemPrompt,
      promptPrefix: agent.promptPrefix,
      modelRef: agent.modelRef,
      avatar: agent.avatar,
      description: agent.description,
      settings: agent.settings,
      skillIds: agent.skillIds,
    ),
  );

  Future<void> reorder(List<String> idsInOrder) =>
      _mutate(() => _repo.reorder(idsInOrder));
}

final agentsProvider = AsyncNotifierProvider<AgentsNotifier, List<Agent>>(
  AgentsNotifier.new,
);

/// The agents selectable on one surface. Chat never offers a Draw agent: its
/// instruction travels by a mechanism the other surface does not have.
final agentsForSurfaceProvider = Provider.family<List<Agent>, AgentSurface>((
  ref,
  surface,
) {
  final all = ref.watch(agentsProvider).asData?.value ?? const <Agent>[];
  return [
    for (final a in all)
      if (a.surface == surface) a,
  ];
});

/// Resolves an agent id against the live store. Null means no surface can act
/// on this id — callers REPAIR (clear the selection) rather than pretend.
Agent? agentById(List<Agent> agents, String? id) {
  if (id == null) return null;
  return agents.where((a) => a.id == id).firstOrNull;
}

/// The Draw surface's selected agent id.
///
/// Draw has no session row to hang a selection on (Chat persists its choice in
/// `sessions.agentId`), so the canvas keeps a single global selection — the
/// same way Draw already persists aspect/size/quality.
class DrawAgentIdNotifier extends Notifier<String?> {
  static const _key = 'draw.agentId';

  /// Generation counter: bumped by every mutation, so an async load that read
  /// storage BEFORE the mutation can never apply its stale result after it.
  int _version = 0;
  Future<void> _inflight = Future.value();
  Future<void> ready = Future.value();

  @override
  String? build() {
    // Reactive repair: when the agent list changes (one was deleted, or its
    // surface was switched to chat), a selection naming something that is gone
    // is cleared instead of silently applying nothing.
    ref.listen(agentsProvider, (previous, next) {
      final agents = next.asData?.value;
      final id = state;
      if (agents == null || id == null) return;
      // A restore wrote the Draw agent and its model: this selection is from
      // before it, and the restart reloads the restored one (REG-266).
      if (ref.read(settingsRepoProvider).restored) return;
      final live = agentById(agents, id);
      if (live == null &&
          ref.read(agentRegistryProvider.notifier).isPendingAgent(id)) {
        return;
      }
      if (live == null || live.surface != AgentSurface.draw) {
        _version++;
        state = null;
        unawaited(ref.read(settingsRepoProvider).remove(_key));
      } else if (previous?.hasValue == true &&
          agentById(previous!.asData!.value, id)?.modelRef != live.modelRef) {
        unawaited(_applyPin(live));
      }
    });
    ready = _load();
    return null;
  }

  Future<void> _load() async {
    final version = _version;
    final stored = await ref.read(settingsRepoProvider).getString(_key);
    if (stored == null || stored.isEmpty) return;
    // A mutation landed while storage was being read: the user's later choice
    // wins over what was on disk before it.
    if (version != _version || !ref.mounted) return;
    final agents = await ref.read(agentsProvider.future);
    if (version != _version || !ref.mounted) return;
    final live = agentById(agents, stored);
    if (live == null || live.surface != AgentSurface.draw) {
      await ref.read(settingsRepoProvider).remove(_key);
      return;
    }
    state = stored;
  }

  Future<void> set(String? id) {
    _version++;
    state = id;
    final agent = agentById(ref.read(agentsProvider).asData?.value ?? [], id);
    final modelsReady =
        agent == null ||
        ref.read(providersControllerProvider) is AsyncData<ProvidersState>;
    final applied = agent == null ? Future<void>.value() : _applyPin(agent);
    final next = _inflight.then((_) async {
      final settings = ref.read(settingsRepoProvider);
      if (id == null || id.isEmpty) {
        await settings.remove(_key);
      } else {
        await settings.setString(_key, id);
      }
    });
    _inflight = next.then((_) {}, onError: (_) {});
    // Persist the selection immediately while model discovery is pending;
    // the guarded pin/default application finishes when that list is ready.
    if (agent == null || !modelsReady) {
      unawaited(applied);
      return next;
    }
    return Future.wait([next, applied]).then((_) {});
  }

  Future<void> _applyPin(Agent agent) async {
    if (agent.surface != AgentSurface.draw) return;
    final version = _version;
    try {
      await ref.read(providersControllerProvider.future);
      if (!ref.mounted || version != _version || state != agent.id) return;
      await ref.read(drawControllerProvider.notifier).applyAgentSettings(agent);
    } catch (error) {
      AppLog.warn('draw', 'agent defaults not applied: $error');
    }
  }
}

final drawAgentIdProvider = NotifierProvider<DrawAgentIdNotifier, String?>(
  DrawAgentIdNotifier.new,
);
