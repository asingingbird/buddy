import 'dart:convert';

import '../../data/repos/agent_repo.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/message.dart' show ProposalPart;

/// Versioned Buddy agent and Markdown-only skill documents.
///
/// JSON remains an internal revision/Workshop format and a historical import
/// boundary. Skills are shared as Markdown, not executable configuration.
/// Parsing is structural
/// content is acceptable is [AgentChecker]'s job, which reports problems with
/// paths a model can act on.
abstract final class AgentSchema {
  static const agentFormat = 'buddy.agent/2';
  static const skillFormat = 'buddy.skill/2';

  /// Every format version this build reads. Older versions are upgraded here.
  static const knownFormats = {agentFormat, skillFormat};

  // ---- As the Workshop's model reads and writes them -------------------------

  /// [agentFormat] and [skillFormat] as the Workshop's helper reads and
  /// writes them: without the app's name, which nothing sent to a model
  /// carries (owner, 2026-11-26: "we should not send model / api the app's
  /// name (buddy)"). Files, revisions and proposals keep the full names; the
  /// helper's tools, instructions and messages translate at the boundary
  /// ([forModel], [fromModel]).
  static const modelAgentFormat = 'agent/2';
  static const modelSkillFormat = 'skill/2';

  static const _modelNames = {
    agentFormat: modelAgentFormat,
    skillFormat: modelSkillFormat,
    ProposalPart.deletionFormat: 'delete/1',
    'buddy.agent/1': 'agent/1',
    'buddy.skill/1': 'skill/1',
  };
  static final _fullNames = {
    for (final e in _modelNames.entries) e.value: e.key,
  };

  /// [json] with every `format` it holds, at any depth, named as the model
  /// reads it; anything else as it is.
  static Object? forModel(Object? json) => _renameFormats(json, _modelNames);

  /// [json] with every `format` the model wrote in its own form ([forModel])
  /// named in full again; anything else, a full name included, as it is.
  static Object? fromModel(Object? json) => _renameFormats(json, _fullNames);

  /// [format] as the model reads it; one it has no name for as it is.
  static String modelFormatName(String format) => _modelNames[format] ?? format;

  /// [doc] laid out as [encode] does, its formats as the model reads them.
  static String encodeForModel(Map<String, Object?> doc) =>
      encode(forModel(doc)! as Map<String, Object?>);

  static Object? _renameFormats(Object? json, Map<String, String> names) =>
      switch (json) {
        Map() => <String, Object?>{
          for (final e in json.entries)
            '${e.key}': e.key == 'format' && names[e.value] != null
                ? names[e.value]
                : _renameFormats(e.value, names),
        },
        List() => [for (final v in json) _renameFormats(v, names)],
        _ => json,
      };

  // ---- Emit ------------------------------------------------------------------

  /// [agent] as a `buddy.agent/2` document. [skills] resolves its skill ids;
  /// with [inlineSkills] each one is written in full as a `new` entry (for a
  /// shareable file), otherwise as a `ref` to the library (for revisions and
  /// the Workshop). [includeModel] writes the API name and provider kind when
  /// resolved; revisions without a model catalogue retain the model id half.
  static Map<String, Object?> emitAgent(
    Agent agent, {
    Map<String, Skill> skills = const {},
    bool inlineSkills = false,
    bool includeId = true,
    bool includeModel = true,
    Map<String, ent.Model> models = const {},
    Map<String, ProviderKind> providerKinds = const {},
  }) {
    final modelName = _modelName(agent.modelRef);
    final model = models[agent.modelRef];
    final kind = providerKinds[model?.providerId];
    return {
      'format': agentFormat,
      'agent': {
        if (includeId) 'id': agent.id,
        'surface': agent.surface.name,
        if (agent.surface == AgentSurface.draw)
          'promptPrefix': agent.promptPrefix,
        'identity': {
          'name': agent.name,
          'avatar': agent.avatar,
          'description': agent.description,
        },
        'instructions': agent.instruction,
        if (includeModel &&
            agent.surface == AgentSurface.draw &&
            agent.modelRef == '')
          'model': null,
        if (includeModel && modelName != null)
          'model': {
            'name': model?.apiName ?? modelName,
            if (model != null && kind != null) 'kind': kind.name,
          },
        'settings': agent.settings.toJson(),
        'skills': [
          for (final id in agent.skillIds)
            if (inlineSkills && skills[id] != null)
              {'new': _skillBody(skills[id]!, includeId: false)}
            else
              {'ref': id},
        ],
      },
    };
  }

  static Map<String, Object?> emitSkill(Skill skill, {bool includeId = true}) =>
      {'format': skillFormat, ..._skillBody(skill, includeId: includeId)};

  static Map<String, Object?> _skillBody(
    Skill skill, {
    required bool includeId,
  }) => {
    if (includeId) 'id': skill.id,
    if (includeId) 'origin': skill.origin.name,
    if (includeId && skill.createdAt != null)
      'createdAt': skill.createdAt!.millisecondsSinceEpoch,
    if (includeId && skill.updatedAt != null)
      'updatedAt': skill.updatedAt!.millisecondsSinceEpoch,
    'name': skill.name,
    'avatar': skill.avatar,
    'description': skill.description,
    'instructions': skill.instructions,
  };

  /// The model id half of a `providerId/modelId` ref.
  static String? _modelName(String? ref) {
    if (ref == null || ref.isEmpty) return null;
    final slash = ref.indexOf('/');
    return slash < 0 ? ref : ref.substring(slash + 1);
  }

  static String encode(Map<String, Object?> doc) =>
      const JsonEncoder.withIndent('  ').convert(doc);

  // ---- Parse -----------------------------------------------------------------

  /// Decodes [raw] JSON text. Throws [FormatException] for anything that is
  /// not a JSON object; the checker turns that into a syntax error.
  static Map<String, Object?> decode(String raw, {bool allowLegacy = true}) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('The document is not a JSON object.');
    }
    return allowLegacy ? upgradeLegacy(decoded) : decoded;
  }

  /// Explicit historical boundary. Current documents are returned unchanged,
  /// so replaying an upgrade never appends Reference a second time.
  static Map<String, Object?> upgradeLegacy(
    Map<String, Object?> doc, {
    Map<String, Object?> legacySkillTools = const {},
    AgentSurface? surface,
  }) {
    if (doc['format'] == 'buddy.skill/1') {
      return {...upgradeLegacySkillBody(doc), 'format': skillFormat};
    }
    if (doc['format'] != 'buddy.agent/1') return doc;
    final raw = doc['agent'];
    if (raw is! Map<String, Object?>) return {...doc, 'format': agentFormat};
    final body = Map<String, Object?>.of(raw);
    if (body.containsKey('promptPrefix')) {
      body['instructions'] = body['promptPrefix'];
    }
    final rawSettings = AgentToolIds.normalizeSettings(body['settings']);
    var inheritedWeb = false;
    final savedDeleted = body['deletedSkill'];
    final recoveryTools = savedDeleted is Map
        ? {savedDeleted['id']: savedDeleted['tools']}
        : const <Object?, Object?>{};
    final entries = body['skills'];
    if (entries is List) {
      body['skills'] = [
        for (final entry in entries)
          if (entry is Map && entry['new'] is Map<String, Object?>)
            (() {
              final skill = entry['new'] as Map<String, Object?>;
              inheritedWeb |= legacyWebEnabled(skill['tools']);
              return <String, Object?>{
                ...entry.cast<String, Object?>(),
                'new': upgradeLegacySkillBody(skill),
              };
            })()
          else if (entry is Map && entry['ref'] is String)
            (() {
              inheritedWeb |= legacyWebEnabled(
                legacySkillTools[entry['ref']] ?? recoveryTools[entry['ref']],
              );
              return entry;
            })()
          else
            entry,
      ];
    }
    final rawSurface = body['surface'];
    final actualSurface =
        surface ??
        (rawSurface is String ? AgentSurface.parse(rawSurface) : null) ??
        (body.containsKey('promptPrefix')
            ? AgentSurface.draw
            : AgentSurface.chat);
    body['settings'] = inheritLegacyWeb(
      rawSettings,
      enabled: actualSurface == AgentSurface.chat && inheritedWeb,
    );
    final deleted = body['deletedSkill'];
    if (deleted is Map<String, Object?>) {
      body['deletedSkill'] = deleted.containsKey('format')
          ? upgradeLegacy(deleted)
          : upgradeLegacySkillBody(deleted);
    }
    // Version one encoded both Keep current and default as an empty private
    // revision pin. Preserve its historical Keep-current meaning only here.
    if (body['modelRef'] == '') body['modelRef'] = null;
    return {...doc, 'format': agentFormat, 'agent': body};
  }

  /// Freeze a historical inherited Web grant into Chat settings without
  /// overwriting explicit Off, unknown keys or malformed values.
  static Object? inheritLegacyWeb(Object? raw, {required bool enabled}) {
    final normalized = AgentToolIds.normalizeSettings(raw);
    if (!enabled || (normalized != null && normalized is! Map)) {
      return normalized;
    }
    final settings = normalized is Map
        ? Map<String, Object?>.from(normalized)
        : <String, Object?>{};
    final tools = AgentToolIds.normalizeTools(settings['tools']);
    if (tools is Map) {
      if (!tools.containsKey(AgentToolIds.web)) {
        settings['tools'] = {...tools, AgentToolIds.web: true};
      }
    } else if (tools is List) {
      if (!tools.contains(AgentToolIds.web)) {
        settings['tools'] = [...tools, AgentToolIds.web];
      }
    } else if (tools == null) {
      settings['tools'] = {AgentToolIds.web: true};
    }
    return settings;
  }

  static bool legacyWebEnabled(Object? tools) {
    final normalized = AgentToolIds.normalizeTools(tools);
    return normalized is List && normalized.contains(AgentToolIds.web);
  }

  /// [doc] without `mcp:` tool ids, in either tool form. Agent documents a
  /// user shares never name the user's tool servers; the Workshop's helper
  /// reads the document without them and the agent's servers apart, as
  /// agent_get's `mcpServers` (MCP_PLAN §7, §12 row 9; requests 32, 35).
  /// Malformed settings are left for the checker; a skill document is
  /// returned unchanged. Any map is read: an upgraded old-format file's
  /// settings are typed loosely (REG-263 line 1).
  static Map<String, Object?> withoutToolServers(Map<String, Object?> doc) {
    final body = doc['agent'];
    if (body is! Map) return doc;
    final settings = body['settings'];
    if (settings is! Map) return doc;
    final tools = settings['tools'];
    final Object kept;
    if (tools is Map && tools.keys.any(_isToolServer)) {
      kept = {
        for (final e in tools.entries)
          if (!_isToolServer(e.key)) e.key: e.value,
      };
    } else if (tools is List && tools.any(_isToolServer)) {
      kept = [
        for (final id in tools)
          if (!_isToolServer(id)) id,
      ];
    } else {
      return doc;
    }
    // Emitted settings omit an empty tool map; so does the stripped copy.
    final empty = kept is Map ? kept.isEmpty : (kept as List).isEmpty;
    return {
      ...doc,
      'agent': <String, Object?>{
        ...body.cast<String, Object?>(),
        'settings': <String, Object?>{
          for (final e in settings.cast<String, Object?>().entries)
            if (e.key != 'tools') e.key: e.value,
          if (!empty) 'tools': kept,
        },
      },
    };
  }

  /// Raw agent [settings] with [current]'s `mcp:` entries in place of any
  /// the settings carry: a proposal's settings section never changes which
  /// tool servers an agent turns on; its own server rows do, through the
  /// Workshop's `_withServers`. A list of tools becomes a map so an Off
  /// survives. Malformed settings are returned unchanged for the checker.
  static Object? keepToolServers(Object? settings, AgentSettings current) {
    final servers = {
      for (final e in current.tools.entries)
        if (_isToolServer(e.key)) e.key: e.value,
    };
    if (settings != null && settings is! Map) return settings;
    final out = settings == null
        ? <String, Object?>{}
        : Map<String, Object?>.of((settings as Map).cast<String, Object?>());
    final tools = out['tools'];
    final carries = switch (tools) {
      Map() => tools.keys.any(_isToolServer),
      List() => tools.any(_isToolServer),
      _ => false,
    };
    if (servers.isEmpty && !carries) return settings;
    if (tools is Map) {
      out['tools'] = {
        for (final e in tools.entries)
          if (!_isToolServer(e.key)) e.key: e.value,
        ...servers,
      };
    } else if (tools is List) {
      out['tools'] = {
        for (final id in tools)
          if (!_isToolServer(id)) id: true,
        ...servers,
      };
    } else if (tools == null) {
      out['tools'] = servers;
    } else {
      return settings;
    }
    return out;
  }

  static bool _isToolServer(Object? id) =>
      id is String && id.startsWith(AgentToolIds.mcpPrefix);

  /// Formatless old backup skill bodies call this explicitly. Removing the
  /// old keys makes this decoder idempotent even at that boundary.
  static Map<String, Object?> upgradeLegacySkillBody(
    Map<String, Object?> body,
  ) {
    final instructions = body['instructions'];
    final knowledge = body['knowledge'];
    return {
      for (final e in body.entries)
        if (e.key != 'knowledge' && e.key != 'tools') e.key: e.value,
      if (knowledge is String && knowledge.trim().isNotEmpty)
        'instructions':
            '${instructions is String && instructions.trim().isNotEmpty ? '$instructions\n\n' : ''}### Reference\n$knowledge',
    };
  }

  /// The `format` value, or null when missing or not a string.
  static String? formatOf(Map<String, Object?> doc) {
    final f = doc['format'];
    return f is String ? f : null;
  }

  /// A parsed current agent document. Fields the checker validates are kept
  /// as raw values so it can report exactly what was wrong.
  static AgentDoc parseAgent(Map<String, Object?> doc) {
    final body = doc['agent'];
    final a = body is Map<String, Object?> ? body : const <String, Object?>{};
    final identity = a['identity'] is Map<String, Object?>
        ? a['identity'] as Map<String, Object?>
        : const <String, Object?>{};
    final model = a['model'];
    final skillsRaw = a['skills'];
    return AgentDoc(
      id: _str(a['id']),
      name: identity['name'],
      avatar: identity['avatar'],
      description: identity['description'],
      instructions: a['instructions'],
      modelName: model is Map ? _str(model['name']) : null,
      modelKind: model is Map ? _str(model['kind']) : null,
      hasModel: a.containsKey('model'),
      settings: AgentToolIds.normalizeSettings(a['settings']),
      skills: skillsRaw is List
          ? [for (final s in skillsRaw) _parseSkillEntry(s)]
          : const [],
      skillsRaw: skillsRaw,
      bodyRaw: body,
    );
  }

  static SkillEntry _parseSkillEntry(Object? raw) {
    if (raw is Map<String, Object?>) {
      if (raw['ref'] is String) return SkillEntry.ref(raw['ref'] as String);
      if (raw['new'] is Map<String, Object?>) {
        return SkillEntry.inline(
          parseSkillBody(raw['new'] as Map<String, Object?>),
        );
      }
    }
    return SkillEntry.invalid(raw);
  }

  /// A parsed current skill document.
  static SkillDoc parseSkill(Map<String, Object?> doc) => parseSkillBody(doc);

  static SkillDoc parseSkillBody(Map<String, Object?> s) => SkillDoc(
    id: _str(s['id']),
    name: s['name'],
    avatar: s['avatar'],
    description: s['description'],
    instructions: s['instructions'],
    body: s,
  );

  static String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;
}

/// A structurally parsed agent document. Raw `Object?` fields are the ones the
/// checker type-checks; once it passes, [toAgent] is safe.
class AgentDoc {
  const AgentDoc({
    required this.id,
    required this.name,
    required this.avatar,
    required this.description,
    required this.instructions,
    required this.modelName,
    this.modelKind,
    required this.hasModel,
    required this.settings,
    required this.skills,
    required this.skillsRaw,
    required this.bodyRaw,
  });

  final String? id;
  final Object? name;
  final Object? avatar;
  final Object? description;
  final Object? instructions;
  final String? modelName;
  final String? modelKind;
  final bool hasModel;
  final Object? settings;
  final List<SkillEntry> skills;
  final Object? skillsRaw;
  final Object? bodyRaw;

  String get nameText => name is String ? (name as String).trim() : '';
  String get avatarText => avatar is String ? avatar as String : '';

  /// One line, as a skill's: line breaks and runs of whitespace one space,
  /// wherever an agent is saved from a document (owner, 2026-11-28,
  /// AGT-57.1 A).
  String get descriptionText =>
      description is String ? Skill.foldDescription(description as String) : '';
  String get instructionsText =>
      instructions is String ? instructions as String : '';
  AgentSettings get parsedSettings => AgentSettings.fromJson(settings);

  /// The agent this document describes, as a chat agent. Skill entries are
  /// resolved by the caller (they may need creating first), so [skillIds] is
  /// passed in. [base] supplies what a document does not carry: surface, sort
  /// order, the draw prefix, and the model when [keepModelRef].
  Agent toAgent({
    required String id,
    required List<String> skillIds,
    Agent? base,
    String? modelRef,
    bool keepModelRef = true,
    AgentOrigin origin = AgentOrigin.user,
  }) => Agent(
    id: id,
    name: nameText,
    surface:
        base?.surface ??
        (bodyRaw is Map && (bodyRaw as Map)['surface'] is String
            ? AgentSurface.parse((bodyRaw as Map)['surface'] as String)
            : null) ??
        AgentSurface.chat,
    systemPrompt:
        (base?.surface == AgentSurface.draw ||
            (bodyRaw is Map && (bodyRaw as Map)['surface'] == 'draw'))
        ? base?.systemPrompt ?? ''
        : instructionsText,
    promptPrefix:
        (base?.surface == AgentSurface.draw ||
            (bodyRaw is Map && (bodyRaw as Map)['surface'] == 'draw'))
        ? instructionsText
        : base?.promptPrefix ?? '',
    modelRef:
        modelRef ??
        (keepModelRef && base != null
            ? base.modelRef
            : (base?.surface == AgentSurface.draw ||
                      (bodyRaw is Map &&
                          (bodyRaw as Map)['surface'] == 'draw')) &&
                  hasModel &&
                  modelName == null &&
                  (bodyRaw as Map)['model'] == null
            ? ''
            : null),
    sortOrder: base?.sortOrder ?? 0,
    createdAt: base?.createdAt,
    avatar: avatarText,
    description: descriptionText,
    settings: parsedSettings,
    origin: base?.origin ?? origin,
    skillIds: skillIds,
  );
}

class SkillDoc {
  const SkillDoc({
    required this.id,
    required this.name,
    required this.avatar,
    required this.description,
    required this.instructions,
    this.body = const {},
  });

  final String? id;
  final Object? name;
  final Object? avatar;
  final Object? description;
  final Object? instructions;
  final Map<String, Object?> body;

  String get nameText => name is String ? (name as String).trim() : '';

  /// [keepTimes] false leaves out the document's own `createdAt` and
  /// `updatedAt`: a shared file or a proposal is new content the library
  /// stamps itself (Share never writes them); only backups and revisions
  /// carry times worth keeping (AGT-58).
  Skill toSkill({
    required String id,
    Skill? base,
    AgentOrigin origin = AgentOrigin.user,
    bool keepTimes = true,
  }) => Skill(
    id: id,
    name: nameText,
    avatar: avatar is String ? avatar as String : base?.avatar ?? '',
    description: description is String
        ? Skill.foldDescription(description as String)
        : '',
    instructions: instructions is String ? instructions as String : '',
    origin:
        base?.origin ??
        AgentOrigin.parse(
          body['origin'] is String ? body['origin']! as String : origin.name,
        ),
    createdAt:
        base?.createdAt ??
        (keepTimes ? dateTimeOrNull(body['createdAt']) : null),
    updatedAt:
        base?.updatedAt ??
        (keepTimes ? dateTimeOrNull(body['updatedAt']) : null),
  );
}

/// One entry of an agent document's `skills` list.
class SkillEntry {
  const SkillEntry.ref(String this.refId) : inline = null, raw = null;
  const SkillEntry.inline(SkillDoc this.inline) : refId = null, raw = null;
  const SkillEntry.invalid(this.raw) : refId = null, inline = null;

  /// An existing library skill.
  final String? refId;

  /// A skill written out in full.
  final SkillDoc? inline;

  /// What was there when it was neither.
  final Object? raw;

  bool get isValid => refId != null || inline != null;
}
