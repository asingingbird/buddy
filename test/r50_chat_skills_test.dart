import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/fake_mcp_server.dart';

/// Per-chat skills (AGENT_DESIGN §4.1, §4.2): the Skills choice in Chat and
/// the Workshop, an agent's skills as a preset beside the user's own, the
/// one system message they make, and the choice saved with the chat.
void main() {
  group('SkillChoice rules', () {
    test('picking an agent turns its skills on; the user\'s stay', () {
      final c = SkillChoice.none.toggled('mine', true).withAgent(['a', 'b']);
      expect(c.on, {'mine', 'a', 'b'});
      expect(c.fromAgent, {'a', 'b'});
    });

    test('leaving an agent turns off only what came from it', () {
      final c = SkillChoice.none.toggled('both', true).withAgent([
        'both',
        'a',
      ]).withoutAgent();
      expect(c.on, {'both'}, reason: 'the user chose "both" first');
      expect(c.fromAgent, isEmpty);
    });

    test('Reset turns the agent\'s skills back on, extras untouched', () {
      var c = SkillChoice.none.withAgent(['a', 'b']).toggled('x', true);
      c = c.toggled('a', false);
      expect(c.lacksAny(['a', 'b']), isTrue);
      c = c.withAgent(['a', 'b']);
      expect(c.on, {'a', 'b', 'x'});
      expect(c.lacksAny(['a', 'b']), isFalse);
    });

    test('an edited agent turns on what it gained, off what it dropped', () {
      final c = SkillChoice.none
          .withAgent(['a', 'b'])
          .toggled('mine', true)
          .agentChanged(['a', 'b'], ['a', 'c']);
      expect(c.on, {'a', 'c', 'mine'});
      expect(c.fromAgent, {'a', 'c'});
    });

    test('round-trips through its stored form', () {
      final c = SkillChoice.none.toggled('x', true).withAgent(['a']);
      expect(SkillChoice.fromJson(c.toJson()), c);
      expect(SkillChoice.fromJson('{broken'), isNull);
      expect(SkillChoice.fromJson(null), isNull);
    });

    test('keeps the agent\'s list so a later edit can be followed; a '
        'repeated id is listed and sent once', () {
      final c = SkillChoice.none.withAgent(['T', 'S']).toggled('S', false);
      final stored = SkillChoice.fromJson(c.toJson())!;
      expect(stored.agentSkills, ['T', 'S']);
      // Edited while closed: S dropped (the user had turned it off), B
      // gained; the user's choice to keep S off stands.
      final followed = stored.followAgent(['T', 'B']);
      expect(followed.on, {'T', 'B'});
      expect(followed.agentSkills, ['T', 'B']);
      expect(stored.followAgent(['T', 'S']).on, {'T'}, reason: 'no edit');
      final lib = [const Skill(id: 'A', name: 'A', instructions: 'a')];
      expect(
        SkillChoice.none.toggled('A', true).ordered(lib, ['A', 'A']),
        hasLength(1),
      );
    });
  });

  group('Chat', () {
    late AppDatabase db;
    late _CapturingLlm llm;
    late ProviderContainer container;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _CapturingLlm();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      final providers = container.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
        ),
      );
      await container.read(providersControllerProvider.future);
      final repo = container.read(agentRepoProvider);
      for (final (i, (id, body)) in [
        ('A', 'Alpha body'),
        ('B', 'Beta body'),
        ('S', 'Shared body'),
        ('T', 'Tutor body'),
      ].indexed) {
        await repo.upsertSkill(
          Skill(
            id: id,
            name: id,
            instructions: body,
            createdAt: DateTime(2026, 1, i + 1),
          ),
        );
      }
      final agents = container.read(agentsProvider.notifier);
      await agents.save(
        const Agent(
          id: 'tutor',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'Be patient.',
          skillIds: ['T', 'S'],
        ),
      );
      await agents.save(
        const Agent(
          id: 'coach',
          name: 'Coach',
          surface: AgentSurface.chat,
          systemPrompt: 'Be brief.',
          skillIds: ['B'],
        ),
      );
      await container.read(agentRegistryProvider.notifier).refresh();
      await container.read(agentsProvider.future);
    });

    tearDown(() async {
      await pumpEventQueue();
      container.dispose();
      await db.close();
    });

    ChatController chat() => container.read(chatControllerProvider.notifier);
    ChatState state() => container.read(chatControllerProvider);
    List<Message> systems() => [
      for (final m in llm.last!.messages)
        if (m.role == Role.system) m,
    ];
    String system() => systems().single.text;

    test('no agent and no skills: no system message', () async {
      chat().setModel('p1/m1');
      await chat().send('hello');
      expect(systems(), isEmpty);
    });

    test('no agent, two skills: exactly the Skills heading and both', () async {
      chat()
        ..setModel('p1/m1')
        ..setSkill('A', true)
        ..setSkill('B', true);
      await chat().send('hello');
      expect(system(), '# Skills\n\n## A\nAlpha body\n\n## B\nBeta body');
      expect(llm.last!.messages.first.role, Role.system);
    });

    test(
      'with an agent: its instructions, its skills, then the chat\'s',
      () async {
        chat()
          ..setModel('p1/m1')
          ..setSkill('A', true)
          ..setAgent('tutor');
        await chat().send('hello');
        expect(
          system(),
          'Be patient.\n\n# Skills\n\n## T\nTutor body\n\n## S\nShared body'
          '\n\n## A\nAlpha body',
        );
      },
    );

    test('turning an agent skill off changes this chat only; Reset and a new '
        'chat bring it back', () async {
      chat()
        ..setModel('p1/m1')
        ..setAgent('tutor')
        ..setSkill('T', false)
        ..setSkill('A', true);
      expect(chat().agentOverridden, isTrue);
      await chat().send('one');
      expect(system(), isNot(contains('## T')));
      final agent = await container.read(agentRepoProvider).byId('tutor');
      expect(agent!.skillIds, ['T', 'S'], reason: 'the agent is unchanged');

      chat().resetToAgent();
      expect(chat().agentOverridden, isFalse);
      await chat().send('two');
      expect(system(), contains('## T\nTutor body'));
      expect(system(), contains('## A\nAlpha body'), reason: 'extras stay');

      chat()
        ..setSkill('T', false)
        ..newSession();
      expect(state().skills.on, {'T', 'S'});
      await chat().send('three');
      expect(system(), contains('## T'));
      expect(system(), isNot(contains('## A')));
    });

    test('a skill the user chose and the agent has is sent once, and stays '
        'when the agent is left', () async {
      chat()
        ..setModel('p1/m1')
        ..setSkill('S', true)
        ..setAgent('tutor');
      await chat().send('one');
      expect('## S'.allMatches(system()).length, 1);

      chat().setAgent('coach');
      await chat().send('two');
      expect(system(), contains('## S\nShared body'), reason: 'the user\'s');
      expect(system(), isNot(contains('## T')), reason: 'came from Tutor');
      expect(system(), contains('## B\nBeta body'));

      chat().setAgent(null);
      await chat().send('three');
      expect(system(), '# Skills\n\n## S\nShared body');
    });

    test('the reverse: an agent\'s skill turns off with it unless the user '
        'turned it on themselves', () async {
      chat()
        ..setModel('p1/m1')
        ..setAgent('tutor')
        ..setSkill('A', true);
      await chat().send('one');
      expect('## S'.allMatches(system()).length, 1);

      chat().setAgent('coach');
      await chat().send('two');
      expect(system(), isNot(contains('## S')));
      expect(system(), contains('## A'), reason: 'the user\'s own stays');

      // Turned off and on again by the user: theirs from then on.
      chat()
        ..setAgent('tutor')
        ..setSkill('S', false)
        ..setSkill('S', true)
        ..setAgent('coach');
      await chat().send('three');
      expect('## S'.allMatches(system()).length, 1);
    });

    test('reopening a chat restores its skills', () async {
      chat()
        ..setModel('p1/m1')
        ..setAgent('tutor')
        ..setSkill('T', false)
        ..setSkill('B', true);
      await chat().send('hello');
      await pumpEventQueue();
      final id =
          (await container.read(sessionRepoProvider).allSessions()).single.id;
      chat().newSession();
      chat().setAgent(null);
      await chat().openSession(id);
      expect(state().skills.on, {'S', 'B'});
      expect(state().agentId, 'tutor');
      await chat().send('again');
      expect(
        system(),
        'Be patient.\n\n# Skills\n\n## S\nShared body\n\n## B\nBeta body',
      );
    });

    test(
      'a chat saved before skills were chosen starts from its agent',
      () async {
        await container
            .read(sessionRepoProvider)
            .upsertSession(
              const SessionRow(
                id: 'old',
                title: 'Old',
                agentId: 'tutor',
                defaultModelRef: 'p1/m1',
                createdAt: 1,
                updatedAt: 1,
              ),
            );
        await chat().openSession('old');
        expect(state().skills.on, {'T', 'S'});
      },
    );

    test('a skill edited in the library applies from the next message; a '
        'deleted one drops out', () async {
      chat()
        ..setModel('p1/m1')
        ..setSkill('A', true)
        ..setSkill('B', true);
      await chat().send('one');
      final repo = container.read(agentRepoProvider);
      final a = (await repo.skillById('A'))!;
      await repo.upsertSkill(a.copyWith(instructions: 'Alpha v2'));
      await repo.deleteSkill('B');
      await container.read(agentRegistryProvider.notifier).refresh();
      await chat().send('two');
      expect(system(), '# Skills\n\n## A\nAlpha v2');
    });

    test('Incognito may use skills; its choice is not saved', () async {
      chat()
        ..setModel('p1/m1')
        ..setIncognito(true)
        ..setSkill('A', true);
      await chat().send('private');
      expect(system(), '# Skills\n\n## A\nAlpha body');
      await pumpEventQueue();
      expect(await container.read(sessionRepoProvider).allSessions(), isEmpty);
    });

    test('a chat reopened after its agent\'s skills were edited follows the '
        'edit, with no Reset to agent', () async {
      chat()
        ..setModel('p1/m1')
        ..setAgent('tutor')
        ..setSkill('A', true);
      await chat().send('one');
      await pumpEventQueue();
      final id =
          (await container.read(sessionRepoProvider).allSessions()).single.id;
      chat()
        ..newSession()
        ..setAgent(null);
      final agents = container.read(agentsProvider.notifier);
      final tutor = (await container.read(agentRepoProvider).byId('tutor'))!;
      await agents.save(tutor.copyWith(skillIds: ['T', 'B']));
      await container.read(agentRegistryProvider.notifier).refresh();
      await pumpEventQueue();

      await chat().openSession(id);
      expect(state().skills.on, {'T', 'B', 'A'});
      expect(chat().agentOverridden, isFalse);
      await chat().send('two');
      expect(system(), contains('## B\nBeta body'));
      expect(system(), isNot(contains('## S')));
      await pumpEventQueue();
      final saved = await container.read(sessionRepoProvider).sessionById(id);
      expect(saved!.skills!.on, {'T', 'B', 'A'}, reason: 'saved as followed');
    });

    test('a chat reopened after its agent was deleted turns that agent\'s '
        'skills off and keeps the user\'s', () async {
      chat()
        ..setModel('p1/m1')
        ..setAgent('tutor')
        ..setSkill('A', true);
      await chat().send('one');
      await pumpEventQueue();
      final id =
          (await container.read(sessionRepoProvider).allSessions()).single.id;
      chat()
        ..newSession()
        ..setAgent(null);
      await container.read(agentRepoProvider).delete('tutor');
      await container.read(agentRegistryProvider.notifier).refresh();
      await pumpEventQueue();

      await chat().openSession(id);
      expect(state().agentId, isNull);
      expect(state().skills.on, {'A'});
      await chat().send('two');
      expect(system(), '# Skills\n\n## A\nAlpha body');
    });
  });

  group('Workshop', () {
    late AppDatabase db;
    late _CapturingLlm llm;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _CapturingLlm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      await _toolModel(c);
      final repo = c.read(agentRepoProvider);
      await repo.upsertSkill(
        Skill(
          id: 'A',
          name: 'A',
          instructions: 'Alpha body',
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await repo.upsertSkill(
        Skill(
          id: 'T',
          name: 'T',
          instructions: 'Tutor body',
          createdAt: DateTime(2026, 1, 2),
        ),
      );
      await c
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'tutor',
              name: 'Tutor',
              surface: AgentSurface.chat,
              skillIds: ['T'],
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
    WorkshopState st() => c.read(workshopControllerProvider);
    String system() => llm.requests.first.messages.first.text;

    test('the helper\'s instructions stay first and whole; the skills on '
        'follow under # Skills', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl()
        ..start()
        ..setSkill('A', true);
      expect(st().skills.on, {'A'}, reason: 'no preset without a target');
      await ctl().send('Make me a coach');
      final helper = ctl().helperInstructions;
      expect(
        system(),
        startsWith(
          '$helper${helper.endsWith('\n') ? '' : '\n'}'
          '\n# Skills\n\n## A\nAlpha body\n',
        ),
      );
      expect(system(), contains('Alpha body\n\n# Working on'));
      expect(llm.requests.first.messages.first.role, Role.system);
    });

    test('no skill on: the system message is as before', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      await ctl().send('Make me a coach');
      // Skill A's heading; the helper's own "## Add MCP servers" (request
      // 35) is part of its instructions.
      expect(system(), isNot(contains('## A\n')));
      expect(
        system(),
        startsWith('${ctl().helperInstructions}\n\n# Working on'),
      );
    });

    test('skills added to or removed from the target agent (an Apply) follow '
        'in the conversation, also when reopened', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      final repo = c.read(agentRepoProvider);
      await repo.upsertSkill(
        Skill(
          id: 'G',
          name: 'G',
          instructions: 'Gained body',
          createdAt: DateTime(2026, 1, 3),
        ),
      );
      Future<void> edit(List<String> skills) async {
        final tutor = (await repo.byId('tutor'))!;
        await c
            .read(agentsProvider.notifier)
            .save(tutor.copyWith(skillIds: skills));
        await c.read(agentRegistryProvider.notifier).refresh();
        await pumpEventQueue();
      }

      ctl()
        ..start(target: const WorkshopTarget('agent', 'tutor'))
        ..setSkill('A', true);
      await edit(['T', 'G', 'A']);
      expect(st().skills.on, {'T', 'G', 'A'});
      await edit(['A']);
      expect(st().skills.on, {'A'}, reason: 'A is the user\'s own');
      await ctl().send('Go on');
      final id = st().sessionId!;
      await pumpEventQueue();

      ctl().start();
      await edit(['A', 'G']);
      await ctl().open(id);
      expect(st().skills.on, {'A', 'G'}, reason: 'followed on reopen');
    });

    test('a target agent\'s skills come on, can be turned off for this '
        'conversation, and Reset brings them back', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start(target: const WorkshopTarget('agent', 'tutor'));
      expect(st().skills.on, {'T'});
      ctl()
        ..setSkill('T', false)
        ..setSkill('A', true);
      await ctl().send('Improve it');
      expect(system(), isNot(contains('## T')));
      ctl().resetSkills();
      expect(st().skills.on, {'T', 'A'});
      final id = st().sessionId!;
      await pumpEventQueue();

      ctl().start();
      expect(st().skills.on, isEmpty);
      await ctl().open(id);
      expect(st().skills.on, {'T', 'A'}, reason: 'saved with the session');
    });
  });

  test('a v5 database gains the sessions\' skill choice at v6, keeping its '
      'chats', () async {
    final root = await Directory.systemTemp.createTemp('skills-migration-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.customSelect('SELECT 1').get();
    await db.close();
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('ALTER TABLE sessions DROP COLUMN skill_choice');
    raw.execute(
      'INSERT INTO sessions (id, title, pinned, created_at, updated_at, kind) '
      "VALUES ('s1', 'Old chat', 0, 1, 1, 'chat')",
    );
    raw.execute('PRAGMA user_version = 5');
    raw.close();

    db = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final sessions = SessionRepo(db);
      final old = (await sessions.sessionById('s1'))!;
      expect(old.title, 'Old chat');
      expect(old.skills, isNull, reason: 'never chosen: the agent applies');
      await sessions.updateSkills('s1', SkillChoice.none.toggled('A', true));
      expect((await sessions.sessionById('s1'))!.skills!.on, {'A'});
    } finally {
      await db.close();
    }
  });

  group('MCP beside an agent', () {
    late AppDatabase db;
    late _CapturingLlm llm;
    late ProviderContainer c;
    late FakeMcpServer server;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _CapturingLlm();
      final tools = [fakeTool('query-docs', title: 'Query Documentation')];
      server = await FakeMcpServer.start(
        (r) => modernHandler(tools: tools, call: (_, _) => const {})(r),
      );
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
      await _toolModel(c);
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: 'ctx',
              title: 'Context7',
              url: server.url,
              galleryId: null,
              toolPolicy: {
                for (final t in tools)
                  t['name']! as String: McpToolPolicy(
                    on: true,
                    hash: McpToolInfo.fromJson(t)!.definitionHash,
                  ),
              },
              createdAt: DateTime(2026),
            ),
          );
      await c
          .read(agentsProvider.notifier)
          .save(
            Agent(
              id: 'docs',
              name: 'Docs',
              surface: AgentSurface.chat,
              settings: AgentSettings(tools: {AgentToolIds.mcp('ctx'): true}),
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await server.close();
      await db.close();
    });

    test('a server on in the chat and in the picked agent offers its tools '
        'once', () async {
      final chat = c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setMcpServer('ctx', true)
        ..setAgent('docs');
      await chat.send('Look it up');
      final names = [for (final t in llm.last!.extraTools) t.name];
      expect(names, hasLength(1));
      expect(names.single, contains('query-docs'));
    });
  });
}

/// A provider with one model that takes tools, loaded.
Future<void> _toolModel(ProviderContainer c) async {
  final providers = c.read(providerRepoProvider);
  await providers.upsertProvider(
    const ent.Provider(
      id: 'p1',
      name: 'P',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://example.com',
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
}

/// Captures the request a chat turn sent.
class _CapturingLlm implements LlmService {
  ChatTurnRequest? last;
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    last = req;
    requests.add(req);
    return Stream.fromIterable(const [
      TextDelta('ok'),
      StreamDone(FinishReason.stop),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}
