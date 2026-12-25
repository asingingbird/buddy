import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/llm/llm_enums.dart' show ReasoningEffort;
import '../db/database.dart' as db;

/// The furthest a [DateTime] reaches either side of the epoch, in
/// milliseconds (100,000,000 days). A time stored past it could not be read
/// back, so no write goes past it and a read clamps to it (AGT-58).
const kMaxDateTimeMilliseconds = 8640000000000000;

/// [value] (milliseconds since the epoch) as a [DateTime], or null when it is
/// not a number a [DateTime] can hold (out of range, or not finite): a time
/// in a file is metadata, dropped rather than failing what reads it.
DateTime? dateTimeOrNull(Object? value) =>
    value is num && value.isFinite && value.abs() <= kMaxDateTimeMilliseconds
    ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
    : null;

/// Which surface an agent can act on.
///
/// Not cosmetic grouping: the two surfaces carry an instruction by different
/// mechanisms (a chat SYSTEM message vs. text prepended to an image prompt),
/// so an agent written for one would silently do nothing on the other.
enum AgentSurface {
  chat,
  draw;

  static AgentSurface? parse(String raw) =>
      AgentSurface.values.where((s) => s.name == raw).firstOrNull;
}

/// Who created an agent or skill. Recorded once, never changed by later edits
/// (revisions record who changed what).
enum AgentOrigin {
  user,
  imported,
  ai;

  static AgentOrigin parse(String? raw) =>
      AgentOrigin.values.where((o) => o.name == raw).firstOrNull ??
      AgentOrigin.user;
}

/// User-facing capabilities. Web expands to both wire tools at turn creation.
/// An `mcp:<serverId>` id turns on a tool server set up on this device
/// (MCP_PLAN §7); it is not in [all], the catalogue a document may name
/// freely.
abstract final class AgentToolIds {
  static const web = 'web';
  static const all = [web];

  static const mcpPrefix = 'mcp:';

  static String mcp(String serverId) => '$mcpPrefix$serverId';

  /// The server id of a well-formed `mcp:<id>` (non-empty id), else null.
  static String? mcpServerId(Object? toolId) =>
      toolId is String &&
          toolId.startsWith(mcpPrefix) &&
          toolId.length > mcpPrefix.length
      ? toolId.substring(mcpPrefix.length)
      : null;

  /// Upgrade only known legacy IDs, preserving malformed/unknown values for
  /// the checker. An explicit current Web value wins, including Off.
  static Object? normalizeTools(Object? raw) {
    const legacy = {'web_search', 'web_fetch'};
    if (raw is List && raw.any(legacy.contains)) {
      final out = <Object?>[];
      for (final value in raw) {
        final id = legacy.contains(value) ? web : value;
        if (id != web || !out.contains(web)) out.add(id);
      }
      return out;
    }
    if (raw is Map && raw.keys.any(legacy.contains)) {
      final values = [
        for (final id in legacy)
          if (raw.containsKey(id)) raw[id],
      ];
      if (values.any((value) => value is! bool)) return raw;
      return <Object?, Object?>{
        for (final entry in raw.entries)
          if (!legacy.contains(entry.key)) entry.key: entry.value,
        if (!raw.containsKey(web)) web: values.any((value) => value == true),
      };
    }
    return raw;
  }

  static Object? normalizeSettings(Object? raw) {
    if (raw is! Map || !raw.containsKey('tools')) return raw;
    final tools = normalizeTools(raw['tools']);
    return identical(tools, raw['tools']) ? raw : {...raw, 'tools': tools};
  }
}

/// Surface-specific defaults. Missing values keep the current selection;
/// explicit null values request the model default.
class AgentSettings {
  const AgentSettings({
    this.temperature,
    this.temperatureSet = false,
    this.reasoningEffort,
    this.reasoningEffortSet = false,
    this.tools = const {},
    this.draw = const {},
  });

  /// The value to apply when [temperatureSet]; null then means "model
  /// default".
  final double? temperature;

  /// Whether the agent defines a temperature at all.
  final bool temperatureSet;

  /// The value to apply when [reasoningEffortSet]; null = model default.
  final ReasoningEffort? reasoningEffort;
  final bool reasoningEffortSet;

  /// Catalogue tool id ([AgentToolIds.all]) or `mcp:<serverId>` → on (true)
  /// or off (false). A tool absent from the map is left as the chat has it.
  final Map<String, bool> tools;

  /// Draw keys: size, aspectRatio, imageSize, quality (String), n (int).
  /// Missing means Keep current; null means Model default.
  final Map<String, Object?> draw;

  static const empty = AgentSettings();

  bool get isEmpty =>
      !temperatureSet && !reasoningEffortSet && tools.isEmpty && draw.isEmpty;

  /// The tool ids this agent turns ON.
  Set<String> get enabledTools => {
    for (final e in tools.entries)
      if (e.value) e.key,
  };

  Map<String, Object?> toJson() => {
    if (temperatureSet) 'temperature': temperature,
    if (reasoningEffortSet) 'reasoningEffort': reasoningEffort?.name,
    if (tools.isNotEmpty)
      'tools': AgentToolIds.normalizeTools({
        for (final id in tools.keys.toList()..sort()) id: tools[id],
      }),
    if (draw.isNotEmpty)
      'draw': {for (final key in draw.keys.toList()..sort()) key: draw[key]},
  };

  /// Lenient: unknown keys and malformed values are ignored, so a row written
  /// by a newer build still loads. Strict validation is the checker's job.
  factory AgentSettings.fromJson(Object? json) {
    if (json is! Map) return empty;
    final rawTemp = json['temperature'];
    final rawEffort = json['reasoningEffort'];
    final rawTools = AgentToolIds.normalizeTools(json['tools']);
    final tools = <String, bool>{};
    if (rawTools is Map) {
      for (final e in rawTools.entries) {
        if (e.key is String && e.value is bool) {
          tools[e.key as String] = e.value as bool;
        }
      }
    } else if (rawTools is List) {
      // Short form: a list of the tools the agent turns on.
      for (final t in rawTools) {
        if (t is String) tools[t] = true;
      }
    }
    return AgentSettings(
      temperatureSet: json.containsKey('temperature'),
      temperature: rawTemp is num ? rawTemp.toDouble() : null,
      reasoningEffortSet: json.containsKey('reasoningEffort'),
      reasoningEffort: rawEffort is String
          ? ReasoningEffort.values.where((e) => e.name == rawEffort).firstOrNull
          : null,
      tools: tools,
      draw: json['draw'] is Map
          ? {
              for (final e in (json['draw'] as Map).entries)
                if (e.key is String &&
                    (e.value == null ||
                        (e.key == 'n' ? e.value is int : e.value is String)))
                  e.key as String: e.value,
            }
          : const {},
    );
  }

  static AgentSettings decode(String raw) {
    try {
      return AgentSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return empty;
    }
  }

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is AgentSettings && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// A user-authored agent: identity, instructions, an optional model pin,
/// settings, and the skills it has.
class Agent {
  const Agent({
    required this.id,
    required this.name,
    required this.surface,
    this.systemPrompt = '',
    this.promptPrefix = '',
    this.modelRef,
    this.sortOrder = 0,
    this.createdAt,
    this.updatedAt,
    this.avatar = '',
    this.description = '',
    this.settings = AgentSettings.empty,
    this.origin = AgentOrigin.user,
    this.skillIds = const [],
  });

  final String id;
  final String name;
  final AgentSurface surface;

  /// Chat: the agent's instructions, the start of the turn's system message.
  final String systemPrompt;

  /// Draw: prepended to the user's prompt.
  final String promptPrefix;

  /// Null keeps the current model; Draw's empty value selects Model default.
  /// A non-empty provider/model reference pins this preset to a model.
  final String? modelRef;
  final int sortOrder;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// An emoji, or `file:<attachmentId>`. Empty shows the name's initial.
  final String avatar;
  final String description;
  final AgentSettings settings;
  final AgentOrigin origin;

  /// The skills this agent has, in the order they were added.
  final List<String> skillIds;

  /// The instruction this agent contributes on its own surface. Reading the
  /// wrong field is the one mistake that makes an agent look configured while
  /// doing nothing, so callers ask for "the instruction" and never pick.
  String get instruction => switch (surface) {
    AgentSurface.chat => systemPrompt,
    AgentSurface.draw => promptPrefix,
  };

  /// Whether this agent carries any instruction at all. A blank one is a
  /// selectable no-op, which is legitimate (a placeholder being written) but
  /// must never produce an empty system message on the wire.
  bool get hasInstruction => instruction.trim().isNotEmpty;

  Agent copyWith({
    String? name,
    AgentSurface? surface,
    String? systemPrompt,
    String? promptPrefix,
    String? modelRef,
    bool clearModelRef = false,
    int? sortOrder,
    String? avatar,
    String? description,
    AgentSettings? settings,
    AgentOrigin? origin,
    List<String>? skillIds,
  }) => Agent(
    id: id,
    name: name ?? this.name,
    surface: surface ?? this.surface,
    systemPrompt: systemPrompt ?? this.systemPrompt,
    promptPrefix: promptPrefix ?? this.promptPrefix,
    modelRef: clearModelRef ? null : (modelRef ?? this.modelRef),
    sortOrder: sortOrder ?? this.sortOrder,
    createdAt: createdAt,
    updatedAt: updatedAt,
    avatar: avatar ?? this.avatar,
    description: description ?? this.description,
    settings: settings ?? this.settings,
    origin: origin ?? this.origin,
    skillIds: skillIds ?? this.skillIds,
  );
}

/// A reusable bundle in the user's skill library.
class Skill {
  const Skill({
    required this.id,
    required this.name,
    this.avatar = '',
    this.description = '',
    this.instructions = '',
    this.origin = AgentOrigin.user,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String avatar;

  /// Shown in the library and pickers; never sent to the model.
  final String description;
  final String instructions;
  final AgentOrigin origin;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Skill copyWith({
    String? name,
    String? avatar,
    String? description,
    String? instructions,
    AgentOrigin? origin,
  }) => Skill(
    id: id,
    name: name ?? this.name,
    avatar: avatar ?? this.avatar,
    description: description ?? this.description,
    instructions: instructions ?? this.instructions,
    origin: origin ?? this.origin,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );

  /// Whether two skills say the same thing (identity ignored). An import
  /// reuses a library skill like this instead of asking which to keep. The
  /// descriptions compare folded, so a skill saved before descriptions were
  /// one line still matches its own Share file or backup.
  bool sameContentAs(Skill other) =>
      name == other.name &&
      avatar == other.avatar &&
      foldDescription(description) == foldDescription(other.description) &&
      instructions == other.instructions;

  /// A skill's description is one line (owner, 2026-11-15): line breaks
  /// become spaces, runs of whitespace one space, ends trimmed. Every skill
  /// made from a document (`SkillDoc.toSkill`: imports, Workshop proposals,
  /// restores), the editor's Save and a Markdown front matter fold it so, so
  /// Share → Import gives back the same skill.
  static String foldDescription(String text) =>
      _isFolded(text) ? text : text.replaceAll(_spaces, ' ').trim();

  static final _spaces = RegExp(r'\s+');

  /// Whether [foldDescription] would leave [text] as it is: no whitespace
  /// but single spaces between other characters. One pass over the code
  /// units, far cheaper than the replace (a 20 MB description: ~1.8 s), so
  /// text already folded once (an import's, in the background) isn't again.
  static bool _isFolded(String text) {
    var space = true; // At the start, a space would be leading.
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (c == 0x20) {
        if (space) return false;
        space = true;
      } else if (c > 0x20 && c < 0x85) {
        space = false;
      } else if (_isOtherSpace(c)) {
        return false;
      } else {
        space = false;
      }
    }
    return !space || text.isEmpty;
  }

  /// The other code units RegExp's `\s` or [String.trim] count as space.
  static bool _isOtherSpace(int c) =>
      (c >= 0x09 && c <= 0x0D) ||
      c == 0x85 ||
      c == 0xA0 ||
      c == 0x1680 ||
      (c >= 0x2000 && c <= 0x200A) ||
      c == 0x2028 ||
      c == 0x2029 ||
      c == 0x202F ||
      c == 0x205F ||
      c == 0x3000 ||
      c == 0xFEFF;
}

/// One saved previous version of an agent or skill.
class AgentRevision {
  const AgentRevision({
    required this.id,
    required this.targetType,
    required this.targetId,
    required this.snapshot,
    required this.source,
    required this.createdAt,
    this.note = '',
  });

  final String id;

  /// `agent` or `skill`.
  final String targetType;
  final String targetId;

  /// The previous version as a versioned agent or Markdown-only skill document.
  final String snapshot;

  /// `manual`, `ai`, `import` or `restore`.
  final String source;
  final String note;
  final DateTime createdAt;
}

/// Raw database access for agents, skills, their links and revisions.
///
/// Every write that changes what an agent IS goes through `AgentLoader`, which
/// checks it, records a revision and runs in one transaction; this class only
/// knows rows.
class AgentRepo {
  AgentRepo(this._db);
  final db.AppDatabase _db;

  /// Revisions kept per target.
  static const revisionsKept = 20;

  /// Runs [action] in one database transaction.
  Future<T> transaction<T>(Future<T> Function() action) =>
      _db.transaction(action);

  Future<List<Agent>> all() async {
    final rows =
        await (_db.select(_db.agents)..orderBy([
              (t) => OrderingTerm.asc(t.sortOrder),
              (t) => OrderingTerm.asc(t.createdAt),
            ]))
            .get();
    final links = await _linksByAgent();
    return [for (final r in rows) _fromRow(r, links[r.id] ?? const [])];
  }

  Future<Agent?> byId(String id) async {
    final row = await (_db.select(
      _db.agents,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return _fromRow(row, await _linksFor(id));
  }

  /// Inserts or updates an agent row and replaces its skill links. [createdAt]
  /// is preserved on update so an edited agent keeps its place in the list,
  /// and [AgentOrigin] keeps recording who created it.
  Future<void> upsert(Agent agent) => _db.transaction(() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = await (_db.select(
      _db.agents,
    )..where((t) => t.id.equals(agent.id))).getSingleOrNull();
    final last = existing == null
        ? await (_db.select(_db.agents)
                ..orderBy([(t) => OrderingTerm.desc(t.sortOrder)])
                ..limit(1))
              .getSingleOrNull()
        : null;
    await _db
        .into(_db.agents)
        .insertOnConflictUpdate(
          db.AgentsCompanion.insert(
            id: agent.id,
            name: agent.name,
            surface: agent.surface.name,
            systemPrompt: Value(agent.systemPrompt),
            promptPrefix: Value(agent.promptPrefix),
            modelRef: Value(agent.modelRef),
            sortOrder: Value(
              existing == null ? (last?.sortOrder ?? -1) + 1 : agent.sortOrder,
            ),
            createdAt:
                existing?.createdAt ??
                agent.createdAt?.millisecondsSinceEpoch ??
                now,
            updatedAt: existing == null
                ? agent.updatedAt?.millisecondsSinceEpoch ?? now
                : _nextUpdatedAt(now, existing.updatedAt),
            avatar: Value(agent.avatar),
            description: Value(agent.description),
            settings: Value(agent.settings.encode()),
            origin: Value(existing?.origin ?? agent.origin.name),
          ),
        );
    await _replaceLinks(agent.id, agent.skillIds, now);
  });

  /// Rewrites an agent's links so `addedAt` order equals [skillIds] order. A
  /// skill that stays keeps its original time where that preserves the order.
  Future<void> _replaceLinks(
    String agentId,
    List<String> skillIds,
    int now,
  ) async {
    final previous = {
      for (final l in await (_db.select(
        _db.agentSkills,
      )..where((t) => t.agentId.equals(agentId))).get())
        l.skillId: l.addedAt,
    };
    await (_db.delete(
      _db.agentSkills,
    )..where((t) => t.agentId.equals(agentId))).go();
    var last = -1;
    final seen = <String>{};
    for (final id in skillIds) {
      if (!seen.add(id)) continue;
      final kept = previous[id];
      final int stamp;
      if (kept != null && kept > last) {
        stamp = kept;
      } else if (kept == null && now > last) {
        stamp = now;
      } else {
        stamp = last + 1;
      }
      last = stamp;
      await _db
          .into(_db.agentSkills)
          .insert(
            db.AgentSkillsCompanion.insert(
              agentId: agentId,
              skillId: id,
              addedAt: stamp,
            ),
          );
    }
  }

  /// Deletes an agent, its skill links and its revisions. Sessions that named
  /// it keep their `agentId` string; selection repair drops a dangling id on
  /// read rather than rewriting history rows here.
  Future<void> delete(String id) => _db.transaction(() async {
    await (_db.delete(
      _db.agentSkills,
    )..where((t) => t.agentId.equals(id))).go();
    await (_db.delete(_db.agents)..where((t) => t.id.equals(id))).go();
    await deleteRevisionsFor('agent', id);
  });

  /// Persists a whole ordering in one transaction, so a reorder cannot leave
  /// two agents claiming the same slot if it is interrupted midway.
  Future<void> reorder(List<String> idsInOrder) async {
    await _db.transaction(() async {
      for (var i = 0; i < idsInOrder.length; i++) {
        await (_db.update(
          _db.agents,
        )..where((t) => t.id.equals(idsInOrder[i]))).write(
          db.AgentsCompanion(
            sortOrder: Value(i),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
      }
    });
  }

  // ---- Skills ---------------------------------------------------------------

  Future<List<Skill>> allSkills() async {
    final rows = await (_db.select(
      _db.skills,
    )..orderBy([(t) => OrderingTerm.asc(t.createdAt)])).get();
    return [for (final r in rows) _skillFromRow(r)];
  }

  Future<Skill?> skillById(String id) async {
    final row = await (_db.select(
      _db.skills,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _skillFromRow(row);
  }

  Future<void> upsertSkill(Skill skill) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = await (_db.select(
      _db.skills,
    )..where((t) => t.id.equals(skill.id))).getSingleOrNull();
    await _db
        .into(_db.skills)
        .insertOnConflictUpdate(
          db.SkillsCompanion.insert(
            id: skill.id,
            name: skill.name,
            avatar: Value(skill.avatar),
            description: Value(skill.description),
            instructions: Value(skill.instructions),
            origin: Value(existing?.origin ?? skill.origin.name),
            createdAt:
                existing?.createdAt ??
                skill.createdAt?.millisecondsSinceEpoch ??
                now,
            updatedAt: existing == null
                ? skill.updatedAt?.millisecondsSinceEpoch ?? now
                : _nextUpdatedAt(now, existing.updatedAt),
          ),
        );
  }

  /// Deletes a skill, its links and its own history. Agent recovery snapshots
  /// are separate history and remain available in surviving agents.
  Future<void> deleteSkill(String id) => _db.transaction(() async {
    await (_db.delete(
      _db.agentSkills,
    )..where((t) => t.skillId.equals(id))).go();
    await (_db.delete(_db.skills)..where((t) => t.id.equals(id))).go();
    await deleteRevisionsFor('skill', id);
  });

  /// Removes unreachable skill history left by older versions of the app.
  Future<void> purgeOrphanedSkillRevisions() async {
    final skills = _db.selectOnly(_db.skills)..addColumns([_db.skills.id]);
    await (_db.delete(_db.agentRevisions)..where(
          (t) => t.targetType.equals('skill') & t.targetId.isNotInQuery(skills),
        ))
        .go();
  }

  // ---- Revisions -------------------------------------------------------------

  Future<void> addRevision(AgentRevision r) async {
    await _db
        .into(_db.agentRevisions)
        .insert(
          db.AgentRevisionsCompanion.insert(
            id: r.id,
            targetType: r.targetType,
            targetId: r.targetId,
            snapshot: r.snapshot,
            source: r.source,
            note: Value(r.note),
            createdAt: r.createdAt.millisecondsSinceEpoch,
          ),
        );
    final rows = await _revisionRows(r.targetType, r.targetId);
    for (final old in rows.skip(revisionsKept)) {
      await (_db.delete(
        _db.agentRevisions,
      )..where((t) => t.id.equals(old.id))).go();
    }
  }

  Future<List<AgentRevision>> revisionsFor(
    String targetType,
    String targetId,
  ) async => [
    for (final r in await _revisionRows(targetType, targetId))
      AgentRevision(
        id: r.id,
        targetType: r.targetType,
        targetId: r.targetId,
        snapshot: r.snapshot,
        source: r.source,
        note: r.note,
        createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAt),
      ),
  ];

  /// Newest first; the id breaks ties so two saves in one millisecond keep a
  /// stable order (revision ids are time-ordered).
  Future<List<db.AgentRevision>> _revisionRows(
    String targetType,
    String targetId,
  ) =>
      (_db.select(_db.agentRevisions)
            ..where(
              (t) =>
                  t.targetType.equals(targetType) & t.targetId.equals(targetId),
            )
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .get();

  /// Revisions go with their target: a deleted agent or skill has nothing to
  /// be restored into.
  Future<void> deleteRevisionsFor(String targetType, String targetId) =>
      (_db.delete(_db.agentRevisions)..where(
            (t) =>
                t.targetType.equals(targetType) & t.targetId.equals(targetId),
          ))
          .go();

  /// Fires whenever agents, skills or their links change, from any writer:
  /// the registry rebuilds from it (live reload).
  Stream<void> watchChanges() => _db
      .tableUpdates(
        TableUpdateQuery.onAllTables([_db.agents, _db.skills, _db.agentSkills]),
      )
      .map((_) {});

  // ---- Rows ------------------------------------------------------------------

  /// The `updatedAt` a write stores over [stored]: now, or one past [stored]
  /// when the clock is not ahead of it, so every save changes it (the editors
  /// and the Workshop read it as the version). Never past what a [DateTime]
  /// holds: at the limit it falls back to now, which differs from [stored]
  /// all the same (AGT-58).
  static int _nextUpdatedAt(int now, int stored) => stored < now
      ? now
      : stored < kMaxDateTimeMilliseconds
      ? stored + 1
      : now;

  /// A stored time as a [DateTime], clamped to what one holds, so a row
  /// written past the limit (as builds before AGT-58 could) never fails every
  /// read of the library.
  static DateTime _time(int milliseconds) =>
      DateTime.fromMillisecondsSinceEpoch(
        milliseconds.clamp(-kMaxDateTimeMilliseconds, kMaxDateTimeMilliseconds),
      );

  Future<Map<String, List<String>>> _linksByAgent() async {
    final rows = await (_db.select(
      _db.agentSkills,
    )..orderBy([(t) => OrderingTerm.asc(t.addedAt)])).get();
    final out = <String, List<String>>{};
    for (final r in rows) {
      (out[r.agentId] ??= []).add(r.skillId);
    }
    return out;
  }

  Future<List<String>> _linksFor(String agentId) async {
    final rows =
        await (_db.select(_db.agentSkills)
              ..where((t) => t.agentId.equals(agentId))
              ..orderBy([(t) => OrderingTerm.asc(t.addedAt)]))
            .get();
    return [for (final r in rows) r.skillId];
  }

  Agent _fromRow(db.Agent r, List<String> skillIds) => Agent(
    id: r.id,
    name: r.name,
    // An unknown surface string can only come from a future build's export.
    // Treat it as chat rather than dropping the row: a visible agent the user
    // can inspect beats one that silently disappeared.
    surface: AgentSurface.parse(r.surface) ?? AgentSurface.chat,
    systemPrompt: r.systemPrompt,
    promptPrefix: r.promptPrefix,
    modelRef: r.modelRef,
    sortOrder: r.sortOrder,
    createdAt: _time(r.createdAt),
    updatedAt: _time(r.updatedAt),
    avatar: r.avatar,
    // One line, as every save path makes it (AGT-57.1 A): a row saved by an
    // earlier build may hold a break (AGT-59 line 7).
    description: Skill.foldDescription(r.description),
    settings: AgentSettings.decode(r.settings),
    origin: AgentOrigin.parse(r.origin),
    skillIds: skillIds,
  );

  Skill _skillFromRow(db.Skill r) => Skill(
    id: r.id,
    name: r.name,
    avatar: r.avatar,
    // One line, as for an agent (AGT-59 line 7).
    description: Skill.foldDescription(r.description),
    instructions: r.instructions,
    origin: AgentOrigin.parse(r.origin),
    createdAt: _time(r.createdAt),
    updatedAt: _time(r.updatedAt),
  );
}
