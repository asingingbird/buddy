import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/workshop/attached_session_chip.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/agents/workshop/helper_skills.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Round 82, the nineteenth review's Workshop fixes that need no owner
/// choice:
///
/// * REG-274: the helper reads a built-in skill in every turn that needs it;
///   an earlier turn's read is not replayed, so "once per conversation" left
///   the turn that writes the skill without it.
/// * REG-276 line 24: a Draw agent's MCP server is dropped as Draw agents
///   can't use servers, not as one the user doesn't have.
/// * REG-276 line 20: an attached Draw card says the model's words once.
/// * AGT-45 line 3: Improve from this chat's chip writes its time in the
///   app's current language.
/// * REG-276 line 19: the attached session's preview follows the turns as
///   attached, not a re-reading of their text.
/// * REG-276 line 18: on Edit with AI, New session after an Apply works on
///   the saved agent, not the editor's values from before it.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  group('REG-274: the built-in skills are read in every turn that needs '
      'them', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _ScriptedLlm llm;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _ScriptedLlm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      await _model(c.read(providerRepoProvider));
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    test('turn 2 writes the skill: told to read it again, it does, and the '
        'read shows no line', () async {
      final ctl = c.read(workshopControllerProvider.notifier);
      c.listen(workshopControllerProvider, (_, _) {});
      ctl.start();
      // Turn 1 reads Create skills and asks one question, as it says to.
      llm.script = (_) => [
        _Call('workshop__skill_get', {
          'id': WorkshopHelperSkills.createSkillsId,
        }),
      ];
      await ctl.send('Write me a skill for recipe replies');
      // Turn 2, the answer: the skill is written.
      llm.script = (_) => [
        _Call('workshop__skill_get', {
          'id': WorkshopHelperSkills.createSkillsId,
        }),
        _Call('workshop__document_propose', {
          'document': {
            'format': AgentSchema.skillFormat,
            'name': 'Recipe replies',
            'instructions':
                'When the user asks for a recipe, list the '
                'ingredients first, in metric units.',
          },
          'summary': 'New skill',
        }),
      ];
      await ctl.send('Ingredients first, metric units');

      final turns = llm.requests.where((r) => r.extraTools.isNotEmpty);
      expect(turns, hasLength(2));
      final second = turns.last;
      // The first turn's read is not replayed in the second...
      expect(
        second.messages.skip(1).map((m) => m.text).join(),
        isNot(contains('### What a skill is in this app')),
      );
      // ...so its instructions must not say to read it only once.
      final system = second.messages.first.text;
      expect(system, isNot(contains('once per conversation')));
      expect(system, contains('every turn'));
      expect(system, contains('Read the matching one with skill_get'));
      // The second read is served, with the owner's rules, and leaves no
      // line: only the proposal's.
      final reads = [
        for (final r in llm.ran)
          if (r.$1.endsWith('__skill_get')) r.$2,
      ];
      expect(reads, hasLength(2));
      expect(reads.last, contains('Nothing runs.'));
      final reply = c.read(workshopControllerProvider).messages.last;
      expect(reply.tools.map((t) => t.tool), ['document_propose']);
      expect(reply.proposals.single.summary, 'New skill');
    });
  });

  group('REG-276 line 24: a Draw agent with an MCP server', () {
    final docs = McpServerConfig(
      id: 'srv',
      title: 'Docs',
      url: 'https://docs.example.com/mcp',
      createdAt: DateTime(2026, 11, 18),
    );
    BuddyAgentsServer server() => BuddyAgentsServer(
      library: () => const AgentLibrary(agents: [], skills: []),
      onPropose: (d) => d.id,
      servers: () async => [docs],
    );
    Future<List<String>> dropped(String surface, String id) async {
      final r = await server().callTool('document_propose', {
        'document': {
          'format': AgentSchema.agentFormat,
          'agent': {
            'surface': surface,
            'identity': {'name': 'Painter'},
            'settings': {
              'tools': {'mcp:$id': true},
            },
          },
        },
        'summary': 'New agent',
      });
      expect(r.isError, isFalse, reason: jsonEncode(r.structured));
      return [
        for (final s in (r.structured! as Map)['droppedServers'] as List? ?? [])
          s as String,
      ];
    }

    test('a server on this device: dropped as Draw agents can\'t use '
        'servers', () async {
      final reasons = await dropped('draw', 'srv');
      expect(reasons, hasLength(1));
      expect(reasons.single, contains('mcp:srv'));
      expect(reasons.single, contains("Draw agents can't use MCP servers"));
      expect(reasons.single, isNot(contains("not one of the user's")));
    });

    test('a Chat agent\'s unknown server: dropped as before', () async {
      expect(await dropped('chat', 'gone'), [
        "mcp:gone is not one of the user's MCP servers; it was left out.",
      ]);
      expect(await dropped('chat', 'srv'), isEmpty);
    });
  });

  group('REG-276 line 20: an attached Draw card says the model\'s words '
      'once', () {
    String card(List<String> notes) => drawEvidenceTranscript([
      (
        prompt: 'A cat poster',
        model: 'Gemini 2.5 Flash Image',
        modelRemoved: false,
        request: const {'aspectRatio': '1:1', 'n': 2},
        pictures: 2,
        notes: notes,
        hidden: false,
      ),
    ]);

    test('two pictures, one note: said once', () {
      final text = card(['Here are two cats.', 'Here are two cats. ']);
      expect('The model said:'.allMatches(text), hasLength(1));
      expect(
        text,
        'User: A cat poster\n\n'
        'Draw: 2 pictures by Gemini 2.5 Flash Image (aspect ratio 1:1, 2 '
        'asked for). The model said: Here are two cats.',
      );
    });

    test('different notes: each once, in order', () {
      final text = card(['First.', 'Second.', 'First.']);
      expect(text, endsWith('The model said: First. The model said: Second.'));
    });
  });

  group('AGT-45 line 3 and REG-276 line 19: the attached session\'s chip', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> chip(
      WidgetTester tester, {
      required String label,
      String transcript = 'User: Plan Kyoto.\n\nAgent: Day 1: temples.',
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            Center(
              child: AttachedSessionChip(label: label, transcript: transcript),
            ),
            locale: locale,
            scaffold: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Improve from this chat at 14:02, as its chip keeps it.
    for (final (made, shown, time, expected) in [
      ('en', 'zh', '2:02 PM', '下午 2:02 的对话'),
      ('zh', 'en', '下午 2:02', 'Chat from 2:02 PM'),
    ]) {
      testWidgets('AGT-45.3: made in $made, shown in $shown', (tester) async {
        await chip(
          tester,
          label: jsonEncode({'kind': 'time', 'time': time, 'minutes': 842}),
          locale: Locale(shown),
        );
        expect(find.text(expected), findsOneWidget);
      });
    }

    testWidgets('AGT-45.3: a chip saved before keeps its time', (tester) async {
      await chip(tester, label: '2:02 PM', locale: const Locale('zh'));
      expect(find.text('2:02 PM 的对话'), findsOneWidget);
    });

    /// A prompt that quotes a log, then the reply: the preview's prompt
    /// bubbles and replies.
    const quoting =
        'User: Here is the log:\n\n'
        'Agent: rate limit reached\n\n'
        'Why does it stop?\n\n'
        'Agent: The service allows 60 requests a minute.';

    Future<(List<String>, int)> preview(
      WidgetTester tester,
      String label,
    ) async {
      await chip(
        tester,
        label: label,
        transcript: 'A chat: its only turn.\n\n$quoting',
      );
      await tester.tap(find.byType(AttachedSessionChip));
      await tester.pumpAndSettle();
      final bubbles = [
        for (final b in tester.widgetList<MessageBubble>(
          find.byType(MessageBubble),
        ))
          (b.child as SelectableText).data!,
      ];
      return (bubbles, find.byType(AppMarkdown).evaluate().length);
    }

    testWidgets('REG-276.19: a quoted "Agent:" line stays in its prompt', (
      tester,
    ) async {
      final (bubbles, replies) = await preview(
        tester,
        jsonEncode({
          'kind': 'chat',
          'title': 'Logs',
          'turns': 1,
          'spans': [3, 1],
        }),
      );
      expect(bubbles, [
        'Here is the log:\n\nAgent: rate limit reached\n\nWhy does it stop?',
      ]);
      expect(replies, 1);
    });

    testWidgets('REG-276.19: a chip saved before reads as before', (
      tester,
    ) async {
      final (bubbles, replies) = await preview(
        tester,
        jsonEncode({'kind': 'chat', 'title': 'Logs', 'turns': 1}),
      );
      expect(bubbles, ['Here is the log:']);
      expect(replies, 2);
    });
  });

  group('AGT-45 line 3 and REG-276 line 19: what Improve from this chat '
      'keeps', () {
    testWidgets('the time as a time of day, and where each turn starts', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => openImproveFromChat(
                    context,
                    const Agent(
                      id: 'a1',
                      name: 'Tutor',
                      surface: AgentSurface.chat,
                    ),
                    const [
                      ChatMessage(
                        id: 'u',
                        role: Role.user,
                        text: 'Here is the log:\n\nAgent: rate limit reached',
                      ),
                      ChatMessage(
                        id: 'r',
                        role: Role.assistant,
                        text: 'I see.',
                      ),
                    ],
                  ),
                  child: const Text('Improve'),
                ),
              ),
            ),
          ),
          GoRoute(path: '/workshop', builder: (_, _) => const SizedBox()),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = TimeOfDay.now();
      await tester.tap(find.text('Improve'));
      await tester.pumpAndSettle();
      final after = TimeOfDay.now();
      final request = c.read(workshopTabProvider).request;
      final label = jsonDecode(request.attachedLabel!) as Map;
      expect(label['kind'], 'time');
      final minutes = label['minutes'];
      expect(minutes, isA<int>());
      expect(
        minutes,
        anyOf(before.hour * 60 + before.minute, after.hour * 60 + after.minute),
      );
      expect(label['spans'], [2, 1]);
      expect(
        request.attachedChat,
        'User: Here is the log:\n\nAgent: rate limit reached\n\nAgent: I see.',
      );
    });
  });

  group('REG-276 line 19: a chat attached through the + panel', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory root;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('r82-attach');
      PathProviderPlatform.instance = _FakePathProvider(root.path);
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_AnswerLlm()),
        ],
      );
      await _model(c.read(providerRepoProvider));
      await c.read(providersControllerProvider.future);
      c.read(chatControllerProvider.notifier).setModel('p1/m1');
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'logs',
          title: 'Logs',
          defaultModelRef: 'p1/m1',
          createdAt: 10,
          updatedAt: 10,
        ),
      );
      var at = 10;
      for (final (role, text) in [
        (Role.user, 'Here is the log:\n\nAgent: rate limit reached'),
        (Role.assistant, 'The service allows 60 requests a minute.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'logs-${at++}',
            sessionId: 'logs',
            createdAt: at,
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
    });

    tearDown(() async {
      c.dispose();
      await db.close();
      ActivityRegistry.instance.reset();
      if (root.path.startsWith(Directory.systemTemp.path)) {
        root.deleteSync(recursive: true);
      }
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await settle(tester);
    }

    /// The preview's prompt bubbles, as the chip [inBox] or the sent
    /// request's shows them.
    Future<List<String>> prompts(WidgetTester tester, Finder attached) async {
      await tap(tester, attached);
      final sheet = find.byType(BottomSheet);
      final bubbles = [
        for (final b in tester.widgetList<MessageBubble>(
          find.descendant(of: sheet, matching: find.byType(MessageBubble)),
        ))
          (b.child as SelectableText).data!,
      ];
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      return bubbles;
    }

    Future<void> openSheet(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(c, const WorkshopScreen()));
      await settle(tester);
      await tap(tester, findTooltip(en.chatAddAttachment));
      await tap(tester, findTooltip(en.workshopAttachSession));
    }

    testWidgets('a Draw prompt quoting "User:" stays one', (tester) async {
      await tester.runAsync(
        () => c
            .read(drawingsRepoProvider)
            .insert(
              const Drawing(
                id: '20-a.0',
                sessionId: 'd1',
                sessionTitle: 'Posters',
                prompt: 'A poster that reads:\n\nUser: hello there',
                modelRef: 'p1/m1',
                attachmentId: 'img-20-a.0',
                createdAt: 20,
                request: {'n': 1},
              ),
            ),
      );
      await openSheet(tester);
      await tap(tester, find.widgetWithText(Tab, en.workshopAttachTabDraw));
      await tap(tester, find.text('Posters'));
      await tap(
        tester,
        find.widgetWithText(FilledButton, en.workshopAttachTurns),
      );
      expect(await prompts(tester, find.byType(AttachedSessionChip)), [
        'A poster that reads:\n\nUser: hello there',
      ]);
    });

    testWidgets('the prompt stays one, in the box and once sent', (
      tester,
    ) async {
      await openSheet(tester);
      await tap(tester, find.text('Logs'));
      await tap(
        tester,
        find.widgetWithText(FilledButton, en.workshopAttachTurns),
      );
      final attached = find.byType(AttachedSessionChip);
      expect(await prompts(tester, attached), [
        'Here is the log:\n\nAgent: rate limit reached',
      ]);
      await tester.enterText(find.byType(TextField).last, 'fix it');
      await tester.pump();
      await tap(tester, findTooltip('Send'));
      expect(await prompts(tester, attached.first), [
        'Here is the log:\n\nAgent: rate limit reached',
      ]);
    });
  });

  group('REG-276 line 18: New session after an Apply on Edit with AI', () {
    late AppDatabase db;
    late Directory root;
    late _ScriptedLlm llm;
    final containers = <ProviderContainer>[];

    setUp(() async {
      root = Directory.systemTemp.createTempSync('r82-new-session');
      PathProviderPlatform.instance = _FakePathProvider(root.path);
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      await _model(ProviderRepo(db));
      llm = _ScriptedLlm();
    });

    tearDown(() async {
      for (final c in containers) {
        c.dispose();
      }
      containers.clear();
      await db.close();
      ActivityRegistry.instance.reset();
      if (root.path.startsWith(Directory.systemTemp.path)) {
        root.deleteSync(recursive: true);
      }
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester, Widget screen) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      containers.add(c);
      await tester.pumpWidget(l10nProviderHost(c, screen));
      await settle(tester);
    }

    ProviderContainer scope(WidgetTester tester) =>
        ProviderScope.containerOf(tester.element(find.byType(ChangesPane)));

    Future<void> applyProposed(
      WidgetTester tester,
      Map<String, Object?> document,
    ) async {
      final ctl = scope(tester).read(workshopControllerProvider.notifier);
      llm.script = (_) => [
        _Call('workshop__document_propose', {
          'document': document,
          'summary': 'Coach',
        }),
      ];
      await tester.runAsync(() => ctl.send('A patient coach'));
      await settle(tester);
      // Filed: the tool said so.
      expect(
        (jsonDecode(llm.ran.last.$2) as Map)['proposed'],
        isTrue,
        reason: llm.ran.last.$2,
      );
      final p = scope(tester).read(workshopControllerProvider).openProposal!;
      expect(
        await tester.runAsync(() => ctl.apply(p, ctl.sectionsOf(p).toSet())),
        isTrue,
      );
      await settle(tester);
    }

    Future<WorkshopState> newSession(WidgetTester tester) async {
      await tester.tap(findTooltip(en.workshopNewSession));
      await settle(tester);
      return scope(tester).read(workshopControllerProvider);
    }

    testWidgets('from New agent: it works on the agent just made', (
      tester,
    ) async {
      await open(
        tester,
        WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Be kind.',
          ),
        ),
      );
      await applyProposed(tester, {
        'format': AgentSchema.agentFormat,
        'agent': {
          'surface': 'chat',
          'identity': {'name': 'Coach'},
          'instructions': 'Be patient.',
        },
      });
      final made = scope(tester).read(workshopControllerProvider).target!;
      expect(made.type, 'agent');
      await tester.tap(findTooltip(en.workshopNewSession));
      await settle(tester);
      final s = scope(tester).read(workshopControllerProvider);
      expect(s.messages, isEmpty);
      expect(s.target?.id, made.id);
      expect(s.draftAgent, isNull);
      expect(find.text(en.workshopWorkingOn('Coach')), findsOneWidget);
      // And every New session after, with no Apply in between.
      final again = await newSession(tester);
      expect(again.target?.id, made.id);
      expect(again.draftAgent, isNull);
      final lib = scope(tester).read(agentLibraryProvider);
      expect(lib.agents.where((a) => a.name == 'Coach'), hasLength(1));
    });

    testWidgets('from New agent, a skill applied first: the editor\'s agent '
        'stays', (tester) async {
      await open(
        tester,
        WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Be kind.',
          ),
        ),
      );
      await applyProposed(tester, {
        'format': AgentSchema.skillFormat,
        'name': 'Plain answers',
        'instructions': 'Answer simply.',
      });
      expect(
        scope(tester).read(agentLibraryProvider).skills.map((s) => s.name),
        contains('Plain answers'),
      );
      final s = await newSession(tester);
      expect(s.target, isNull);
      expect(s.draftAgent?.name, 'Coach');
    });

    testWidgets('from New skill: it works on the skill just made', (
      tester,
    ) async {
      await open(
        tester,
        WorkshopScreen.forSkill(
          draft: const Skill(
            id: 'draftskill',
            name: 'Plain answers',
            instructions: 'Answer.',
          ),
        ),
      );
      await applyProposed(tester, {
        'format': AgentSchema.skillFormat,
        'name': 'Plain answers',
        'instructions': 'Answer simply.',
      });
      final made = scope(tester).read(workshopControllerProvider).target!;
      expect(made.type, 'skill');
      for (var i = 0; i < 2; i++) {
        final s = await newSession(tester);
        expect(s.target?.id, made.id);
        expect(s.draftSkill, isNull);
      }
    });

    testWidgets('a save from Open in editor counts as an Apply', (
      tester,
    ) async {
      await open(
        tester,
        WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Be kind.',
          ),
        ),
      );
      final sc = scope(tester);
      final ctl = sc.read(workshopControllerProvider.notifier);
      llm.script = (_) => [
        _Call('workshop__document_propose', {
          'document': {
            'format': AgentSchema.agentFormat,
            'agent': {
              'surface': 'chat',
              'identity': {'name': 'Coach'},
              'instructions': 'Be patient.',
            },
          },
          'summary': 'Coach',
        }),
      ];
      await tester.runAsync(() => ctl.send('A patient coach'));
      await settle(tester);
      final p = sc.read(workshopControllerProvider).openProposal!;
      // As the screen's Open in editor does, then the editor's Save.
      final draft = ctl.editorDraft(p, ctl.sectionsOf(p).toSet()) as Agent;
      final saved = (await tester.runAsync(() async {
        final base = await ctl.applyBase('agent', draft.id);
        final saved = await sc.read(agentLoaderProvider).saveAgent(draft);
        await sc.read(agentRegistryProvider.notifier).refresh();
        await ctl.editorSaved(p, saved, base: base);
        return saved;
      }))!;
      await settle(tester);
      for (var i = 0; i < 2; i++) {
        final s = await newSession(tester);
        expect(s.target?.id, saved.id);
        expect(s.draftAgent, isNull);
      }
    });

    testWidgets('an Apply to another agent leaves the editor\'s values', (
      tester,
    ) async {
      await tester.runAsync(
        () => AgentLoader(AgentRepo(db)).saveAgent(
          const Agent(id: 'b', name: 'Tutor', surface: AgentSurface.chat),
        ),
      );
      await open(
        tester,
        WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
          ),
        ),
      );
      await applyProposed(tester, {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'b',
          'identity': {'name': 'Tutor'},
          'instructions': 'Be patient.',
        },
      });
      expect(scope(tester).read(workshopControllerProvider).target?.id, 'b');
      await tester.tap(findTooltip(en.workshopNewSession));
      await settle(tester);
      final s = scope(tester).read(workshopControllerProvider);
      expect(s.target, isNull);
      expect(s.draftAgent?.name, 'Coach');
    });

    testWidgets('from a saved agent: it works on the saved version', (
      tester,
    ) async {
      await tester.runAsync(
        () => AgentLoader(AgentRepo(db)).saveAgent(
          const Agent(id: 'a', name: 'Coach', surface: AgentSurface.chat),
        ),
      );
      await open(
        tester,
        WorkshopScreen.forAgent(
          targetId: 'a',
          draft: const Agent(
            id: 'a',
            name: 'Coach',
            surface: AgentSurface.chat,
            systemPrompt: 'Unsaved words.',
          ),
        ),
      );
      await applyProposed(tester, {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a',
          'identity': {'name': 'Coach'},
          'instructions': 'Be patient.',
        },
      });
      for (var i = 0; i < 2; i++) {
        final s = await newSession(tester);
        expect(s.target?.id, 'a');
        expect(s.draftAgent, isNull);
      }
    });

    testWidgets('before any Apply, New session keeps the editor\'s values', (
      tester,
    ) async {
      await open(
        tester,
        WorkshopScreen.forAgent(
          draft: const Agent(
            id: 'draft',
            name: 'Coach',
            surface: AgentSurface.chat,
          ),
        ),
      );
      await tester.tap(findTooltip(en.workshopNewSession));
      await settle(tester);
      final s = scope(tester).read(workshopControllerProvider);
      expect(s.target, isNull);
      expect(s.draftAgent?.name, 'Coach');
    });
  });

  test('the zh catalog this file reads', () {
    expect(zh.workshopAttachedChatFrom('x'), 'x 的对话');
  });
}

Future<void> _model(ProviderRepo repo) async {
  await repo.upsertProvider(
    const ent.Provider(
      id: 'p1',
      name: 'P',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://example.com',
      keyRef: 'k',
    ),
  );
  await repo.upsertModel(
    const ent.Model(
      id: 'm1',
      providerId: 'p1',
      apiName: 'm1',
      displayName: 'M1',
      caps: ent.ModelCapabilities(tools: true),
    ),
  );
}

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _Call extends ToolCallStart {
  _Call(String name, this.args) : super('c1', name);
  final Map<String, Object?> args;
}

/// The tool loop's contract: the scripted model calls tools, they run, then
/// the model answers.
class _ScriptedLlm implements LlmService {
  List<LlmStreamEvent> Function(ChatTurnRequest req) script = (_) => const [];
  final requests = <ChatTurnRequest>[];

  /// Each tool the script ran, by name, with what it returned.
  final ran = <(String, String)>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (req.extraTools.isEmpty) {
      yield const TextDelta('A title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final tools = {for (final t in req.extraTools) t.name: t};
    for (final ev in script(req)) {
      if (ev is _Call) {
        final args = jsonDecode(jsonEncode(ev.args)) as Map<String, dynamic>;
        // An edit reads the agent first, for its baseVersion, as the helper
        // must.
        final edited = ((args['document'] as Map?)?['agent'] as Map?)?['id'];
        if (ev.name.endsWith('__document_propose') && edited is String) {
          final read = await tools['workshop__agent_get']!.run({
            'id': edited,
          }, const ToolContext());
          args['baseVersion'] = (jsonDecode(read.text) as Map)['version'];
        }
        final out = await tools[ev.name]!.run(args, const ToolContext());
        ran.add((ev.name, out.text));
        yield ToolRan(
          ev.name,
          query: out.summary,
          ok: out.ok,
          engineId: '',
          detail: out.text,
          input: args,
        );
      } else {
        yield ev;
      }
    }
    yield const TextDelta('Done.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Answers every request at once.
class _AnswerLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('an answer');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
