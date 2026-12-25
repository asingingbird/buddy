import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// DATA-59 line 11, "Workshop helper language" A (owner, 2026-11-26): the
/// helper replies in the language the user writes in, and the app's
/// language goes nowhere in what the Workshop sends. It was told "Reply to
/// the user in Simplified Chinese" (or "in English") by the app's language
/// on every turn. Each request goes through the real OpenAI-compatible
/// adapter to a local server and is read as it arrives.

/// Any Chinese character: the requests below are typed in English, so one
/// in a Chinese app's request came from the app's language.
final _han = RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]');

class _Request {
  _Request(this.body);
  final String body;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttp = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previousHttp);

  late HttpServer server;
  late List<_Request> seen;
  late AppDatabase db;
  late ProviderContainer c;

  /// The Workshop in an app in [lang], its helper on a local server that
  /// answers [rounds] in turn (each given the request's tool names), then
  /// "Done.".
  Future<void> start(
    String lang, [
    List<List<(String, Map<String, Object?>)> Function(String Function(String))>
        rounds =
        const [],
  ]) async {
    var round = 0;
    seen = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      final body = await utf8.decoder.bind(r).join();
      seen.add(_Request(body));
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
          : rounds[round++](tool);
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

  Future<void> finish() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    await server.close(force: true);
  }

  WorkshopController ctl() => c.read(workshopControllerProvider.notifier);

  /// Every string in the messages of the request [r].
  List<String> textsOf(_Request r) {
    final out = <String>[];
    void walk(Object? o) {
      if (o is String) out.add(o);
      if (o is List) o.forEach(walk);
      if (o is Map) o.values.forEach(walk);
    }

    walk((jsonDecode(r.body) as Map<String, dynamic>)['messages']);
    return out;
  }

  /// The system message of the request [r].
  String systemOf(_Request r) {
    final messages =
        (jsonDecode(r.body) as Map<String, dynamic>)['messages'] as List;
    return (messages.first as Map<String, dynamic>)['content'] as String;
  }

  for (final lang in ['en', 'zh']) {
    test('the helper is told to reply in the language the user writes in, '
        'naming none ($lang)', () async {
      await start(lang);
      addTearDown(finish);
      final instructions = ctl().helperInstructions;
      expect(
        instructions,
        contains(
          'Reply in the language the user writes in (with no words of '
          'theirs yet, the language of the User turns in a conversation '
          'they attached).',
        ),
      );
      expect(instructions, isNot(contains('Reply to the user in')));
      expect(instructions, isNot(contains('Simplified Chinese')));
      expect(instructions, isNot(contains('in English.')));
      // An app's message (Undo's) is answered in the user's language, not
      // the English it is written in.
      expect(
        instructions,
        contains(
          'Answer it in the language of the user\'s own messages, not the '
          'English it is written in.',
        ),
      );
    });
  }

  test(
    'a Chinese app and an English app send the helper the same requests',
    () async {
      /// Every request a session sends in an app in [lang]: a first request
      /// with an editor draft and an attached chat, Undo's, and a later one.
      Future<List<String>> run(String lang) async {
        await start(lang);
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
        await ctl().send(
          '',
          undoData: jsonEncode([
            {
              'type': 'skill',
              'id': 'probe-skill',
              'name': 'Probe',
              'action': 'edited',
              'earlier': {
                'format': AgentSchema.skillFormat,
                'id': 'probe-skill',
                'name': 'Probe',
                'instructions': 'Be brief.',
              },
              'changedSince': <String>[],
            },
          ]),
        );
        await ctl().send('Make it shorter');
        final bodies = [for (final r in seen) r.body];
        expect(bodies, hasLength(3));
        for (final r in seen) {
          expect(
            systemOf(r),
            contains('Reply in the language the user writes in'),
            reason: lang,
          );
        }
        await finish();
        return bodies;
      }

      final en = await run('en');
      final zh = await run('zh');
      for (var i = 0; i < en.length; i++) {
        expect(zh[i], en[i], reason: 'request ${i + 1}');
        expect(_han.hasMatch(zh[i]), isFalse, reason: 'request ${i + 1}');
      }
    },
  );

  test('Retry of a Turn on the app filed names it in English, in a Chinese '
      'app', () async {
    // The app files a Turn on, with its summary in the app's language for
    // Changes, when the user saves a server from a card; when its agent is
    // gone, Retry tells the helper the proposal no longer applies.
    await start('zh', [
      (tool) => [
        (
          tool('document_propose'),
          {
            'document': {
              'format': AgentSchema.modelSkillFormat,
              'name': 'Packing lists',
              'instructions': 'Group a packing list by day.',
            },
            'summary': 'New for trips',
          },
        ),
      ],
    ]);
    addTearDown(finish);
    await c
        .read(agentLoaderProvider)
        .saveAgent(
          const Agent(
            id: 'a',
            name: 'Trip planner',
            surface: AgentSurface.chat,
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
    ctl().start(target: const WorkshopTarget('agent', 'a'));
    await ctl().send('Write a packing-list skill, and find me a notes server.');
    final reply = c.read(workshopControllerProvider).messages.last;
    ctl().addServerToProposal(reply.id, 'notion-1', 'Notion');
    final zh = lookupAppLocalizations(const Locale('zh'));
    final turnOn = c.read(workshopControllerProvider).openProposal!;
    expect(WorkshopController.isTurnOn(turnOn), isTrue);
    // Changes still says it in the app's language.
    expect(turnOn.summary, zh.workshopMcpProposalTurnOn('Notion'));
    await c.read(agentLoaderProvider).deleteAgent('a');
    await c.read(agentRegistryProvider.notifier).refresh();

    final before = seen.length;
    await ctl().retry();
    // The helper's request, not a title's.
    final retried = [
      for (final r in seen.sublist(before))
        if (systemOf(r).startsWith('You are the Workshop helper')) r,
    ];
    expect(retried, hasLength(1));
    expect(
      textsOf(retried.single),
      contains(
        contains(
          'Your earlier answer to this request proposed "Turn on the MCP '
          'server with id notion-1 for this agent", which no longer applies',
        ),
      ),
    );
    for (final r in seen) {
      expect(_han.hasMatch(r.body), isFalse, reason: r.body);
    }
  });

  test('the Workshop guide says the helper replies in the language you '
      'write in', () {
    String text(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      text('website/content/en/tools/workshop.md'),
      contains('The helper replies in the language you write in.'),
    );
    expect(
      text('website/content/zh/tools/workshop.md'),
      contains('助手用你书写的语言回复。'),
    );
  });
}
