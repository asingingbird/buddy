import 'package:characters/characters.dart';

import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../domain/llm/llm_enums.dart' show ReasoningEffort;
import 'agent_composer.dart';
import 'agent_schema.dart';

/// One problem the checker found, with a JSON path into the document so a
/// model (or the import preview) can point at exactly what is wrong.
class CheckIssue {
  const CheckIssue(this.path, this.message);
  final String path;
  final String message;

  Map<String, String> toJson() => {'path': path, 'message': message};

  @override
  String toString() => '$path: $message';
}

class CheckResult {
  const CheckResult({this.errors = const [], this.warnings = const []});
  final List<CheckIssue> errors;
  final List<CheckIssue> warnings;

  bool get ok => errors.isEmpty;

  Map<String, Object?> toJson() => {
    'ok': ok,
    'errors': [for (final e in errors) e.toJson()],
    'warnings': [for (final w in warnings) w.toJson()],
  };
}

/// Where a document came from. Rules differ only where the design says so:
/// a model's pinned model is checked against the user's models on import
/// alone, and a new skill whose name clashes is an error from the Workshop but
/// a question for the user on import (design §7.7, §8).
enum CheckMode { workshop, import, editor }

/// What the checker reads about the user's current data. Pure: it never
/// writes, and it is given the data rather than fetching it, so it can run
/// against a snapshot or in a test.
class CheckContext {
  const CheckContext({
    required this.skills,
    required this.agents,
    this.modelNames = const {},
    this.contextWindow = 0,
    this.removingSkills = const {},
    this.toolServers = const {},
  });

  final Map<String, Skill> skills;
  final Map<String, Agent> agents;

  /// Portable API names (optionally qualified by provider kind). Import only.
  final Set<String> modelNames;

  /// The context window of the pinned (or current) model, 0 when unknown.
  final int contextWindow;

  /// Ids in [skills] whose removal waits on its Undo toast. Agents that have
  /// one keep it until the removal commits, but the user's library no longer
  /// shows it, so no name finds it.
  final Set<String> removingSkills;

  /// The tool servers set up on this device: id → title. An agent's
  /// `mcp:<id>` for one not here is kept with a warning (MCP_PLAN §7).
  final Map<String, String> toolServers;

  Skill? skillNamed(String name) {
    final key = name.trim().toLowerCase();
    for (final s in skills.values) {
      if (removingSkills.contains(s.id)) continue;
      if (s.name.trim().toLowerCase() == key) return s;
    }
    return null;
  }
}

/// Validates current agent and Markdown-only skill documents (design §7.7).
///
/// Five rule groups: syntax, references, capabilities, size and safety.
/// Errors block a proposal or an import; warnings inform. Size is always a
/// warning: Buddy never refuses an agent for being large (§4.4).
class AgentChecker {
  const AgentChecker();

  /// An agent's name and description limits.
  static const maxNameLength = 60;
  static const maxDescriptionLength = 160;

  /// A skill's name limit, the skill standard's, and its description's, far
  /// above any real description (owner, 2026-11-15), counted once folded to
  /// one line as it is saved.
  static const maxSkillNameLength = 64;
  static const maxSkillDescriptionLength = 65536;

  /// Above this share of the context window, the size warning fires.
  static const sizeWarningShare = 0.5;

  /// Without a known context window, warn above this many tokens.
  static const sizeWarningTokens = 32000;

  /// The warning for an `mcp:<id>` whose server isn't on this device.
  static const toolServerMissing =
      "This agent used an MCP server that isn't set up on this device. It "
      'is kept, and chats ignore it.';

  static const _settingsKeys = {
    'temperature',
    'reasoningEffort',
    'tools',
    'draw',
  };

  CheckResult checkJson(String raw, CheckContext ctx, CheckMode mode) {
    final Map<String, Object?> doc;
    try {
      doc = AgentSchema.decode(raw, allowLegacy: mode == CheckMode.import);
    } on FormatException catch (e) {
      return CheckResult(
        errors: [CheckIssue(r'$', 'Not valid JSON: ${e.message}')],
      );
    }
    return check(doc, ctx, mode);
  }

  CheckResult check(
    Map<String, Object?> doc,
    CheckContext ctx,
    CheckMode mode,
  ) {
    final format = AgentSchema.formatOf(doc);
    // The Workshop's helper reads these: the formats as it writes them,
    // without the app's name (AgentSchema.forModel).
    final workshop = mode == CheckMode.workshop;
    final use = workshop
        ? 'Use "${AgentSchema.modelAgentFormat}" or '
              '"${AgentSchema.modelSkillFormat}".'
        : 'Use "${AgentSchema.agentFormat}" or "${AgentSchema.skillFormat}".';
    if (format == null) {
      return CheckResult(
        errors: [CheckIssue('format', 'Missing "format". $use')],
      );
    }
    if (!AgentSchema.knownFormats.contains(format)) {
      return CheckResult(
        errors: [
          CheckIssue(
            'format',
            'Unknown format '
                '"${workshop ? AgentSchema.modelFormatName(format) : format}". '
                '$use',
          ),
        ],
      );
    }
    final errors = <CheckIssue>[];
    final warnings = <CheckIssue>[];
    if (format == AgentSchema.skillFormat) {
      if (doc.containsKey('id') && doc['id'] is! String) {
        errors.add(
          const CheckIssue(
            'id',
            'Must be text. Omit id to create a new skill.',
          ),
        );
      }
      final skill = AgentSchema.parseSkill(doc);
      _checkSkill(skill, '', ctx, mode, errors, warnings, editingId: skill.id);
      if (skill.id != null && ctx.skills[skill.id] == null) {
        errors.add(
          CheckIssue('id', 'No skill with id "${skill.id}" exists to edit.'),
        );
      }
      return CheckResult(errors: errors, warnings: warnings);
    }
    _checkAgent(doc, ctx, mode, errors, warnings);
    return CheckResult(errors: errors, warnings: warnings);
  }

  void _checkAgent(
    Map<String, Object?> doc,
    CheckContext ctx,
    CheckMode mode,
    List<CheckIssue> errors,
    List<CheckIssue> warnings,
  ) {
    if (doc['agent'] is! Map) {
      errors.add(const CheckIssue('agent', 'Missing the "agent" object.'));
      return;
    }
    final a = AgentSchema.parseAgent(doc);

    // 1. Syntax.
    final body = doc['agent'] as Map;
    if (body.containsKey('id') && body['id'] is! String) {
      errors.add(
        const CheckIssue(
          'agent.id',
          'Must be text. Omit id to create a new agent.',
        ),
      );
    }
    _checkName(a.name, 'agent.identity.name', maxNameLength, errors);
    _checkAvatar(a.avatar, 'agent.identity.avatar', mode, errors);
    _checkDescription(
      a.description,
      'agent.identity.description',
      maxDescriptionLength,
      errors,
      folded: true,
    );
    _checkOptionalString(a.instructions, 'agent.instructions', errors);
    _checkOptionalString(body['promptPrefix'], 'agent.promptPrefix', errors);
    _checkDrawable(a.instructions, 'agent.instructions', errors);
    // A Draw agent's file carries its prefix in both: said once, under its
    // instructions.
    if (body['promptPrefix'] != a.instructions) {
      _checkDrawable(body['promptPrefix'], 'agent.promptPrefix', errors);
    }
    if (body.containsKey('surface') &&
        (body['surface'] is! String ||
            AgentSurface.parse(body['surface'] as String) == null)) {
      errors.add(const CheckIssue('agent.surface', 'One of chat or draw.'));
    }

    // 2. References.
    if (a.id != null && ctx.agents[a.id] == null) {
      errors.add(
        CheckIssue('agent.id', 'No agent with id "${a.id}" exists to edit.'),
      );
    }
    if (a.skillsRaw != null && a.skillsRaw is! List) {
      errors.add(const CheckIssue('agent.skills', 'Must be a list.'));
    }
    final newNames = <String>{};
    final refs = <String>{};
    for (var i = 0; i < a.skills.length; i++) {
      final entry = a.skills[i];
      final path = 'agent.skills[$i]';
      if (!entry.isValid) {
        errors.add(
          CheckIssue(
            path,
            'Each skill must be {"ref": "<skill id>"} or {"new": {…}}.',
          ),
        );
        continue;
      }
      if (entry.refId != null) {
        if (ctx.skills[entry.refId] == null) {
          errors.add(
            CheckIssue(
              '$path.ref',
              'No library skill with id "${entry.refId}". '
                  'Use skills_list to find ids.',
            ),
          );
        } else if (!refs.add(entry.refId!)) {
          errors.add(CheckIssue('$path.ref', 'This skill is listed twice.'));
        }
        continue;
      }
      final skill = entry.inline!;
      _checkSkill(skill, '$path.new', ctx, mode, errors, warnings);
      final key = skill.nameText.toLowerCase();
      if (key.isNotEmpty && !newNames.add(key)) {
        errors.add(
          CheckIssue(
            '$path.new.name',
            'Two new skills are both named "${skill.nameText}".',
          ),
        );
      }
    }

    // 3. Capabilities.
    _checkSettings(a.settings, ctx, mode, errors, warnings);
    final surface =
        ctx.agents[a.id]?.surface ??
        (body['surface'] is String
            ? AgentSurface.parse(body['surface'] as String)
            : null);
    if (surface == AgentSurface.draw && a.settings is Map) {
      for (final key in const ['temperature', 'reasoningEffort', 'tools']) {
        if ((a.settings as Map).containsKey(key)) {
          errors.add(
            CheckIssue(
              'agent.settings.$key',
              'Chat settings do not apply to Draw agents.',
            ),
          );
        }
      }
    }
    if (a.hasModel) {
      if (mode == CheckMode.import) {
        final name = a.modelName;
        if (name == null &&
            !(body['surface'] == 'draw' && body['model'] == null)) {
          warnings.add(
            const CheckIssue('agent.model', 'No model name; it is left unset.'),
          );
        } else if (name != null && !ctx.modelNames.contains(name)) {
          // A Draw agent never uses a chat model: Draw keeps its image
          // model (owner, 2026-11-30, AGT-59.3 A).
          warnings.add(
            CheckIssue(
              'agent.model',
              body['surface'] == 'draw'
                  ? 'You have no model named "$name". Draw keeps the image '
                        'model it has.'
                  : 'You have no model named "$name". The agent will use '
                        "the chat's model.",
            ),
          );
        }
      }
      // From the Workshop the model is dropped by the caller with a note, and
      // never reported here: the helper must learn nothing about the user's
      // model list (design §7.7).
    }

    // 4. Size.
    if (errors.isEmpty) {
      final text = _composedSize(a, ctx);
      _sizeWarning(text, ctx.contextWindow, 'agent', warnings);
    }
  }

  void _checkSkill(
    SkillDoc s,
    String prefix,
    CheckContext ctx,
    CheckMode mode,
    List<CheckIssue> errors,
    List<CheckIssue> warnings, {
    String? editingId,
  }) {
    String p(String field) => prefix.isEmpty ? field : '$prefix.$field';
    _checkName(s.name, p('name'), maxSkillNameLength, errors);
    _checkAvatar(s.avatar, p('avatar'), mode, errors);
    _checkDescription(
      s.description,
      p('description'),
      maxSkillDescriptionLength,
      errors,
      folded: true,
    );
    _checkOptionalString(s.instructions, p('instructions'), errors);
    _checkDrawable(s.instructions, p('instructions'), errors);
    _checkOptionalString(s.body['origin'], p('origin'), errors);
    for (final key in s.body.keys) {
      if (!const {
        'format',
        'id',
        'name',
        'avatar',
        'description',
        'instructions',
        'origin',
        'createdAt',
        'updatedAt',
      }.contains(key)) {
        errors.add(
          CheckIssue(
            p(key),
            'Unknown skill field "$key". Skills contain Markdown instructions only.',
          ),
        );
      }
    }

    // A new skill's name must not already be in the library. Editing a skill
    // may keep its own name. On import the user is asked instead (§8).
    final name = s.nameText;
    if (name.isNotEmpty && mode != CheckMode.import) {
      final clash = ctx.skillNamed(name);
      if (clash != null && clash.id != editingId) {
        errors.add(
          CheckIssue(
            p('name'),
            'A skill named "${clash.name}" already exists. Reuse it with '
            '{"ref": "${clash.id}"} or choose another name.',
          ),
        );
      }
    }
  }

  /// What a name can't contain: C0 and C1 controls (line breaks, tabs,
  /// NUL), the Unicode line and paragraph separators (AGT-49 line 2), and
  /// the embedding, override and isolate marks that change text direction,
  /// which turned the words after a name backwards in every sentence
  /// showing it (owner, 2026-11-18, AGT-51.1 A).
  static final nameControls = RegExp(
    r'[\x00-\x1F\x7F-\x9F\u2028\u2029\u202A-\u202E\u2066-\u2069]',
  );

  /// The one message for any of [nameControls] (owner, 2026-11-18, AGT-51.1
  /// A: a tab is named, not called a line break).
  static const nameInvisible =
      'A name cannot contain line breaks, tabs or invisible control '
      'characters.';

  void _checkName(
    Object? name,
    String path,
    int maxLength,
    List<CheckIssue> errors,
  ) {
    if (name is! String || name.trim().isEmpty) {
      errors.add(CheckIssue(path, 'A name is required.'));
      return;
    }
    if (nameControls.hasMatch(name)) {
      errors.add(CheckIssue(path, nameInvisible));
    }
    if (_tooComplex(name.trim(), maxLength)) {
      errors.add(CheckIssue(path, tooComplex));
    } else if (_tooLong(name.trim(), maxLength) ||
        name.trim().characters.length > maxLength) {
      errors.add(CheckIssue(path, 'At most $maxLength characters, please.'));
    }
  }

  /// Whether [text] holds a character too complex to display safely within
  /// as many units as a text of [maxLength] characters may run to: one
  /// that makes a short name or description long is named as such, a long
  /// text past it as too long. Only that head is walked, so megabytes cost
  /// what [maxLength] characters do.
  static bool _tooComplex(String text, int maxLength) {
    final head = maxLength * unitsPerCharacter + maxDrawableCharacterUnits + 1;
    return hasOversizedCharacter(
      text.length > head ? text.substring(0, head) : text,
    );
  }

  /// UTF-16 units allowed per character of a limit: more than a text of
  /// emoji sequences with skin tones takes (under 20 each). Counting
  /// graphemes alone, a letter under thousands of combining marks is one
  /// "character", and a name of 60 could run to megabytes that freeze
  /// every row drawing it (REG-278).
  static const unitsPerCharacter = 64;

  static bool _tooLong(String text, int maxLength) =>
      text.length > maxLength * unitsPerCharacter;

  /// [folded]: count [v] as `Skill.foldDescription` saves it (a skill's,
  /// and an agent's since AGT-57.1 A).
  void _checkDescription(
    Object? v,
    String path,
    int maxLength,
    List<CheckIssue> errors, {
    bool folded = false,
  }) {
    if (v == null) return;
    if (v is! String) {
      errors.add(CheckIssue(path, 'Must be text.'));
      return;
    }
    final text = v.trim();
    if (_tooComplex(text, maxLength)) {
      errors.add(CheckIssue(path, tooComplex));
      return;
    }
    if (_tooLong(text, maxLength)) {
      errors.add(CheckIssue(path, 'At most $maxLength characters, please.'));
      return;
    }
    if (v.length <= maxLength) return;
    if ((folded ? _foldedLength(v, maxLength) : text.characters.length) >
        maxLength) {
      errors.add(CheckIssue(path, 'At most $maxLength characters, please.'));
    }
  }

  /// [text]'s length in characters once folded to one line (whitespace runs
  /// as one space, ends trimmed), counting no further than [limit] + 1, so a
  /// description of megabytes costs what [limit] characters do.
  static int _foldedLength(String text, int limit) {
    var length = 0;
    var space = false;
    for (final c in text.characters) {
      if (c.trim().isEmpty) {
        space = length > 0;
        continue;
      }
      if (space) length++;
      space = false;
      if (++length > limit) break;
    }
    return length;
  }

  void _checkOptionalString(Object? v, String path, List<CheckIssue> errors) {
    if (v != null && v is! String) {
      errors.add(CheckIssue(path, 'Must be text.'));
    }
  }

  /// A name, description, avatar, instructions or Draw prompt prefix
  /// holding a character over the drawable bound: the screens drawing it
  /// froze for seconds (AGT-48).
  static const tooComplex =
      'Contains a character too complex to display safely.';

  /// Refuses [v] holding a character too complex to display safely, on
  /// import, from the Workshop and on the editors' saves alike (owner,
  /// 2026-11-19, too-complex characters: reject at every way in).
  void _checkDrawable(Object? v, String path, List<CheckIssue> errors) {
    if (v is String && hasOversizedCharacter(v)) {
      errors.add(CheckIssue(path, tooComplex));
    }
  }

  static const avatarOneCharacter = 'One emoji or character, or none.';

  void _checkAvatar(
    Object? v,
    String path,
    CheckMode mode,
    List<CheckIssue> errors,
  ) {
    _checkOptionalString(v, path, errors);
    if (v is String) {
      final text = v.trim();
      final image = text.startsWith('file:');
      if (!image && hasOversizedCharacter(text)) {
        errors.add(CheckIssue(path, tooComplex));
      } else if ((image && text.length > 5 + 64) ||
          (mode != CheckMode.editor && !image && text.characters.length > 1)) {
        errors.add(CheckIssue(path, avatarOneCharacter));
      }
    }
  }

  void _checkToolList(
    Object? tools,
    String path,
    CheckContext ctx,
    CheckMode mode,
    List<CheckIssue> errors,
    List<CheckIssue> warnings,
  ) {
    if (tools == null) return;
    if (tools is! List) {
      errors.add(CheckIssue(path, 'Must be a list of tool ids.'));
      return;
    }
    for (var i = 0; i < tools.length; i++) {
      _checkToolId(tools[i], '$path[$i]', ctx, mode, errors, warnings);
    }
  }

  /// Whether [id] names a tool a document may set. A well-formed `mcp:` id
  /// is one of the user's tool servers. The Workshop's helper may turn on
  /// or off only one set up on this device (requests 32, 35; `workshop`
  /// drops the others before checking); elsewhere one not set up here is
  /// kept with a warning and stays inactive (MCP_PLAN §7).
  bool _checkToolId(
    Object? id,
    String path,
    CheckContext ctx,
    CheckMode mode,
    List<CheckIssue> errors,
    List<CheckIssue> warnings,
  ) {
    if (id is String && AgentToolIds.all.contains(id)) return true;
    final server = AgentToolIds.mcpServerId(id);
    if (server == null) {
      errors.add(CheckIssue(path, _unknownTool(id)));
      return false;
    }
    if (mode == CheckMode.workshop && !ctx.toolServers.containsKey(server)) {
      errors.add(
        CheckIssue(
          path,
          "Not one of the user's MCP servers. Use an id from "
          'mcp_servers_list, or remove it.',
        ),
      );
      return false;
    }
    if (!ctx.toolServers.containsKey(server)) {
      warnings.add(CheckIssue(path, toolServerMissing));
    }
    return true;
  }

  void _checkSettings(
    Object? settings,
    CheckContext ctx,
    CheckMode mode,
    List<CheckIssue> errors,
    List<CheckIssue> warnings,
  ) {
    if (settings == null) return;
    if (settings is! Map) {
      errors.add(const CheckIssue('agent.settings', 'Must be an object.'));
      return;
    }
    // 5. Safety: unknown keys are rejected, so a document cannot switch on a
    // capability this build does not list (agent editing included).
    for (final key in settings.keys) {
      if (!_settingsKeys.contains(key)) {
        errors.add(
          CheckIssue(
            'agent.settings.$key',
            'Unknown setting "$key". Known: temperature, reasoningEffort, '
                'tools, draw.',
          ),
        );
      }
    }
    final temp = settings['temperature'];
    if (settings.containsKey('temperature') &&
        temp != null &&
        (temp is! num || temp < 0 || temp > 2)) {
      errors.add(
        const CheckIssue(
          'agent.settings.temperature',
          'A number from 0 to 2, or null for the model default.',
        ),
      );
    }
    final effort = settings['reasoningEffort'];
    if (settings.containsKey('reasoningEffort') &&
        effort != null &&
        (effort is! String ||
            !ReasoningEffort.values.any((e) => e.name == effort))) {
      errors.add(
        CheckIssue(
          'agent.settings.reasoningEffort',
          'One of ${ReasoningEffort.values.map((e) => e.name).join(', ')}, '
              'or null for the model default.',
        ),
      );
    }
    final draw = settings['draw'];
    if (settings.containsKey('draw') && draw is! Map) {
      errors.add(const CheckIssue('agent.settings.draw', 'Must be an object.'));
    } else if (draw is Map) {
      for (final e in draw.entries) {
        final key = e.key;
        final value = e.value;
        if (!const {
          'size',
          'aspectRatio',
          'imageSize',
          'quality',
          'n',
        }.contains(key)) {
          errors.add(
            CheckIssue(
              'agent.settings.draw.$key',
              'Unknown Draw setting "$key".',
            ),
          );
        } else if (value != null &&
            (key == 'n'
                ? value is! int || value < 1 || value > 4
                : value is! String)) {
          errors.add(
            CheckIssue(
              'agent.settings.draw.$key',
              key == 'n'
                  ? 'An integer from 1 to 4, or null for the model default.'
                  : 'Text, or null for the model default.',
            ),
          );
        }
      }
    }
    final tools = settings['tools'];
    if (tools == null) return;
    if (tools is List) {
      _checkToolList(
        tools,
        'agent.settings.tools',
        ctx,
        mode,
        errors,
        warnings,
      );
    } else if (tools is Map) {
      for (final e in tools.entries) {
        final path = 'agent.settings.tools.${e.key}';
        if (_checkToolId(e.key, path, ctx, mode, errors, warnings) &&
            e.value is! bool) {
          errors.add(CheckIssue(path, 'true (on) or false (off).'));
        }
      }
    } else {
      errors.add(
        const CheckIssue(
          'agent.settings.tools',
          'A list of tool ids, or an object of tool id → true/false.',
        ),
      );
    }
  }

  String _unknownTool(Object? t) =>
      'Unknown tool ${_shownToolId(t)}. Known tools: '
      '${AgentToolIds.all.join(', ')}.';

  /// A tool id as a message names it: text quoted, a list or an object by
  /// its kind only, never written out, since one nested 100,000 lists deep
  /// would overflow the stack (AGT-59 line 2).
  static String _shownToolId(Object? t) => switch (t) {
    String() => "'$t'",
    List() => 'id (a list)',
    Map() => 'id (an object)',
    _ => '$t',
  };

  /// The system text the agent would send, for the size rule.
  String _composedSize(AgentDoc a, CheckContext ctx) {
    final skills = <Skill>[];
    for (final e in a.skills) {
      if (e.refId != null && ctx.skills[e.refId] != null) {
        skills.add(ctx.skills[e.refId]!);
      } else if (e.inline != null) {
        skills.add(e.inline!.toSkill(id: ''));
      }
    }
    final agent = a.toAgent(id: '', skillIds: const []);
    return AgentComposer.systemText(agent, skills);
  }

  void _sizeWarning(
    String text,
    int contextWindow,
    String path,
    List<CheckIssue> warnings,
  ) {
    final tokens = TokenEstimate.of(text);
    final large = contextWindow > 0
        ? tokens > contextWindow * sizeWarningShare
        : tokens > sizeWarningTokens;
    if (!large) return;
    warnings.add(
      CheckIssue(
        path,
        'About $tokens tokens are sent with every message'
        '${contextWindow > 0 ? ' (the model holds $contextWindow)' : ''}.',
      ),
    );
  }
}
