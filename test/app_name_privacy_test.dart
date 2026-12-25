import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/user_agent.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mcp_server.dart';

/// No request to a model or an outside service names the app (owner,
/// 2026-11-26: "we should not send model / api the app's name (buddy), if
/// model / api needs to know the sender, just refer as an app"): not its
/// name, its developer's (asingingbird), its website (asingingbird.github.io/buddy) or
/// its bundle id (io.github.asingingbird.*). Each request goes to a local server and is
/// read as it arrives: headers and body.
///
/// Photon's city search names it, the owner's one exception (2026-11-26,
/// Photon agent B: Photon asks apps to identify themselves), checked below;
/// Parallel's session id is random per run (another fix).
final _appName = RegExp(
  r'buddy|asingingbird|asingingbird',
  caseSensitive: false,
);

/// Each place [text] names the app, with some text around it.
List<String> _named(String text) => [
  for (final m in _appName.allMatches(text))
    text.substring(
      (m.start - 40).clamp(0, text.length),
      (m.end + 40).clamp(0, text.length),
    ),
];

class _Request {
  _Request(this.path, this.headers, this.body);
  final String path;
  final Map<String, String> headers;
  final String body;
  Map<String, dynamic> get json => jsonDecode(body) as Map<String, dynamic>;
  String get all => '$path\n${jsonEncode(headers)}\n$body';
}

Future<(HttpServer, List<_Request>)> _serve(
  FutureOr<void> Function(HttpRequest r, String body) answer,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <_Request>[];
  server.listen((r) async {
    final body = await utf8.decoder.bind(r).join();
    final headers = <String, String>{};
    r.headers.forEach((k, v) => headers[k] = v.join(', '));
    seen.add(_Request(r.uri.toString(), headers, body));
    await answer(r, body);
  });
  return (server, seen);
}

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => 'key';
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

class _NoSearch implements SearchService {
  @override
  Future<bool> get isConfigured async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The helper as an OpenAI-compatible stream: [calls] as one round of tool
/// calls, or the answer when there are none.
String _stream(List<(String, Map<String, Object?>)> calls) {
  if (calls.isEmpty) {
    return 'data: {"choices":[{"index":0,"delta":{"content":"Done."},'
        '"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n';
  }
  final delta = {
    'role': 'assistant',
    'tool_calls': [
      for (var i = 0; i < calls.length; i++)
        {
          'index': i,
          'id': 'call_${calls[i].$1}_$i',
          'type': 'function',
          'function': {
            'name': calls[i].$1,
            'arguments': jsonEncode(calls[i].$2),
          },
        },
    ],
  };
  return 'data: ${jsonEncode({
        'choices': [
          {'index': 0, 'delta': delta},
        ],
      })}\n\n'
      'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}'
      '\n\ndata: [DONE]\n\n';
}

class _NoYoudao implements YoudaoDictionaryService {
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p/m';
}

class _Capture implements LlmService {
  final requests = <ChatTurnRequest>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttp = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previousHttp);

  group('the Workshop helper, through the real adapter', () {
    late HttpServer server;
    late List<_Request> seen;
    late AppDatabase db;
    late ProviderContainer c;

    /// The helper's rounds: [rounds] in turn, each given the request's tool
    /// names (whatever their prefix) and the request itself.
    Future<void> start(
      String lang,
      List<
        List<(String, Map<String, Object?>)> Function(
          String Function(String) tool,
          Map<String, dynamic> request,
        )
      >
      rounds,
    ) async {
      var round = 0;
      (server, seen) = await _serve((r, body) async {
        final request = jsonDecode(body) as Map<String, dynamic>;
        final names = [
          for (final t in (request['tools'] as List?) ?? const [])
            ((t as Map)['function'] as Map)['name'] as String,
        ];
        String tool(String name) => names.singleWhere(
          (n) => n == name || n.endsWith('__$name'),
          orElse: () => name,
        );
        final calls = names.isEmpty || round >= rounds.length
            ? const <(String, Map<String, Object?>)>[]
            : rounds[round++](tool, request);
        r.response.headers.contentType = ContentType('text', 'event-stream');
        r.response.write(_stream(calls));
        await r.response.close();
      });
      db = AppDatabase(NativeDatabase.memory());
      final providers = ProviderRepo(db);
      final llm = LlmService(
        adapters: {
          ProviderKind.openAiCompatible: OpenAiAdapter(
            kind: ProviderKind.openAiCompatible,
          ),
        },
        providers: providers,
        keys: _Keys(),
        attachments: AttachmentStore(db),
        search: _NoSearch(),
      );
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          appLocalizationsProvider.overrideWithValue(
            lookupAppLocalizations(Locale(lang)),
          ),
        ],
      );
      await providers.upsertProvider(
        ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'http://127.0.0.1:${server.port}',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      c.listen(workshopControllerProvider, (_, _) {});
    }

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
      await server.close(force: true);
    });

    WorkshopController ctl() => c.read(workshopControllerProvider.notifier);

    void expectUnnamed() {
      expect(seen, isNotEmpty);
      for (final r in seen) {
        expect(_named(r.all), isEmpty, reason: r.path);
      }
    }

    for (final lang in ['en', 'zh']) {
      test('instructions, built-in skills, tools, their results and Undo '
          '($lang)', () async {
        await start(lang, [
          (tool, _) => [
            (tool('schema_get'), {'kind': 'agent'}),
            (tool('schema_get'), {'kind': 'skill'}),
            (tool('skill_get'), {'id': 'builtin:create-skills'}),
            (tool('skill_get'), {'id': 'builtin:add-mcp-servers'}),
            (tool('skill_get'), {'id': 'probe-skill'}),
          ],
          (tool, _) => [
            (
              tool('document_check'),
              {
                'document': {'format': 'nope'},
              },
            ),
            (tool('document_check'), {'document': <String, Object?>{}}),
            (
              tool('mcp_server_propose'),
              {
                'name': 'Old',
                'url': 'https://x.example.com/sse',
                'auth': 'none',
                'publisher': 'X',
                'sourceUrl': 'https://x.example.com/docs',
                'summary': 's',
              },
            ),
            (
              tool('mcp_server_propose'),
              {
                'name': 'OAuth',
                'url': 'https://x.example.com/mcp',
                'auth': 'oauth',
                'publisher': 'X',
                'sourceUrl': 'https://x.example.com/docs',
                'summary': 's',
              },
            ),
            (
              tool('mcp_server_propose'),
              {
                'name': 'Context7',
                'url': 'https://mcp.context7.com/mcp',
                'auth': 'none',
                'publisher': 'Upstash',
                'sourceUrl': 'https://context7.com',
                'summary': 's',
              },
            ),
          ],
        ]);
        final saved = await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 'probe-skill',
                name: 'Probe',
                instructions: 'Be brief.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        ctl().start(
          draftAgent: const Agent(
            id: 'unsaved',
            name: 'Tutor',
            surface: AgentSurface.chat,
            systemPrompt: 'Teach.',
          ),
          attachedChat: 'User: Hi\n\nAgent: Hello',
        );
        await ctl().send('Improve it');
        // Undo's request, with the records the app keeps of the round.
        await ctl().send(
          '',
          undoData: jsonEncode([
            {
              'type': 'skill',
              'id': saved.id,
              'name': 'Probe',
              'action': 'edited',
              'earlier': AgentSchema.emitSkill(saved),
              'changedSince': <String>[],
            },
          ]),
        );
        // The session again, as saved: its attached chat is read back
        // without the mark it is saved with.
        final id = c.read(workshopControllerProvider).sessionId!;
        ctl().start();
        await ctl().open(id);
        await ctl().send('Again');
        expect(seen, hasLength(5));
        expect(seen.last.body, contains('User: Hi'));
        final tools = [
          for (final t in seen.first.json['tools'] as List)
            ((t as Map)['function'] as Map)['name'] as String,
        ];
        expect(tools, contains('workshop__document_propose'));
        // What the helper read: the documents and the schema in its own
        // form, which it writes back.
        final all = seen.map((r) => r.body).join();
        expect(all, contains(r'\"format\": \"agent/2\"'));
        expect(all, contains(r'\"format\": \"skill/2\"'));
        expect(all, contains(r'\"const\": \"skill/2\"'));
        expect(all, contains(r'Use \\\"agent/2\\\" or \\\"skill/2\\\"'));
        expect(all, contains('[App] This message was written by the app'));
        expect(
          all,
          contains(
            RegExp(r'\\"earlier\\": \{\\n *\\"format\\": \\"skill/2\\"'),
          ),
        );
        expectUnnamed();
      });
    }

    test('a proposal written in the helper\'s form is filed in full, and '
        'the helper reads it back in its own form', () async {
      String? version;
      await start('en', [
        (tool, _) => [
          (tool('skill_get'), {'id': 'probe-skill'}),
        ],
        (tool, request) {
          for (final m in request['messages'] as List) {
            if ((m as Map)['role'] == 'tool') {
              version =
                  (jsonDecode(m['content'] as String) as Map)['version']
                      as String?;
            }
          }
          return [
            (
              tool('document_propose'),
              {
                'document': {
                  'format': 'skill/2',
                  'id': 'probe-skill',
                  'name': 'Probe',
                  'instructions': 'Be briefer.',
                },
                'baseVersion': version,
                'summary': 'Shorter',
              },
            ),
          ];
        },
      ]);
      await c
          .read(agentLoaderProvider)
          .saveSkill(
            const Skill(id: 'probe-skill', name: 'Probe', instructions: 'Hi.'),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      ctl().start(
        draftSkill: const Skill(id: 'draft', name: 'Draft', instructions: 'X'),
      );
      await ctl().send('Shorten Probe');
      final proposals = [
        for (final m in c.read(workshopControllerProvider).messages)
          ...m.proposals,
      ];
      expect(proposals.single.document['format'], AgentSchema.skillFormat);
      expect(proposals.single.document['instructions'], 'Be briefer.');
      // The next turn's system message shows the open proposal.
      await ctl().send('Thanks');
      final system =
          (seen.last.json['messages'] as List).first as Map<String, dynamic>;
      expect(system['content'], contains('"format": "skill/2"'));
      // The editor's draft skill, before the proposal took its place.
      final first =
          (seen.first.json['messages'] as List).first as Map<String, dynamic>;
      expect(first['content'], contains('"format": "skill/2"'));
      expectUnnamed();
    });
  });

  group('the Workshop tools', () {
    final server = BuddyAgentsServer(
      library: () => const AgentLibrary(
        skills: [Skill(id: 's1', name: 'Cite', instructions: 'Cite.')],
      ),
      onPropose: (d) => d.id,
    );

    test('read and check either form of a format', () async {
      for (final format in [
        AgentSchema.modelSkillFormat,
        AgentSchema.skillFormat,
      ]) {
        final r = await server.callTool('document_check', {
          'document': {'format': format, 'name': 'New', 'instructions': 'x'},
        });
        expect((r.structured! as Map)['ok'], isTrue, reason: format);
      }
      final legacy = await server.callTool('document_check', {
        'document': {'format': 'skill/1', 'name': 'New'},
      });
      expect(legacy.asText, contains(r'Unknown format \"skill/1\"'));
      expect(_named(legacy.asText), isEmpty);
    });

    test('forModel and fromModel rename only formats, at any depth', () {
      final full = {
        'format': AgentSchema.agentFormat,
        'name': AgentSchema.agentFormat,
        'items': [
          {'format': AgentSchema.skillFormat},
          {'format': 'buddy.delete/1'},
          {'format': 'other'},
        ],
      };
      final model = AgentSchema.forModel(full);
      expect(model, {
        'format': 'agent/2',
        'name': AgentSchema.agentFormat,
        'items': [
          {'format': 'skill/2'},
          {'format': 'delete/1'},
          {'format': 'other'},
        ],
      });
      expect(AgentSchema.fromModel(model), full);
    });
  });

  group('prompts', () {
    for (final lang in ['en', 'zh']) {
      test('Call, Free talk, topics, hints ($lang)', () {
        for (final level in CallLevel.values) {
          for (final prompt in [
            CallController.conversationPrompt(lang, level),
            CallController.conversationPrompt(lang, level, withHints: true),
            CallController.topicsPrompt(lang, level),
            CallController.hintsPrompt(
              lang: lang,
              level: level,
              lastAssistantTurn: 'Hi',
              topic: 'Travel',
            ),
          ]) {
            expect(_named(prompt), isEmpty);
          }
        }
        expect(_named(CallController.freeTalkPrompt(lang)), isEmpty);
      });

      test('Lookup\'s AI answer ($lang)', () async {
        final db = AppDatabase(NativeDatabase.memory());
        final llm = _Capture();
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            appLocalizationsProvider.overrideWithValue(
              lookupAppLocalizations(Locale(lang)),
            ),
            llmServiceProvider.overrideWithValue(llm),
            youdaoDictionaryServiceProvider.overrideWithValue(_NoYoudao()),
            dictionaryModelProvider.overrideWith(_LookupModel.new),
          ],
        );
        await c
            .read(dictionaryControllerProvider.notifier)
            .lookup('serendipity');
        expect(llm.requests, isNotEmpty);
        for (final r in llm.requests) {
          for (final m in r.messages) {
            expect(_named(m.text), isEmpty);
          }
        }
        c.dispose();
        await db.close();
      });
    }

    test('the daily sentence', () {
      expect(
        _named(
          dailySentencePrompt(
            kind: 'a novel',
            mood: 'hopeful',
            theme: 'friendship',
            avoid: const ['x'],
            seed: 1,
          ),
        ),
        isEmpty,
      );
    });
  });

  group('MCP servers', () {
    late FakeMcpServer server;
    tearDown(() => server.close());

    void expectUnnamed(FakeMcpRequest r) {
      expect(r.header('user-agent'), neutralUserAgent);
      expect(_named(jsonEncode(r.body)), isEmpty, reason: r.method);
      r.raw.headers.forEach((name, values) {
        expect(_named(values.join()), isEmpty, reason: name);
      });
    }

    test('a 2026 server gets a neutral agent and clientInfo', () async {
      server = await FakeMcpServer.start(
        modernHandler(tools: [fakeTool('search')]),
      );
      final client = McpClient(server.url);
      final list = await client.listTools();
      await client.callTool('search', {'q': 'x'}, tool: list.tools.single);
      final calls = [
        ...server.calls('tools/list'),
        ...server.calls('tools/call'),
      ];
      expect(calls, hasLength(2));
      calls.forEach(expectUnnamed);
      final meta = calls.last.params['_meta'] as Map;
      expect(meta['io.modelcontextprotocol/clientInfo'], {
        'name': 'app',
        'version': isNotEmpty,
      });
    });

    test('a 2025 server gets the same at initialize', () async {
      server = await FakeMcpServer.start((r) {
        if (r.header('mcp-protocol-version') == McpClient.modernVersion) {
          return r.json(r.error(-32600, 'Bad Request'), status: 400);
        }
        return legacyHandler(tools: [fakeTool('t')])(r);
      });
      await McpClient(server.url).listTools();
      final init = server.calls('initialize').single;
      expectUnnamed(init);
      expect((init.params['clientInfo'] as Map)['name'], 'app');
      server.calls('tools/list').forEach(expectUnnamed);
    });

    test('what the model gets when a server can\'t be used', () async {
      server = await FakeMcpServer.start(
        (r) => r.json(
          r.error(-32022, 'Unsupported protocol version', {
            'supported': ['2030-01-01'],
            'requested': McpClient.modernVersion,
          }),
          status: 400,
        ),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(
          isA<McpProtocolException>().having(
            (e) => _named(e.message),
            'names the app',
            isEmpty,
          ),
        ),
      );
      server = await FakeMcpServer.start(
        legacyHandler(version: 'bogus', tools: const []),
      );
      await expectLater(
        McpClient(server.url).listTools(),
        throwsA(
          isA<McpException>().having(
            (e) => _named(e.message),
            'names the app',
            isEmpty,
          ),
        ),
      );
      expect(_named(const McpInputRequiredException().message), isEmpty);
    });
  });

  test('Parallel\'s keyless search names no app', () async {
    final (server, seen) = await _serve((r, body) async {
      r.response.headers.contentType = ContentType.json;
      r.response.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'result': {
            'structuredContent': {'results': <Object>[]},
          },
        }),
      );
      await r.response.close();
    });
    addTearDown(() => server.close(force: true));
    await ParallelSearchBackend(sessionId: 'f' * 32).search(
      const SearchQuery('news'),
      apiKey: '',
      baseUrlOverride: 'http://127.0.0.1:${server.port}/mcp',
    );
    expect(seen, hasLength(3));
    expect(seen.first.json['params']['clientInfo'], {
      'name': 'app',
      'version': '1',
    });
    for (final r in seen) {
      expect(_named(r.all), isEmpty, reason: r.body);
    }
  });

  test('web_fetch, Scribe\'s page and a reply\'s picture send the neutral '
      'agent', () async {
    final (server, seen) = await _serve((r, body) async {
      if (r.uri.path.endsWith('.png')) {
        r.response.headers.contentType = ContentType('image', 'png');
        r.response.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
      } else {
        r.response.headers.contentType = ContentType.html;
        r.response.write('<html><title>T</title><body>Hi</body></html>');
      }
      await r.response.close();
    });
    addTearDown(() => server.close(force: true));
    final fetcher = WebFetcher(
      resolve: (_) async => [InternetAddress('93.184.215.14')],
      // https is refused, so the http address is read over http.
      connect: (address, port, host) => port == 443
          ? throw const SocketException('refused')
          : Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
    );
    await fetcher.fetch('http://example.com/page');
    await fetcher.fetchPage('http://example.com/other');
    await fetcher.fetchImage('http://example.com/a.png');
    expect(seen, hasLength(3));
    for (final r in seen) {
      expect(r.headers['user-agent'], neutralUserAgent);
      expect(_named(r.all), isEmpty, reason: r.path);
    }
  });

  test('the neutral agent names no app, version or system', () {
    expect(neutralUserAgent, 'Mozilla/5.0 (compatible)');
    expect(WebFetcher.userAgent, neutralUserAgent);
    expect(McpClient.userAgent, neutralUserAgent);
  });

  test('no text in the code that writes what goes to a model or a service '
      'names the app', () {
    // Imports, comments and identifiers (BuddyTool, mcpBuddyTools) aside,
    // every word these files send is checked. Photon's agent (the owner's
    // exception, Photon agent B) and Parallel's session id (another fix)
    // are in files not listed.
    const files = [
      'lib/features/agents/workshop/workshop_helper.dart',
      'lib/features/agents/workshop/helper_skills.dart',
      'lib/features/agents/workshop/workshop_controller.dart',
      'lib/features/agents/workshop/workshop_replies.dart',
      'lib/features/agents/workshop/chat_evidence.dart',
      'lib/services/mcp/buddy_agents_server.dart',
      'lib/services/mcp/mcp_server_proposal.dart',
      'lib/services/mcp/mcp_server.dart',
      'lib/services/mcp/mcp_client.dart',
      'lib/services/mcp/mcp_tool_source.dart',
      'lib/services/mcp/mcp_buddy_tools.dart',
      'lib/services/agents/agent_checker.dart',
      'lib/services/web/web_fetcher.dart',
      'lib/services/llm/llm_service.dart',
      'lib/services/llm/session_title.dart',
      'lib/services/llm/tools/web_fetch_tool.dart',
      'lib/services/llm/tools/buddy_tool.dart',
      'lib/features/chat/chat_controller.dart',
      'lib/features/chat/mcp_chat_tools.dart',
      'lib/features/call/call_controller.dart',
      'lib/features/call/call_correction_service.dart',
      'lib/features/call/pronunciation_critic.dart',
      'lib/features/translate/translate_controller.dart',
      'lib/features/ocr/ocr_screen_controller.dart',
      'lib/features/scribe/scribe_controller.dart',
      'lib/features/dictionary/dictionary_controller.dart',
      'lib/features/dictionary/explore_panel_controller.dart',
      'lib/features/draw/draw_controller.dart',
      'lib/core/user_agent.dart',
    ];
    // Saved with a session's attached chat and taken off when it is read
    // back (workshop_controller.dart, _attachMarker): never sent.
    const stored = {
      r"static const _attachMarker = '\u0000buddy-attached-chat\n';",
    };
    final identifier = RegExp(
      r'[A-Za-z_]*[Bb]uddy[A-Za-z_]+|[A-Za-z_]+[Bb]uddy[A-Za-z_]*',
    );
    for (final path in files) {
      final lines = File(path).readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//') ||
            line.startsWith('import ') ||
            line.startsWith('export ') ||
            line.startsWith('part ') ||
            stored.contains(line.trim())) {
          continue;
        }
        final code = lines[i].replaceAll(identifier, '');
        expect(_named(code), isEmpty, reason: '$path:${i + 1}');
      }
    }
  });
  test(
    'Photon is the only client whose agent names the app (Photon agent B)',
    () {
      final hits = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (f.readAsStringSync().contains("'Buddy/")) hits.add(f.path);
      }
      expect(hits, ['lib/services/weather/photon_geocoder.dart']);
      expect(
        File('lib/services/weather/photon_geocoder.dart').readAsStringSync(),
        contains("'Buddy/1.0 (+https://asingingbird.github.io/buddy/)'"),
      );
    },
  );
}
