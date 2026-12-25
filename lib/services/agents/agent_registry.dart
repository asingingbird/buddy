import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../notification/durable_removal.dart';
import '../settings/app_localizations_provider.dart';
import 'agent_composer.dart';
import 'agent_loader.dart';

/// A consistent view of the user's agents and skill library.
class AgentLibrary {
  const AgentLibrary({this.agents = const [], this.skills = const []});

  /// Agents in the user's order.
  final List<Agent> agents;

  /// The skill library, oldest first.
  final List<Skill> skills;

  static const empty = AgentLibrary();

  Map<String, Skill> get skillsById => {for (final s in skills) s.id: s};

  Agent? agent(String? id) =>
      id == null ? null : agents.where((a) => a.id == id).firstOrNull;

  Skill? skill(String? id) =>
      id == null ? null : skills.where((s) => s.id == id).firstOrNull;

  /// The skills [agent] has, resolved and in its order.
  List<Skill> skillsOf(Agent agent) =>
      AgentComposer.skillsOf(agent, skillsById);

  /// The agents that have [skillId], in list order.
  List<Agent> agentsUsing(String skillId) => [
    for (final a in agents)
      if (a.skillIds.contains(skillId)) a,
  ];
}

/// [agent]'s skills that are still in [library], in its order: the skills
/// Chat, the Workshop and Draw list as the agent's and turn on with it, and
/// what their Skills row's from-agent mark follows (owner, 2026-11-16,
/// UNC-348). A skill deleted while its Undo is offered is already gone from
/// the library though the agent still links it.
List<String> agentSkillsInLibrary(AgentLibrary library, Agent agent) {
  final skills = library.skillsById;
  return [
    for (final id in agent.skillIds)
      if (skills.containsKey(id)) id,
  ];
}

/// The live view of agents and skills that every screen and every chat turn
/// reads (design §7.7, live reload).
///
/// Rebuilt from the database after every committed change to the agents,
/// skills or links tables, whoever made it — an editor, a Workshop Apply, an
/// import, a restore — so lists, pickers and the next turn all see the new
/// definition without a restart.
class AgentRegistry extends AsyncNotifier<AgentLibrary> {
  /// Captured in [build]: a reload can still be in flight when the provider
  /// is disposed, and a disposed Ref cannot be read.
  late AgentRepo _repo;
  final _removedAgents = <String>{};
  late final Set<String> _removedSkills = ref.read(
    pendingSkillRemovalsProvider,
  );
  bool isPendingAgent(String id) => _removedAgents.contains(id);

  /// The Undo windows of [_removedSkills], by id, with each skill's name: a
  /// skill saved under that name meanwhile (the skill editor, a Workshop
  /// Apply) closes the window, so the removal commits then, as when a newer
  /// toast replaces the Undo one, and Undo can't bring back a second skill of
  /// that name.
  final _skillUndoWindows = <String, ({String name, Completer<void> close})>{};

  static String _nameKey(Skill skill) => skill.name.trim().toLowerCase();

  /// Hides agent [id] at once and deletes it when the shared eight-second
  /// Undo closes, as Settings' Delete does; Undo brings it back and calls
  /// [onRestore]. With [skills], those skills go with it under the same
  /// Undo: a Workshop deletion of an agent takes the skills it brought
  /// (owner, 2026-11-20, UNDO-AI.2 A). Each of them keeps an Undo window by
  /// its name, as [removeSkill]'s does: a skill saved under one of their
  /// names meanwhile commits the whole removal (AGT-56 line 2).
  void removeAgent(
    String id, {
    List<String> skills = const [],
    void Function()? onRestore,
  }) {
    if (!_removedAgents.add(id)) return;
    final lib = state.value ?? AgentLibrary.empty;
    final along = [
      for (final s in skills)
        if (_removedSkills.add(s)) s,
    ];
    final close = Completer<void>();
    for (final skillId in along) {
      if (lib.skill(skillId) case final skill?) {
        final name = _nameKey(skill);
        // A skill that keeps the name already isn't one saved meanwhile.
        if (!lib.skills.any(
          (s) => !along.contains(s.id) && _nameKey(s) == name,
        )) {
          _skillUndoWindows[skillId] = (name: name, close: close);
        }
      }
    }
    state = AsyncData(
      AgentLibrary(
        agents: lib.agents.where((a) => a.id != id).toList(),
        skills: lib.skills.where((s) => !along.contains(s.id)).toList(),
      ),
    );
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: ref.read(appLocalizationsProvider).historyItemDeleted,
        failureMessage: ref.read(appLocalizationsProvider).removalAgentFailed,
        closeWhen: close.future,
        restore: () {
          for (final s in along) {
            _skillUndoWindows.remove(s);
          }
          _removedAgents.remove(id);
          _removedSkills.removeAll(along);
          unawaited(refresh());
          onRestore?.call();
        },
        commit: () async {
          for (final s in along) {
            _skillUndoWindows.remove(s);
          }
          await ref.read(agentLoaderProvider).deleteAgent(id);
          for (final s in along) {
            await ref.read(agentLoaderProvider).deleteSkill(s);
          }
          _removedAgents.remove(id);
          _removedSkills.removeAll(along);
          await refresh();
        },
      ),
    );
  }

  /// Hides skill [id] at once and deletes it when the shared eight-second
  /// Undo closes; Undo brings it back and calls [onRestore].
  void removeSkill(String id, {void Function()? onRestore}) {
    if (!_removedSkills.add(id)) return;
    final lib = state.value ?? AgentLibrary.empty;
    final close = Completer<void>();
    if (lib.skill(id) case final skill?) {
      final name = _nameKey(skill);
      // A skill that has the name already isn't one saved meanwhile.
      if (!lib.skills.any((s) => s.id != id && _nameKey(s) == name)) {
        _skillUndoWindows[id] = (name: name, close: close);
      }
    }
    state = AsyncData(
      AgentLibrary(
        agents: lib.agents,
        skills: lib.skills.where((s) => s.id != id).toList(),
      ),
    );
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: ref.read(appLocalizationsProvider).historyItemDeleted,
        failureMessage: ref.read(appLocalizationsProvider).removalSkillFailed,
        closeWhen: close.future,
        restore: () {
          _skillUndoWindows.remove(id);
          _removedSkills.remove(id);
          unawaited(refresh());
          onRestore?.call();
        },
        commit: () async {
          _skillUndoWindows.remove(id);
          await ref.read(agentLoaderProvider).deleteSkill(id);
          _removedSkills.remove(id);
          await refresh();
        },
      ),
    );
  }

  /// Publishes [lib] and closes the Undo window of each removed skill whose
  /// name it now has.
  void _publish(AgentLibrary lib) {
    state = AsyncData(lib);
    if (_skillUndoWindows.isEmpty) return;
    final names = {for (final s in lib.skills) _nameKey(s)};
    for (final window in _skillUndoWindows.values) {
      if (names.contains(window.name) && !window.close.isCompleted) {
        window.close.complete();
      }
    }
  }

  @override
  Future<AgentLibrary> build() async {
    _repo = ref.read(agentRepoProvider);
    await _repo.purgeOrphanedSkillRevisions();
    if (!ref.mounted) return AgentLibrary.empty;
    final sub = _repo.watchChanges().listen((_) => unawaited(_reload()));
    ref.onDispose(sub.cancel);
    return _read();
  }

  Future<AgentLibrary> _read() async => AgentLibrary(
    agents: (await _repo.all())
        .where((a) => !_removedAgents.contains(a.id))
        .toList(),
    skills: (await _repo.allSkills())
        .where((s) => !_removedSkills.contains(s.id))
        .toList(),
  );

  /// Coalesces bursts (a transaction touching three tables fires three
  /// updates) into one read, and never lets an older read land after a newer
  /// one.
  int _generation = 0;
  Future<void> _reload() async {
    final gen = ++_generation;
    await Future<void>.value();
    if (gen != _generation || !ref.mounted) return;
    final AgentLibrary lib;
    try {
      lib = await _read();
    } on Object catch (e, s) {
      // A read that fails after disposal (the database closed under a
      // pending reload at shutdown) has nobody to report to; one that fails
      // while live is a real error and is logged.
      if (ref.mounted) AppLog.error('agents', 'registry reload failed', e, s);
      return;
    }
    if (gen != _generation || !ref.mounted) return;
    _publish(lib);
  }

  /// Reads the store now, for a caller that must see its own write before it
  /// returns (a save followed by navigation).
  Future<void> refresh() async {
    if (!ref.mounted) return;
    ++_generation;
    while (ref.mounted) {
      final gen = _generation;
      final lib = await _read();
      if (!ref.mounted) return;
      // A committed-change notification may arrive while this explicit read
      // is in flight. Retry instead of returning with the old published view.
      // Do not bump the generation on retry: concurrent refresh callers must
      // not keep invalidating one another's reads.
      if (gen != _generation) continue;
      _publish(lib);
      return;
    }
  }
}

final agentRegistryProvider =
    AsyncNotifierProvider<AgentRegistry, AgentLibrary>(AgentRegistry.new);

/// The current library, or empty while it is first loading.
final agentLibraryProvider = Provider<AgentLibrary>(
  (ref) => ref.watch(agentRegistryProvider).asData?.value ?? AgentLibrary.empty,
);

/// Skills removed while their Undo toast is open. They stay stored, so the
/// agents that have them keep them until the removal commits, but they are
/// gone from the library, so the loader finds none of them by name: an
/// agent imported meanwhile, a Workshop proposal or a new skill gets a skill
/// of its own rather than one about to be deleted.
final pendingSkillRemovalsProvider = Provider<Set<String>>((ref) => {});

final agentLoaderProvider = Provider<AgentLoader>(
  (ref) => AgentLoader(
    ref.watch(agentRepoProvider),
    removingSkills: ref.watch(pendingSkillRemovalsProvider),
    mcpServers: ref.watch(mcpServerRepoProvider),
  ),
);
