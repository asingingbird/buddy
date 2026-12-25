import 'dart:convert';

import 'agent_repo.dart';

/// The skills turned on in one chat or Workshop conversation (AGENT_DESIGN
/// §4.1): [on], and which of them came from its agent ([fromAgent], always a
/// subset of [on]). The user's own skills and the agent's coexist: picking an
/// agent adds its skills, leaving another agent turns off only those that
/// came from it.
///
/// [agentSkills] is the agent's own skill list when the choice last followed
/// it, so a conversation reopened after its agent was edited can follow the
/// edit as an open one does ([followAgent]).
///
/// Ids are kept as chosen; one that no longer names a skill is skipped when
/// the choice is read against the library ([ordered]), so a deleted skill
/// drops out of every conversation.
class SkillChoice {
  const SkillChoice({
    this.on = const {},
    this.fromAgent = const {},
    this.agentSkills,
  });

  static const none = SkillChoice();

  final Set<String> on;
  final Set<String> fromAgent;

  /// The agent's skills at the last sync, or null with no agent followed.
  final List<String>? agentSkills;

  bool get isEmpty => on.isEmpty;

  /// An agent with [skills] is picked, or Reset to agent: each of its skills
  /// is turned on; skills already on stay on, and stay the user's.
  SkillChoice withAgent(Iterable<String> skills) => SkillChoice(
    on: {...on, ...skills},
    fromAgent: {
      ...fromAgent,
      for (final id in skills)
        if (!on.contains(id)) id,
    },
    agentSkills: List.unmodifiable(skills),
  );

  /// The agent is left (another one or none is picked, or it was deleted):
  /// the skills that came from it are turned off; the user's own stay on.
  SkillChoice withoutAgent() => SkillChoice(
    on: {
      for (final id in on)
        if (!fromAgent.contains(id)) id,
    },
  );

  /// The agent's own skills were edited from [before] to [after]: one it no
  /// longer has turns off if it came from it; one it gained turns on. The
  /// rest are left as the user has them.
  SkillChoice agentChanged(Iterable<String> before, Iterable<String> after) {
    final now = after.toSet();
    final had = before.toSet();
    final gone = had.difference(now);
    return SkillChoice(
          on: {
            for (final id in on)
              if (!(gone.contains(id) && fromAgent.contains(id))) id,
          },
          fromAgent: fromAgent.difference(gone),
        )
        .withAgent([
          for (final id in after)
            if (!had.contains(id)) id,
        ])
        ._following(after);
  }

  /// Follows [agent]'s current skills: an edit made since [agentSkills] was
  /// taken applies as [agentChanged] does. A choice saved without that list
  /// only drops the skills that came from the agent and it no longer has.
  SkillChoice followAgent(List<String> agent) {
    final before = agentSkills ?? {...fromAgent, ...agent};
    return agentChanged(before, agent);
  }

  SkillChoice _following(Iterable<String> skills) => SkillChoice(
    on: on,
    fromAgent: fromAgent,
    agentSkills: List.unmodifiable(skills),
  );

  /// The user turns skill [id] on or off. One turned on is the user's own.
  SkillChoice toggled(String id, bool value) => value
      ? SkillChoice(
          on: {...on, id},
          fromAgent: fromAgent,
          agentSkills: agentSkills,
        )
      : SkillChoice(
          on: {...on}..remove(id),
          fromAgent: {...fromAgent}..remove(id),
          agentSkills: agentSkills,
        );

  /// Whether one of [agentSkills] is off, so Reset to agent has something
  /// to turn back on.
  bool lacksAny(Iterable<String> agentSkills) => !on.containsAll(agentSkills);

  /// How many skills are on that [library] still has.
  int countIn(List<Skill> library) =>
      library.where((s) => on.contains(s.id)).length;

  /// The skills to list and send, in the chat's order, each once:
  /// [agentSkills] first (the agent's, in its order), then the rest of
  /// [library] in library order. Pass [onOnly] false for the sheet's list.
  List<Skill> ordered(
    List<Skill> library,
    List<String> agentSkills, {
    bool onOnly = true,
  }) {
    final byId = {for (final s in library) s.id: s};
    final seen = <String>{};
    final out = <Skill>[];
    void add(Skill s) {
      if ((!onOnly || on.contains(s.id)) && seen.add(s.id)) out.add(s);
    }

    for (final id in agentSkills) {
      final s = byId[id];
      if (s != null) add(s);
    }
    library.forEach(add);
    return out;
  }

  /// The stored form: `{"on": [...], "fromAgent": [...], "agentSkills":
  /// [...]}` (the last key only while an agent is followed).
  String toJson() => jsonEncode({
    'on': [...on],
    'fromAgent': [
      for (final id in fromAgent)
        if (on.contains(id)) id,
    ],
    if (agentSkills != null) 'agentSkills': agentSkills,
  });

  /// [toJson]'s value, or null for none or an unreadable one (then the
  /// conversation starts from its agent's skills).
  static SkillChoice? fromJson(String? raw) {
    if (raw == null) return null;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      List<String> ids(Object? list) => [
        if (list is List)
          for (final id in list)
            if (id is String) id,
      ];
      final on = ids(map['on']).toSet();
      return SkillChoice(
        on: on,
        fromAgent: ids(map['fromAgent']).toSet().intersection(on),
        agentSkills: map['agentSkills'] is List
            ? List.unmodifiable(ids(map['agentSkills']))
            : null,
      );
    } on FormatException {
      return null;
    }
  }

  /// This choice with its ids mapped through [map] (a restore that gave
  /// skills new ids).
  SkillChoice remapped(Map<String, String> map) => SkillChoice(
    on: {for (final id in on) map[id] ?? id},
    fromAgent: {for (final id in fromAgent) map[id] ?? id},
    agentSkills: agentSkills == null
        ? null
        : [for (final id in agentSkills!) map[id] ?? id],
  );

  @override
  bool operator ==(Object other) =>
      other is SkillChoice &&
      other.on.length == on.length &&
      other.on.containsAll(on) &&
      other.fromAgent.length == fromAgent.length &&
      other.fromAgent.containsAll(fromAgent) &&
      _sameList(other.agentSkills, agentSkills);

  static bool _sameList(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(on),
    Object.hashAllUnordered(fromAgent),
    agentSkills == null ? null : Object.hashAll(agentSkills!),
  );
}
