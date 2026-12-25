import 'dart:async';

import '../../core/list_search.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../domain/llm/llm.dart';
import '../agents/agent_checker.dart';
import '../agents/agent_registry.dart';
import '../agents/agent_schema.dart';
import 'mcp_server.dart';
import 'mcp_server_proposal.dart';

/// A document the helper handed to the Workshop with `document_propose`.
class ProposalDraft {
  const ProposalDraft({
    required this.id,
    required this.document,
    required this.summary,
    this.baseVersion,
    this.baseSnapshot,
  });

  final String id;
  final Map<String, Object?> document;
  final String summary;
  final String? baseVersion;
  final Map<String, Object?>? baseSnapshot;
}

/// `workshop`: the Workshop's internal MCP server (design §7.7).
///
/// Connected only to Workshop sessions and used only by the built-in helper.
/// Nothing the helper reads names the app (owner, 2026-11-26): its tools are
/// `workshop__<tool>`, and every document's format is in the helper's own
/// form both ways ([callTool]).
/// It reads agents, skills, the tool catalogue and the schema; it checks a
/// draft; and it proposes one, the deletion of an agent or skill (owner,
/// 2026-11-20, UNDO-AI.2 A), or an MCP server to add. It has no save tool:
/// [onPropose] hands the checked document to the Workshop, and only the
/// user's Apply writes it; [onProposeServer] puts a server's card in the
/// reply, and only the user's own setup in Settings adds it.
/// It cannot read API keys, providers, chats or the user's model list; of
/// the user's MCP servers it sees only ids, names and hosts ([servers]).
class BuddyAgentsServer extends McpServer {
  BuddyAgentsServer({
    required this.library,
    required this.onPropose,
    this.onProposeServer,
    this.servers,
    this.builtInSkill,
    this.checker = const AgentChecker(),
  });

  /// The current library, read fresh on every call.
  final AgentLibrary Function() library;

  /// Receives a checked proposal; returns its id.
  final FutureOr<String> Function(ProposalDraft draft) onPropose;

  /// Receives a checked MCP server proposal (request 35); returns its id.
  /// Null where nothing shows one: the tool then says so.
  final FutureOr<String> Function(McpServerProposal proposal)? onProposeServer;

  /// The MCP servers the user added on this device (their ids, names and
  /// addresses; never keys), read fresh on every call. Null: none.
  final Future<List<McpServerConfig>> Function()? servers;

  /// The helper's built-in skill [id] names, as its name and Markdown, or
  /// null (request 35, owner's choice C: read on demand through skill_get).
  final (String, String)? Function(String id)? builtInSkill;
  final AgentChecker checker;

  int _proposalSeq = 0;
  final _reads = <String, Map<String, Object?>>{};

  static String versionOf(DateTime? updatedAt) =>
      '${updatedAt?.microsecondsSinceEpoch ?? 0}';

  /// Restores a read already present in this route's draft or saved proposal.
  /// Acceptance still compares its version with the live library.
  void rememberRead(Map<String, Object?> snapshot, String version) {
    snapshot = AgentSchema.upgradeLegacy(snapshot);
    final isSkill = AgentSchema.formatOf(snapshot) == AgentSchema.skillFormat;
    final id = isSkill
        ? AgentSchema.parseSkill(snapshot).id
        : AgentSchema.parseAgent(snapshot).id;
    if (id != null) {
      _reads['${isSkill ? 'skill' : 'agent'}:$id:$version'] = snapshot;
    }
  }

  /// The prefix of the tools' names the model sees (`workshop__agent_get`):
  /// no app name (owner, 2026-11-26).
  static const serverName = 'workshop';

  @override
  String get name => serverName;

  /// Every call as the helper makes it: the formats it writes ("agent/2")
  /// in full for the tools, and the formats in what they return in its own
  /// form again ([AgentSchema.forModel]). Proposals, reads and revisions
  /// keep the full names.
  @override
  Future<McpToolResult> callTool(String name, Map<String, dynamic> args) async {
    final r = await super.callTool(
      name,
      AgentSchema.fromModel(args)! as Map<String, dynamic>,
    );
    return McpToolResult(
      AgentSchema.forModel(r.structured),
      isError: r.isError,
      text: r.text,
      display: r.display,
      links: r.links,
      images: r.images,
    );
  }

  CheckContext _ctx() {
    final lib = library();
    // The helper never learns about models: no model names, no context
    // window. The size rule then uses its fixed fallback threshold.
    return CheckContext(
      agents: {for (final a in lib.agents) a.id: a},
      skills: {for (final s in lib.skills) s.id: s},
    );
  }

  static const _docSchema = {
    'type': 'object',
    'description':
        'An ${AgentSchema.modelAgentFormat} or '
        '${AgentSchema.modelSkillFormat} document.',
  };

  @override
  late final List<McpTool> tools = [
    McpTool(
      name: 'agents_list',
      description:
          "List the user's Chat and Draw agents: id, name, avatar, description, surface, the "
          'names of their skills, and who created them.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'Optional text to filter by name or description.',
          },
        },
      },
      handler: (args) async {
        final lib = library();
        // Every word of the query, in any order, in the name or description,
        // as the Agents page finds them (owner, 2026-12-01, HELPER-LISTS A).
        final filter = ListSearch(args['query'] as String? ?? '');
        return McpToolResult({
          'agents': [
            for (final a in lib.agents)
              if (filter.matches([a.name, a.description]))
                {
                  'id': a.id,
                  'name': a.name,
                  'avatar': a.avatar,
                  'description': a.description,
                  'surface': a.surface.name,
                  'skills': [for (final s in lib.skillsOf(a)) s.name],
                  'origin': a.origin.name,
                },
          ],
        });
      },
    ),
    McpTool(
      name: 'agent_get',
      description:
          'Get one Chat or Draw agent as an ${AgentSchema.modelAgentFormat} '
          'document.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string'},
        },
        'required': ['id'],
      },
      handler: (args) async {
        final lib = library();
        final a = lib.agent(args['id'] as String);
        if (a == null) {
          return McpToolResult.error('No agent with id "${args['id']}".');
        }
        // The model pin is the user's choice and private to them: the helper
        // never sees or sets it. The agent's MCP servers come apart, as
        // `mcpServers` (server id → on), only those set up on this device
        // (requests 32, 35); the read itself is kept without them.
        final doc = AgentSchema.withoutToolServers(
          AgentSchema.emitAgent(a, skills: lib.skillsById, includeModel: false),
        );
        final version = versionOf(a.updatedAt);
        _reads['agent:${a.id}:$version'] = doc;
        final added = {for (final s in await _servers()) s.id};
        final servers = {
          for (final e in a.settings.tools.entries)
            if (AgentToolIds.mcpServerId(e.key) case final id?
                when added.contains(id))
              id: e.value,
        };
        return McpToolResult({
          ...doc,
          if (servers.isNotEmpty) 'mcpServers': servers,
          'version': version,
        });
      },
    ),
    McpTool(
      name: 'skills_list',
      description:
          "List the user's Markdown skill library: id, name, description, and "
          'the ids of agents using each skill. Read a skill with skill_get '
          'when its description does not say enough.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
        },
      },
      handler: (args) async {
        final lib = library();
        // As agents_list, and the Skills page (HELPER-LISTS A).
        final filter = ListSearch(args['query'] as String? ?? '');
        return McpToolResult({
          'skills': [
            for (final s in lib.skills)
              if (filter.matches([s.name, s.description]))
                {
                  'id': s.id,
                  'name': s.name,
                  'description': s.description,
                  'usedBy': [for (final a in lib.agentsUsing(s.id)) a.id],
                },
          ],
        });
      },
    ),
    McpTool(
      name: 'skill_get',
      description:
          'Get one Markdown skill as a ${AgentSchema.modelSkillFormat} '
          'document, or one of your built-in skills by its builtin: id.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string'},
        },
        'required': ['id'],
      },
      handler: (args) async {
        final id = args['id'] as String;
        // The helper's own skills (request 35, owner's choice C): read only
        // here, never listed, linked, versioned or proposed.
        if (builtInSkill?.call(id) case (final name, final text)) {
          return McpToolResult({
            'id': id,
            'name': name,
            'builtIn': true,
            'instructions': text,
            'note':
                'One of your built-in skills, not the user\'s: follow it; '
                'never link, reference or propose it.',
          });
        }
        final s = library().skill(id);
        if (s == null) {
          return McpToolResult.error('No skill with id "$id".');
        }
        final doc = AgentSchema.emitSkill(s);
        final version = versionOf(s.updatedAt);
        _reads['skill:${s.id}:$version'] = doc;
        return McpToolResult({...doc, 'version': version});
      },
    ),
    McpTool(
      name: 'tools_list',
      description:
          'The capabilities a Chat agent can turn on. Draw and skills grant no tools.',
      inputSchema: const {'type': 'object', 'properties': <String, Object?>{}},
      handler: (_) async => const McpToolResult({
        'tools': [
          {
            'id': AgentToolIds.web,
            'description':
                "Search the web with the user's engines and read public pages.",
          },
        ],
      }),
    ),
    McpTool(
      name: 'mcp_servers_list',
      description:
          'The MCP servers the user has added on this device: id, name and '
          'host. A Chat agent proposal can turn one on or off with '
          'settings.tools {"mcp:<id>": true or false}; other ids are dropped. '
          'To suggest a new server, use mcp_server_propose.',
      inputSchema: const {'type': 'object', 'properties': <String, Object?>{}},
      handler: (_) async => McpToolResult({
        'servers': [
          for (final s in await _servers())
            {'id': s.id, 'name': s.title, 'host': _helperHost(s)},
        ],
      }),
    ),
    McpTool(
      name: 'schema_get',
      description:
          'The JSON shape of an ${AgentSchema.modelAgentFormat} or '
          '${AgentSchema.modelSkillFormat} document, so you can write a valid '
          'one.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'kind': {
            'type': 'string',
            'enum': ['agent', 'skill'],
          },
        },
        'required': ['kind'],
      },
      handler: (args) async => McpToolResult(
        args['kind'] == 'agent' ? agentJsonSchema : skillJsonSchema,
      ),
    ),
    McpTool(
      name: 'document_check',
      description:
          'Check a draft document. Returns ok, or errors and warnings with '
          'paths. Fix every error, then call document_propose.',
      inputSchema: {
        'type': 'object',
        'properties': {'document': _docSchema},
        'required': ['document'],
      },
      handler: (args) async {
        final (doc, _, dropped, _) = await _splitServers(_doc(args));
        final json = checker.check(doc, _ctx(), CheckMode.workshop).toJson();
        return McpToolResult({
          ...json,
          if (dropped.isNotEmpty) 'droppedServers': dropped,
        });
      },
    ),
    McpTool(
      name: 'document_propose',
      description:
          'Propose a checked document to the user. They see a diff and choose '
          'what to apply; nothing is saved until they do. Give a one-line '
          'summary of why. To edit an existing agent or skill, include its id '
          'and baseVersion from agent_get or skill_get. Read once; read again only if stale.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'document': _docSchema,
          'baseVersion': {'type': 'string'},
          'summary': {
            'type': 'string',
            'description': 'One line: what changed and why.',
          },
        },
        'required': ['document', 'summary'],
      },
      handler: (args) async {
        final (doc, servers, dropped, draw) = await _splitServers(_doc(args));
        final result = checker.check(doc, _ctx(), CheckMode.workshop);
        if (!result.ok) {
          return McpToolResult({
            'proposed': false,
            ...result.toJson(),
          }, isError: true);
        }
        final isSkill = AgentSchema.formatOf(doc) == AgentSchema.skillFormat;
        final targetId = isSkill
            ? AgentSchema.parseSkill(doc).id
            : AgentSchema.parseAgent(doc).id;
        final version = args['baseVersion'] as String?;
        Map<String, Object?>? snapshot;
        if (targetId != null) {
          final lib = library();
          final updatedAt = isSkill
              ? lib.skill(targetId)?.updatedAt
              : lib.agent(targetId)?.updatedAt;
          final type = isSkill ? 'skill' : 'agent';
          snapshot = _reads['$type:$targetId:$version'];
          if (snapshot == null) {
            return McpToolResult.error(
              'This $type has not been read in this session; call ${type}_get and pass its version as baseVersion.',
            );
          }
          if (version != versionOf(updatedAt)) {
            return McpToolResult.error(
              'This $type changed since you read it; call ${type}_get again and pass its version as baseVersion.',
            );
          }
        }
        final id = await onPropose(
          ProposalDraft(
            id: 'p${DateTime.now().microsecondsSinceEpoch}${_proposalSeq++}',
            document: _withProposedServers(doc, servers),
            summary: (args['summary'] as String).trim(),
            baseVersion: version,
            baseSnapshot: snapshot,
          ),
        );
        return McpToolResult({
          'proposed': true,
          'proposalId': id,
          'warnings': [for (final w in result.warnings) w.toJson()],
          if (dropped.isNotEmpty)
            'droppedServers': [
              for (final id in dropped)
                // Why, so the helper says so (REG-276 line 24).
                draw
                    ? 'mcp:$id was left out: Draw agents can\'t use MCP '
                          'servers.'
                    : 'mcp:$id is not one of the user\'s MCP servers; it was '
                          'left out.',
            ],
          'note':
              'Shown to the user. Nothing is saved until they apply it. Do not '
              'repeat the document in your reply; summarise the change.',
        });
      },
    ),
    McpTool(
      name: 'item_delete_propose',
      description:
          'Propose deleting one agent or skill of the user\'s, by its type and '
          'id. They see what goes and choose whether to apply it; nothing is '
          'deleted until they do, and they can undo it for a few seconds '
          'after.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'type': {
            'type': 'string',
            'enum': ['agent', 'skill'],
          },
          'id': {'type': 'string'},
          'summary': {
            'type': 'string',
            'description': 'One line: why it goes.',
          },
        },
        'required': ['type', 'id'],
      },
      handler: (args) async {
        // Owner, 2026-11-20, UNDO-AI.2 A: what Undo of a round that created
        // an agent or skill asks the helper to propose.
        final type = args['type'], id = args['id'];
        if ((type != 'agent' && type != 'skill') || id is! String) {
          return McpToolResult.error('Give type "agent" or "skill" and an id.');
        }
        final lib = library();
        final String? name = type == 'skill'
            ? lib.skill(id)?.name
            : lib.agent(id)?.name;
        if (name == null) {
          return McpToolResult.error('No $type with id "$id".');
        }
        final summary = args['summary'];
        final proposalId = await onPropose(
          ProposalDraft(
            id: 'p${DateTime.now().microsecondsSinceEpoch}${_proposalSeq++}',
            document: {
              'format': ProposalPart.deletionFormat,
              'type': type,
              'id': id,
              'name': name,
            },
            summary: summary is String && summary.trim().isNotEmpty
                ? summary.trim()
                : 'Delete $name',
          ),
        );
        return McpToolResult({
          'proposed': true,
          'proposalId': proposalId,
          'note':
              'Shown to the user. Nothing is deleted until they apply it. Do '
              'not repeat it in your reply; say what goes.',
        });
      },
    ),
    McpTool(
      name: 'mcp_server_propose',
      description:
          'Suggest one MCP server for the user to add. They see a card with '
          'its name, address, who runs it and why; Set up opens the app\'s '
          'add-server page filled in, where they enter any key themselves, '
          'connect and save. Nothing is added until they do. Only remote '
          'Streamable HTTP servers, over HTTPS (http:// only for localhost, '
          'and for a local network address when auth is none); auth none, '
          'bearer (a token), '
          'header (a key in a named header) or url (a key in the address). '
          'A server not in the app\'s gallery and not confirmed official is '
          'shown with a third-party security warning. One call per server.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'name': {'type': 'string', 'description': 'At most 60 characters.'},
          'url': {
            'type': 'string',
            'description':
                'The full https:// Streamable HTTP endpoint, with no key, '
                'query or placeholder in it.',
          },
          'auth': {
            'type': 'string',
            'description':
                '${McpAuthKind.values.map((k) => k.name).join(', ')}. '
                'The app cannot sign in with OAuth.',
          },
          'headerName': {
            'type': 'string',
            'description': 'For auth "header": the header the key goes in.',
          },
          'publisher': {
            'type': 'string',
            'description': 'Who runs the server.',
          },
          'official': {
            'type': 'boolean',
            'description':
                'True only when the publisher is the company whose service '
                'the server connects to, and it runs the server itself.',
          },
          'publisherDomain': {
            'type': 'string',
            'description':
                'With official: the publisher\'s own domain (example.com). '
                'Shown as official only when url and sourceUrl are both on it.',
          },
          'sourceUrl': {
            'type': 'string',
            'description':
                'The https:// page where you found it: the vendor\'s docs '
                'or its registry entry.',
          },
          'keyHelp': {
            'type': 'string',
            'description':
                'In the user\'s language: what key or token they need and '
                'where to get it; empty when none.',
          },
          'summary': {
            'type': 'string',
            'description':
                'In the user\'s language, one line: what it lets them do.',
          },
        },
        'required': [
          'name',
          'url',
          'auth',
          'publisher',
          'sourceUrl',
          'summary',
        ],
      },
      handler: (args) async {
        final propose = onProposeServer;
        if (propose == null) {
          return McpToolResult.error('MCP servers cannot be proposed here.');
        }
        final problem = mcpProposalProblem(args);
        if (problem != null) {
          return McpToolResult({
            'proposed': false,
            'error': problem,
          }, isError: true);
        }
        final proposal = mcpProposalOf(
          'm${DateTime.now().microsecondsSinceEpoch}${_proposalSeq++}',
          args,
        );
        final id = await propose(proposal);
        // As the card shows it: Official needs the Public Suffix List
        // (REG-272.psl A).
        await mcpReadPublicSuffixList();
        final trust = mcpProposalTrust(proposal);
        return McpToolResult({
          'proposed': true,
          'proposalId': id,
          'shownAs': trust.name,
          'note': switch (trust) {
            McpProposalTrust.gallery =>
              'Shown as a server of the app\'s gallery.',
            McpProposalTrust.official =>
              'Shown as official, run by its publisher.',
            McpProposalTrust.thirdParty =>
              'Shown with a third-party security warning. Tell the user why '
                  'you still suggest it, and the risk, in one sentence.',
          },
        });
      },
    ),
  ];

  Map<String, Object?> _doc(Map<String, dynamic> args) {
    final d = args['document'];
    return d is Map<String, Object?> ? d : <String, Object?>{};
  }

  Future<List<McpServerConfig>> _servers() async =>
      await servers?.call() ?? const [];

  static String _helperHost(McpServerConfig server) {
    final host = Uri.tryParse(server.url)?.host ?? '';
    if (server.galleryId == null &&
        mcpAddressMayHoldSecret(Uri(scheme: 'https', host: host).toString())) {
      final labels = host.split('.');
      return labels.skip(labels.length - 2).join('.');
    }
    return host;
  }

  /// [doc] without its MCP server choices, which an agent document carries
  /// as `mcp:<id>` tools (or as agent_get's `mcpServers`), and those choices
  /// for servers on this device; the ids of the others, dropped (requests
  /// 32, 35); and whether it is a Draw agent, whose are all dropped: Draw
  /// has no tools.
  Future<(Map<String, Object?>, Map<String, bool>, List<String>, bool)>
  _splitServers(Map<String, Object?> doc) async {
    final body = doc['agent'];
    if (AgentSchema.formatOf(doc) != AgentSchema.agentFormat || body is! Map) {
      return (doc, const <String, bool>{}, const <String>[], false);
    }
    final chosen = <String, bool>{};
    final tools = body['settings'] is Map
        ? (body['settings'] as Map)['tools']
        : null;
    if (tools is Map) {
      for (final e in tools.entries) {
        final id = AgentToolIds.mcpServerId(e.key);
        if (id != null && e.value is bool) chosen[id] = e.value as bool;
      }
    } else if (tools is List) {
      for (final t in tools) {
        if (AgentToolIds.mcpServerId(t) case final id?) chosen[id] = true;
      }
    }
    final listed = body['mcpServers'];
    if (listed is Map) {
      for (final e in listed.entries) {
        if (e.key is String && e.value is bool) {
          chosen[e.key as String] = e.value as bool;
        }
      }
    }
    final stripped = AgentSchema.withoutToolServers({
      ...doc,
      'agent': {
        for (final e in body.cast<String, Object?>().entries)
          if (e.key != 'mcpServers') e.key: e.value,
      },
    });
    if (chosen.isEmpty) {
      return (stripped, const <String, bool>{}, const <String>[], false);
    }
    final id = body['id'];
    final draw =
        body['surface'] == AgentSurface.draw.name ||
        (body['surface'] == null &&
            id is String &&
            library().agent(id)?.surface == AgentSurface.draw);
    final added = draw
        ? const <String>{}
        : {for (final s in await _servers()) s.id};
    return (
      stripped,
      {
        for (final e in chosen.entries)
          if (added.contains(e.key)) e.key: e.value,
      },
      [
        for (final id in chosen.keys)
          if (!added.contains(id)) id,
      ],
      draw,
    );
  }

  /// [doc] carrying [servers] as its agent's `mcpServers`, how a proposal
  /// keeps them apart from its settings for the Changes pane.
  static Map<String, Object?> _withProposedServers(
    Map<String, Object?> doc,
    Map<String, bool> servers,
  ) => servers.isEmpty
      ? doc
      : {
          ...doc,
          'agent': {
            ...(doc['agent']! as Map).cast<String, Object?>(),
            'mcpServers': servers,
          },
        };
}

/// JSON Schema of a skill document (also the `new` entries of an agent), as
/// the helper writes it: format `skill/2` ([AgentSchema.modelSkillFormat]).
const skillJsonSchema = <String, Object?>{
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'title': AgentSchema.modelSkillFormat,
  'type': 'object',
  'additionalProperties': false,
  'required': ['format', 'name'],
  'properties': {
    'format': {'const': AgentSchema.modelSkillFormat},
    ..._skillProperties,
  },
};

const _skillProperties = <String, Object?>{
  'id': {'type': 'string', 'description': 'Present only when editing.'},
  'name': {'type': 'string', 'maxLength': 64, 'description': 'Unique.'},
  'avatar': {'type': 'string', 'description': 'One emoji.'},
  'description': {
    'type': 'string',
    'maxLength': 65536,
    'description': 'One line.',
  },
  'instructions': {
    'type': 'string',
    'description':
        'The complete Markdown body, including reference material. No separate knowledge or tool grants.',
  },
};

/// JSON Schema of an agent document, as the helper writes it: format
/// `agent/2` ([AgentSchema.modelAgentFormat]).
final agentJsonSchema = <String, Object?>{
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'title': AgentSchema.modelAgentFormat,
  'type': 'object',
  'required': ['format', 'agent'],
  'properties': {
    'format': {'const': AgentSchema.modelAgentFormat},
    'agent': {
      'type': 'object',
      'required': ['identity'],
      'properties': {
        'id': {'type': 'string', 'description': 'Present only when editing.'},
        'surface': {
          'enum': ['chat', 'draw'],
          'description':
              'Chat or Draw; omitted edits keep the existing surface.',
        },
        'identity': {
          'type': 'object',
          'required': ['name'],
          'properties': {
            'name': {'type': 'string', 'maxLength': 60},
            'avatar': {'type': 'string', 'description': 'One emoji.'},
            'description': {'type': 'string', 'maxLength': 160},
          },
        },
        'instructions': {'type': 'string'},
        'settings': {
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            'temperature': {
              'description': 'Chat only.',
              'type': ['number', 'null'],
              'minimum': 0,
              'maximum': 2,
            },
            'reasoningEffort': {
              'description': 'Chat only.',
              'enum': [
                for (final effort in ReasoningEffort.values) effort.name,
                null,
              ],
            },
            'tools': {
              'description':
                  'Chat only. Tool id → true (on) or false (off). An MCP '
                  'server the user added is "mcp:<id>", with an id from '
                  'mcp_servers_list; any other mcp: id is dropped.',
              'type': 'object',
              'properties': {
                AgentToolIds.web: {'type': 'boolean'},
              },
              'patternProperties': {
                '^mcp:.+\$': {'type': 'boolean'},
              },
              'additionalProperties': false,
            },
            'draw': {
              'type': 'object',
              'additionalProperties': false,
              'description':
                  'Draw only. Missing key keeps current; null requests the model default. Empty object clears overrides. Use concrete size OR aspectRatio + imageSize, not both families. Unsupported saved values are retained, not silently sent.',
              'properties': {
                'size': {
                  'type': ['string', 'null'],
                },
                'aspectRatio': {
                  'type': ['string', 'null'],
                },
                'imageSize': {
                  'type': ['string', 'null'],
                },
                'quality': {
                  'type': ['string', 'null'],
                },
                'n': {
                  'type': ['integer', 'null'],
                  'enum': [1, 2, 3, 4, null],
                  'description':
                      'Image count. Multiple images can require multiple billed calls.',
                },
              },
            },
          },
        },
        'skills': {
          'type': 'array',
          'description':
              'Skills in order. Reuse a library skill by id with {"ref": id}; '
              'write a new one with {"new": {…}}.',
          'items': {
            'oneOf': [
              {
                'type': 'object',
                'required': ['ref'],
                'properties': {
                  'ref': {'type': 'string'},
                },
              },
              {
                'type': 'object',
                'required': ['new'],
                'properties': {
                  'new': {
                    'type': 'object',
                    'additionalProperties': false,
                    'required': ['name'],
                    'properties': _skillProperties,
                  },
                },
              },
            ],
          },
        },
      },
      'allOf': [
        {
          'if': {
            'required': ['surface'],
            'properties': {
              'surface': {'const': 'draw'},
            },
          },
          'then': {
            'properties': {
              'settings': {
                'propertyNames': {
                  'enum': ['draw'],
                },
              },
            },
          },
        },
        {
          'if': {
            'required': ['surface'],
            'properties': {
              'surface': {'const': 'chat'},
            },
          },
          'then': {
            'properties': {
              'settings': {
                'propertyNames': {
                  'enum': ['temperature', 'reasoningEffort', 'tools'],
                },
              },
            },
          },
        },
      ],
    },
  },
};
