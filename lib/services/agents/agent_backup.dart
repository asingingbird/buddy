import 'dart:convert';

import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import 'agent_loader.dart';
import 'agent_schema.dart';

/// A library skill an incoming one clashes with: same name (ignoring case),
/// different content (design §8).
class SkillConflict {
  const SkillConflict(this.mine, this.theirs);
  final Skill mine;
  final Skill theirs;

  /// The key a choice is recorded under.
  String get key => mine.name.trim().toLowerCase();
}

/// Answers a set of conflicts: lower-cased name → choice. A missing answer
/// keeps the user's own skill.
typedef SkillConflictResolver =
    Future<Map<String, SkillConflictChoice>> Function(
      List<SkillConflict> conflicts,
    );

/// An agent as a backup entry: every field, including the surface, the draw
/// prefix and the model pin (the backup also carries the providers it
/// names), so a restore brings it back exactly.
Map<String, Object?> agentToBackupJson(Agent a) => {
  'id': a.id,
  'name': a.name,
  'surface': a.surface.name,
  'systemPrompt': a.systemPrompt,
  'promptPrefix': a.promptPrefix,
  'modelRef': a.modelRef,
  'sortOrder': a.sortOrder,
  'createdAt': a.createdAt?.millisecondsSinceEpoch,
  'updatedAt': a.updatedAt?.millisecondsSinceEpoch,
  'avatar': a.avatar,
  'description': a.description,
  'settings': a.settings.toJson(),
  'origin': a.origin.name,
  'skillIds': a.skillIds,
};

Agent agentFromBackupJson(Map<String, Object?> j, List<String> skillIds) {
  return Agent(
    id: j['id']! as String,
    name: j['name'] as String? ?? '',
    surface:
        AgentSurface.parse(j['surface'] as String? ?? '') ?? AgentSurface.chat,
    systemPrompt: j['systemPrompt'] as String? ?? '',
    promptPrefix: j['promptPrefix'] as String? ?? '',
    modelRef: j['modelRef'] as String?,
    sortOrder: (j['sortOrder'] as num?)?.toInt() ?? 0,
    // A time a DateTime cannot hold is dropped, as an import's (AGT-58).
    createdAt: dateTimeOrNull(j['createdAt']),
    updatedAt: dateTimeOrNull(j['updatedAt']),
    avatar: j['avatar'] as String? ?? '',
    description: j['description'] as String? ?? '',
    settings: AgentSettings.fromJson(j['settings']),
    origin: AgentOrigin.parse(j['origin'] as String?),
    skillIds: skillIds,
  );
}

/// The agents and skills as they stood before a restore wrote any, so its
/// summary counts only what it added or changed: Replace deletes them all
/// before writing the backup's back, and a large backup writes skills and
/// agents in separate chunks. Each agent and skill counts once.
class AgentRestoreBaseline {
  AgentRestoreBaseline._(this._agents, this._skills);

  static Future<AgentRestoreBaseline> read(AgentRepo repo) async =>
      AgentRestoreBaseline._(
        {for (final a in await repo.all()) a.id: _agentContent(a)},
        {for (final s in await repo.allSkills()) s.id: s},
      );

  final Map<String, String> _agents;
  final Map<String, Skill> _skills;
  final _counted = <String>{};

  /// An agent's backup entry without its timestamps, which a write restamps.
  static String _agentContent(Agent a) => jsonEncode({
    ...agentToBackupJson(a),
    'createdAt': null,
    'updatedAt': null,
  });

  bool _agentChanged(Agent saved) =>
      _agents[saved.id] != _agentContent(saved) &&
      _counted.add('agent:${saved.id}');

  bool _skillChanged(Skill saved) {
    final before = _skills[saved.id];
    return (before == null || !before.sameContentAs(saved)) &&
        _counted.add('skill:${saved.id}');
  }
}

/// An agent or skill a restore left out: its [field] (`name`,
/// `description`, `avatar` or `instructions`) holds a character too complex
/// to display safely, which no way in saves (owner, 2026-11-19, too-complex
/// characters: reject at every way in; just those items).
class AgentRestoreRefusal {
  const AgentRestoreRefusal({required this.name, required this.field});

  /// The item's name as backed up; a screen draws it with [drawableName].
  final String name;
  final String field;
}

/// The first of [fields] (field → text) holding a character too complex to
/// display safely, or null.
String? _tooComplexField(Map<String, String> fields) => fields.entries
    .where((e) => hasOversizedCharacter(e.value))
    .map((e) => e.key)
    .firstOrNull;

/// A parsed backup `agents` section. Parsing never writes, so a malformed
/// file is refused before anything is touched.
class AgentBackup {
  AgentBackup._(this.agents, this.skills);

  final List<Map<String, Object?>> agents;

  /// Backup skill id → the skill as it was backed up.
  final Map<String, Skill> skills;

  /// The agents and skills the restore left out, as it went: each holds a
  /// character too complex to display safely, so it is never written.
  final refused = <AgentRestoreRefusal>[];

  static AgentBackup? parse(Object? section) {
    if (section is! Map) return null;
    final agents = <Map<String, Object?>>[];
    for (final a in section['agents'] as List? ?? const []) {
      final m = (a as Map).cast<String, Object?>();
      if (m['id'] is! String) throw const FormatException('Invalid agent');
      agents.add(m);
    }
    final skills = <String, Skill>{};
    final legacyTools = <String, Object?>{};
    for (final s in section['skills'] as List? ?? const []) {
      final m = (s as Map).cast<String, Object?>();
      final id = m['id'];
      if (id is! String) throw const FormatException('Invalid skill');
      final created = m['createdAt'];
      if (m['format'] != AgentSchema.skillFormat) legacyTools[id] = m['tools'];
      final current = m['format'] == AgentSchema.skillFormat
          ? m
          : m.containsKey('format')
          ? AgentSchema.upgradeLegacy(m)
          : AgentSchema.upgradeLegacySkillBody(m);
      skills[id] = AgentSchema.parseSkill(current).toSkill(
        id: id,
        origin: AgentOrigin.parse(m['origin'] as String?),
        base: created is num
            ? Skill(
                id: id,
                name: '',
                origin: AgentOrigin.parse(m['origin'] as String?),
                // Dropped when a DateTime cannot hold it (AGT-58).
                createdAt: dateTimeOrNull(created),
                updatedAt: dateTimeOrNull(m['updatedAt']),
              )
            : null,
      );
    }
    for (var i = 0; i < agents.length; i++) {
      final agent = agents[i];
      final surface =
          AgentSurface.parse(agent['surface'] as String? ?? '') ??
          AgentSurface.chat;
      final settings = AgentSchema.inheritLegacyWeb(
        agent['settings'],
        enabled:
            surface == AgentSurface.chat &&
            (agent['skillIds'] as List? ?? const []).any(
              (id) => AgentSchema.legacyWebEnabled(legacyTools[id]),
            ),
      );
      agents[i] = {...agent, 'settings': settings};
    }
    return AgentBackup._(agents, skills);
  }

  /// The field of [s] holding a character too complex to display safely,
  /// or null: such a skill is never written (owner, 2026-11-19, too-complex
  /// characters: reject at every way in; just those items).
  static String? _refusedSkill(Skill s) => _tooComplexField({
    'name': s.name,
    'description': s.description,
    if (!s.avatar.trim().startsWith('file:')) 'avatar': s.avatar,
    'instructions': s.instructions,
  });

  /// As [_refusedSkill], for an agent: its prompt prefix is said as its
  /// instructions, as the checker says a Draw file's.
  static String? _refusedAgent(Agent a) => switch (_tooComplexField({
    'name': a.name,
    'description': a.description,
    if (!a.avatar.trim().startsWith('file:')) 'avatar': a.avatar,
    'instructions': a.systemPrompt,
    'promptPrefix': a.promptPrefix,
  })) {
    'promptPrefix' => 'instructions',
    final field => field,
  };

  /// Whether [a] and [b] hold the same agent, times and order aside.
  static bool _sameContent(Agent a, Agent b) {
    Map<String, Object?> content(Agent x) => agentToBackupJson(x)
      ..remove('createdAt')
      ..remove('updatedAt')
      ..remove('sortOrder');
    return jsonEncode(content(a)) == jsonEncode(content(b));
  }

  /// The skills a MERGE would ask about: same name as a library skill,
  /// different content.
  List<SkillConflict> conflictsWith(List<Skill> library) {
    final out = <SkillConflict>[];
    final seen = <String>{};
    for (final theirs in skills.values) {
      // One the restore would leave out is never asked about.
      if (_refusedSkill(theirs) != null) continue;
      final key = theirs.name.trim().toLowerCase();
      final mine = library
          .where((s) => s.name.trim().toLowerCase() == key)
          .firstOrNull;
      if (mine == null || !seen.add(key)) continue;
      if (!mine.sameContentAs(theirs.copyWith())) {
        out.add(SkillConflict(mine, theirs));
      }
    }
    return out;
  }

  /// Writes the section. [replace] first deletes every agent and skill and
  /// restores the backup's as they are; otherwise skills merge by name, with
  /// [choices] deciding clashes (default: keep mine). Agents are written by
  /// id. Everything goes through the loader, so each overwrite records a
  /// revision.
  ///
  /// Returns how many agents and skills it added or changed, compared with
  /// [baseline] (read here, before any delete, when null), and how backup
  /// skill ids map to library ids, so the caller can remap other references
  /// to skills (Workshop session targets).
  Future<(int, int, Map<String, String>)> restoreMapped(
    AgentRepo repo, {
    required bool replace,
    Map<String, SkillConflictChoice> choices = const {},
    AgentRestoreBaseline? baseline,
  }) async {
    final idMap = <String, String>{};
    final counts = await _restore(
      repo,
      replace: replace,
      choices: choices,
      idMap: idMap,
      baseline: baseline ?? await AgentRestoreBaseline.read(repo),
    );
    return (counts.$1, counts.$2, idMap);
  }

  Future<(int, int)> _restore(
    AgentRepo repo, {
    required bool replace,
    required Map<String, SkillConflictChoice> choices,
    required Map<String, String> idMap,
    required AgentRestoreBaseline baseline,
  }) async {
    final loader = AgentLoader(repo);
    if (replace) {
      for (final a in await repo.all()) {
        await repo.delete(a.id);
      }
      for (final s in await repo.allSkills()) {
        await repo.deleteSkill(s.id);
      }
    }
    final library = await repo.allSkills();
    final usedIds = {for (final s in library) s.id};
    var skillCount = 0;
    for (final entry in skills.entries) {
      final theirs = entry.value;
      // Left out where it would be written: an agent's link to it is then
      // dropped, as for a missing skill. One a library skill of its name
      // stands for is kept as that skill, as before.
      final refusal = _refusedSkill(theirs);
      final key = theirs.name.trim().toLowerCase();
      final mine = library
          .where((s) => s.name.trim().toLowerCase() == key)
          .firstOrNull;
      if (mine != null) {
        idMap[entry.key] = mine.id;
        if (refusal != null) {
          if (!mine.sameContentAs(theirs)) {
            refused.add(AgentRestoreRefusal(name: theirs.name, field: refusal));
          }
          continue;
        }
        if (!mine.sameContentAs(theirs) &&
            choices[key] == SkillConflictChoice.useImported) {
          final skill = theirs.withId(mine.id, mine);
          await _saveSkill(loader, repo, skill);
          if (baseline._skillChanged(skill)) skillCount++;
        }
        continue;
      }
      if (refusal != null) {
        refused.add(AgentRestoreRefusal(name: theirs.name, field: refusal));
        continue;
      }
      final id = usedIds.add(entry.key) ? entry.key : loader.newId('sk');
      usedIds.add(id);
      final skill = theirs.withId(id, null);
      await _saveSkill(loader, repo, skill);
      library.add(skill);
      idMap[entry.key] = id;
      if (baseline._skillChanged(skill)) skillCount++;
    }
    var agentCount = 0;
    for (final raw in agents) {
      final ids = [
        for (final id in (raw['skillIds'] as List? ?? const []))
          if (id is String && idMap[id] != null) idMap[id]!,
      ];
      final agent = agentFromBackupJson(raw, ids);
      if (_refusedAgent(agent) case final field?) {
        // Said unless this device already has it as it is.
        final existing = await repo.byId(agent.id);
        if (existing == null || !_sameContent(existing, agent)) {
          refused.add(AgentRestoreRefusal(name: agent.name, field: field));
        }
        continue;
      }
      await _saveAgent(loader, repo, agent);
      final saved = await repo.byId(agent.id);
      if (saved != null && baseline._agentChanged(saved)) agentCount++;
    }
    return (agentCount, skillCount);
  }

  /// The user's own data is never dropped for failing a FORMAT rule added
  /// later (an old agent with a 70-character name): the loader is tried
  /// first, and when it refuses, the row is written as it is — but only after
  /// anything UNSAFE is stripped (tools and settings this build does not
  /// know, which could switch on a capability), and after the version it
  /// replaces is kept as a revision, so the overwrite stays undoable.
  Future<void> _saveSkill(AgentLoader loader, AgentRepo repo, Skill s) async {
    try {
      await loader.saveSkill(s, source: RevisionSource.restore);
    } on AgentLoadException catch (e) {
      AppLog.warn('agents', 'backup skill kept as is: ${e.issues.length}');
      await repo.transaction(() async {
        final existing = await repo.skillById(s.id);
        if (existing != null) {
          await repo.addRevision(
            AgentRevision(
              id: loader.newId('rv'),
              targetType: 'skill',
              targetId: s.id,
              snapshot: jsonEncode(AgentSchema.emitSkill(existing)),
              source: RevisionSource.restore.name,
              createdAt: DateTime.now(),
            ),
          );
        }
        await repo.upsertSkill(s);
      });
    }
  }

  Future<void> _saveAgent(AgentLoader loader, AgentRepo repo, Agent a) async {
    try {
      await loader.saveAgent(a, source: RevisionSource.restore);
    } on AgentLoadException catch (e) {
      AppLog.warn('agents', 'backup agent kept as is: ${e.issues.length}');
      await repo.transaction(() async {
        final existing = await repo.byId(a.id);
        if (existing != null) {
          await repo.addRevision(
            AgentRevision(
              id: loader.newId('rv'),
              targetType: 'agent',
              targetId: a.id,
              snapshot: jsonEncode(AgentLoader.revisionSnapshot(existing)),
              source: RevisionSource.restore.name,
              createdAt: DateTime.now(),
            ),
          );
        }
        final s = a.settings;
        await repo.upsert(
          a.copyWith(
            // One line, as the loader saves it (AGT-57.1 A).
            description: Skill.foldDescription(a.description),
            settings: AgentSettings(
              temperature: s.temperature,
              temperatureSet: s.temperatureSet,
              reasoningEffort: s.reasoningEffort,
              reasoningEffortSet: s.reasoningEffortSet,
              // Tool servers travel with agents in device backups (§8).
              tools: {
                for (final e in s.tools.entries)
                  if (AgentToolIds.all.contains(e.key) ||
                      AgentToolIds.mcpServerId(e.key) != null)
                    e.key: e.value,
              },
              draw: s.draw,
            ),
          ),
        );
      });
    }
  }
}

extension on Skill {
  Skill withId(String id, Skill? base) => Skill(
    id: id,
    name: name,
    avatar: avatar,
    description: description,
    instructions: instructions,
    origin: base?.origin ?? origin,
    createdAt: base?.createdAt ?? createdAt,
    updatedAt: base?.updatedAt ?? updatedAt,
  );
}
