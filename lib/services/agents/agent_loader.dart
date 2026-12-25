import 'dart:convert';

import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../mcp/mcp_gallery.dart';
import 'agent_checker.dart';
import 'agent_schema.dart';

/// Why a save was refused. Carries the checker's problems for the UI.
class AgentLoadException implements Exception {
  const AgentLoadException(this.issues);
  final List<CheckIssue> issues;

  @override
  String toString() => issues.map((i) => i.toString()).join('\n');
}

/// Revision-only exact model pin: null keeps current, empty requests the
/// model default. Never part of a shared agent file (`.bs`).
const kRevisionModelRefKey = 'modelRef';

/// A Draw revision also records the prefix for historical snapshot recovery.
const kRevisionPromptPrefixKey = 'promptPrefix';

/// The source a revision is tagged with (design §7.4).
enum RevisionSource { manual, ai, import, restore }

/// How an import resolves a skill whose name is already in the library but
/// whose content differs (design §8).
enum SkillConflictChoice {
  /// Use the library skill; drop the imported one.
  keepMine,

  /// Overwrite the library skill with the imported content.
  useImported,
}

/// The only code path that writes agent and skill rows.
///
/// Every writer — the manual editors, a Workshop proposal, an import, a
/// revision restore, a backup restore — calls in here, so they all pass the
/// same checks, write one revision of the previous version first, and land in
/// one transaction: either the whole change is saved, or nothing is.
class AgentLoader {
  AgentLoader(
    this._repo, {
    this.checker = const AgentChecker(),
    this.removingSkills = const {},
    this.mcpServers,
  });

  final AgentRepo _repo;
  final AgentChecker checker;

  /// Skills whose removal waits on its Undo toast: no name reuses or clashes
  /// with one, as the user no longer sees it (`pendingSkillRemovalsProvider`).
  final Set<String> removingSkills;

  /// The tool servers set up on this device, for the checker's `mcp:` rule.
  /// Null checks as if none were (an `mcp:` id then only warns).
  final McpServerRepo? mcpServers;

  int _idSeq = 0;

  /// A new time-ordered id. The counter keeps ids made in the same
  /// microsecond distinct and in order.
  String newId(String prefix) {
    final now = DateTime.now().microsecondsSinceEpoch;
    _idSeq = (_idSeq + 1) % 1000;
    return '$prefix${now.toString()}${_idSeq.toString().padLeft(3, '0')}';
  }

  Future<CheckContext> _context({Set<String> modelNames = const {}}) async {
    final agents = await _repo.all();
    final skills = await _repo.allSkills();
    return CheckContext(
      agents: {for (final a in agents) a.id: a},
      skills: {for (final s in skills) s.id: s},
      modelNames: modelNames,
      removingSkills: removingSkills,
      toolServers: {
        for (final s in await mcpServers?.listed() ?? const <McpServerConfig>[])
          s.id: s.title,
      },
    );
  }

  // ---- Agents ------------------------------------------------------------------

  /// Saves [input] from the manual editor (or any caller holding a whole
  /// [Agent]). Its skills must already be in the library.
  Future<Agent> saveAgent(
    Agent input, {
    RevisionSource source = RevisionSource.manual,
    String note = '',
  }) => _repo.transaction(() async {
    // A description is one line on every save path, as a skill's (owner,
    // 2026-11-28, AGT-57.1 A; [AgentDoc.descriptionText] for documents).
    final agent = input.copyWith(
      description: Skill.foldDescription(input.description),
    );
    final ctx = await _context();
    final doc = AgentSchema.emitAgent(agent, includeModel: false);
    // Editing keeps the id; a brand-new agent's id is not yet in the store.
    final body = doc['agent']! as Map<String, Object?>;
    if (ctx.agents[agent.id] == null) body.remove('id');
    _throwIfErrors(checker.check(doc, ctx, CheckMode.editor));
    final previous = ctx.agents[agent.id];
    if (previous != null && _sameAgentContent(previous, agent)) return previous;
    await _writeAgentRevision(agent.id, ctx, source, note);
    await _repo.upsert(agent);
    return (await _repo.byId(agent.id))!;
  });

  /// Applies a checked current agent document: creates its new skills,
  /// then writes the agent with its skill links.
  ///
  /// [targetId] edits that agent (the document's own id is ignored, so a
  /// proposal cannot redirect itself to another agent). Without it a new
  /// agent is created. [modelRef] is the model to pin; a document never sets
  /// the model on its own (Workshop proposals drop it, imports map it first).
  /// [conflicts] answers, by lower-cased skill name, which version to keep
  /// for an imported skill that clashes with a library one.
  Future<Agent> applyAgentDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String? modelRef,
    bool keepModelRef = true,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    Map<String, SkillConflictChoice> conflicts = const {},
    AgentOrigin origin = AgentOrigin.user,
    String? promptPrefix,
  }) => _repo.transaction(() async {
    if (mode == CheckMode.import) doc = AgentSchema.upgradeLegacy(doc);
    final ctx = await _context();
    // The target decides what is edited, never the document's own id.
    final body = doc['agent'];
    final checked = <String, Object?>{
      ...doc,
      if (body is Map<String, Object?>)
        'agent': {
          for (final e in body.entries)
            if (e.key != 'id') e.key: e.value,
          'id': ?targetId,
        },
    };
    _throwIfErrors(checker.check(checked, ctx, mode));

    final parsed = AgentSchema.parseAgent(checked);
    final base = targetId == null ? null : ctx.agents[targetId];
    final skillIds = <String>[];
    for (final entry in parsed.skills) {
      if (entry.refId != null) {
        skillIds.add(entry.refId!);
        continue;
      }
      final inline = entry.inline!;
      final existing = ctx.skillNamed(inline.nameText);
      if (existing == null) {
        // A document's own times are never kept (AGT-58).
        final skill = inline.toSkill(
          id: newId('sk'),
          origin: origin,
          keepTimes: false,
        );
        await _repo.upsertSkill(skill);
        skillIds.add(skill.id);
        continue;
      }
      final incoming = inline.toSkill(id: existing.id, base: existing);
      if (existing.sameContentAs(incoming)) {
        skillIds.add(existing.id);
        continue;
      }
      final choice = conflicts[existing.name.trim().toLowerCase()];
      if (choice == null) {
        throw AgentLoadException([
          CheckIssue(
            'agent.skills',
            'A skill named "${existing.name}" already exists with different '
                'content. Choose which to keep.',
          ),
        ]);
      }
      if (choice == SkillConflictChoice.useImported) {
        await _writeSkillRevision(existing, source, note);
        await _repo.upsertSkill(incoming);
      }
      skillIds.add(existing.id);
    }

    final id = targetId ?? newId('ag');
    final agent = parsed
        .toAgent(
          id: id,
          skillIds: skillIds,
          base: base,
          modelRef: modelRef,
          keepModelRef: keepModelRef,
          origin: origin,
        )
        .copyWith(promptPrefix: promptPrefix);
    if (base != null && _sameAgentContent(base, agent)) return base;
    await _writeAgentRevision(id, ctx, source, note);
    await _repo.upsert(agent);
    return (await _repo.byId(id))!;
  });

  /// Deletes an agent with its links and revisions.
  Future<void> deleteAgent(String id) => _repo.delete(id);

  // ---- Skills ------------------------------------------------------------------

  /// Saves [input] from the manual skill editor.
  Future<Skill> saveSkill(
    Skill input, {
    RevisionSource source = RevisionSource.manual,
    String note = '',
  }) => _repo.transaction(() async {
    // A description is one line on every save path, as [SkillDoc.toSkill]
    // makes it for documents.
    final skill = input.copyWith(
      description: Skill.foldDescription(input.description),
    );
    final ctx = await _context();
    final existing = ctx.skills[skill.id];
    final doc = AgentSchema.emitSkill(skill, includeId: existing != null);
    _throwIfErrors(checker.check(doc, ctx, CheckMode.editor));
    if (existing != null && existing.sameContentAs(skill)) return existing;
    if (existing != null) await _writeSkillRevision(existing, source, note);
    await _repo.upsertSkill(skill);
    return (await _repo.skillById(skill.id))!;
  });

  /// Applies a checked current skill document, editing [targetId] or
  /// creating a new skill.
  Future<Skill> applySkillDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    AgentOrigin origin = AgentOrigin.user,
  }) => _repo.transaction(() async {
    if (mode == CheckMode.import) doc = AgentSchema.upgradeLegacy(doc);
    final ctx = await _context();
    final checked = <String, Object?>{
      for (final e in doc.entries)
        if (e.key != 'id') e.key: e.value,
      'id': ?targetId,
    };
    _throwIfErrors(checker.check(checked, ctx, mode));
    final parsed = AgentSchema.parseSkill(checked);
    final base = targetId == null ? null : ctx.skills[targetId];
    final skill = parsed.toSkill(
      id: targetId ?? newId('sk'),
      base: base,
      origin: origin,
      keepTimes: false,
    );
    if (base != null && base.sameContentAs(skill)) return base;
    if (base != null) await _writeSkillRevision(base, source, note);
    await _repo.upsertSkill(skill);
    return (await _repo.skillById(skill.id))!;
  });

  /// Deletes a skill from the library and from every agent that had it.
  /// Each affected agent gets a revision carrying the deleted skill first.
  Future<void> deleteSkill(String id) => _repo.transaction(() async {
    final ctx = await _context();
    for (final agent in ctx.agents.values) {
      if (agent.skillIds.contains(id)) {
        await _writeAgentRevision(
          agent.id,
          ctx,
          RevisionSource.manual,
          '',
          deletedSkill: ctx.skills[id],
        );
      }
    }
    await _repo.deleteSkill(id);
  });

  // ---- Revisions -------------------------------------------------------------

  /// Restores a revision's snapshot as the current version, recording the
  /// version it replaces (so a restore is itself undoable). A skill's
  /// revision restores its content only, never which agents have it (§7.4).
  Future<void> restoreRevision(AgentRevision revision) =>
      _repo.transaction(() => _restoreRevision(revision));

  /// The pin restoring a revision gives the agent. A revision keeps the exact
  /// pin it had ([exact], the snapshot's `modelRef`, local to revisions and
  /// never in a shared document), so a model-only change restores exactly.
  /// Older snapshots carry only the model's name: keep the current pin when
  /// it still names that model, otherwise clear it.
  static String? revisionModelRef(
    Object? exact, {
    required String? modelName,
    required String? currentRef,
  }) => exact is String
      ? exact
      : currentRef != null &&
            modelName != null &&
            currentRef.endsWith('/$modelName')
      ? currentRef
      : null;

  Future<void> _restoreRevision(AgentRevision revision) async {
    final doc = AgentSchema.decode(revision.snapshot);
    if (revision.targetType == 'skill') {
      await saveSkill(
        AgentSchema.parseSkill(doc).toSkill(id: revision.targetId),
        source: RevisionSource.restore,
      );
      return;
    }
    final existing = await _repo.byId(revision.targetId);
    final parsed = AgentSchema.parseAgent(doc);
    // A snapshot's skill refs may name skills deleted since; restore keeps
    // the ones that still exist rather than failing the whole restore.
    final library = {for (final s in await _repo.allSkills()) s.id: s};
    final body = Map<String, Object?>.of(doc['agent']! as Map<String, Object?>);
    final deletedSkill = body.remove('deletedSkill');
    final savedSkillId = deletedSkill is Map<String, Object?>
        ? AgentSchema.parseSkill(deletedSkill).id
        : null;
    if (parsed.skills.any(
      (entry) =>
          entry.refId != null &&
          !library.containsKey(entry.refId) &&
          entry.refId != savedSkillId,
    )) {
      throw const AgentLoadException([
        CheckIssue(
          'agent.skills',
          'No saved copy is available to restore this deleted skill.',
        ),
      ]);
    }
    if (deletedSkill is Map<String, Object?>) {
      final skill = AgentSchema.parseSkill(deletedSkill);
      if (skill.id != null && !library.containsKey(skill.id)) {
        final restored = await saveSkill(
          skill.toSkill(id: skill.id!),
          source: RevisionSource.restore,
        );
        library[restored.id] = restored;
      }
    }
    final keptRefs = [
      for (final e in parsed.skills)
        if (e.refId != null && library[e.refId] != null) {'ref': e.refId},
    ];
    body['skills'] = keptRefs;
    final exact = body.remove(kRevisionModelRefKey);
    final prefix = body.remove(kRevisionPromptPrefixKey);
    final restoredRef = revisionModelRef(
      exact,
      modelName: parsed.modelName,
      currentRef: existing?.modelRef,
    );
    await applyAgentDocument(
      {...doc, 'agent': body},
      source: RevisionSource.restore,
      targetId: existing == null ? null : revision.targetId,
      mode: CheckMode.editor,
      modelRef: restoredRef,
      keepModelRef: false,
      promptPrefix: prefix is String ? prefix : null,
    );
  }

  Future<void> _writeAgentRevision(
    String id,
    CheckContext ctx,
    RevisionSource source,
    String note, {
    Skill? deletedSkill,
  }) async {
    final previous = ctx.agents[id];
    if (previous == null) return;
    await _repo.addRevision(
      AgentRevision(
        id: newId('rv'),
        targetType: 'agent',
        targetId: id,
        snapshot: jsonEncode(
          revisionSnapshot(
            previous,
            skills: ctx.skills,
            deletedSkill: deletedSkill,
          ),
        ),
        source: source.name,
        note: note,
        createdAt: DateTime.now(),
      ),
    );
  }

  bool _sameAgentContent(Agent before, Agent after) =>
      jsonEncode(AgentSchema.emitAgent(before, includeModel: false)) ==
          jsonEncode(AgentSchema.emitAgent(after, includeModel: false)) &&
      before.modelRef == after.modelRef &&
      before.promptPrefix == after.promptPrefix &&
      before.surface == after.surface &&
      before.sortOrder == after.sortOrder;

  /// An agent as a revision snapshot: the shareable document plus the exact
  /// model pin, so restoring brings back the same provider and model, and a
  /// Draw agent's prompt prefix.
  static Map<String, Object?> revisionSnapshot(
    Agent agent, {
    Map<String, Skill> skills = const {},
    Skill? deletedSkill,
  }) {
    final doc = AgentSchema.emitAgent(agent, skills: skills);
    final body = doc['agent']! as Map<String, Object?>;
    if (deletedSkill != null) {
      body['deletedSkill'] = AgentSchema.emitSkill(deletedSkill);
    }
    body[kRevisionModelRefKey] = agent.modelRef;
    if (agent.surface == AgentSurface.draw) {
      body[kRevisionPromptPrefixKey] = agent.promptPrefix;
    }
    return doc;
  }

  Future<void> _writeSkillRevision(
    Skill previous,
    RevisionSource source,
    String note,
  ) => _repo.addRevision(
    AgentRevision(
      id: newId('rv'),
      targetType: 'skill',
      targetId: previous.id,
      snapshot: jsonEncode(AgentSchema.emitSkill(previous)),
      source: source.name,
      note: note,
      createdAt: DateTime.now(),
    ),
  );

  void _throwIfErrors(CheckResult r) {
    if (!r.ok) throw AgentLoadException(r.errors);
  }
}
