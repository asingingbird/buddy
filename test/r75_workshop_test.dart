import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Round 75, the owner's answers on the Workshop (2026-11-16):
/// REG-267 line 8 B (Retry of a reply that called a service makes a new
/// version), AGT-44 line 3 A (the approval card says session) and REG-267
/// line 18 A with the owner's note, "when undoing a round, the changes
/// already applied in this round should also be reverted".

/// One helper turn: an optional [document] proposed first (with
/// [summary]), approvals asked for, then [text].
class _Answer {
  const _Answer(
    this.text, {
    this.document,
    this.summary = '',
    this.approvals = const [],
  });
  final String text;
  final Map<String, Object?>? document;
  final String summary;
  final List<ToolApprovalRequest> approvals;
}

class _Llm extends Fake implements LlmService {
  final script = <_Answer>[];

  /// The records each Undo request carried, as the helper read them.
  final undone = <List<Map<String, Object?>>>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      yield const TextDelta('A title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final asked = req.messages.last.text;
    if (asked.contains('<undo>')) {
      undone.add(
        (jsonDecode(
                  asked.substring(
                    asked.indexOf('<undo>') + 6,
                    asked.indexOf('</undo>'),
                  ),
                )
                as List)
            .cast<Map<String, Object?>>(),
      );
      yield const TextDelta('I will put it back.');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final a = script.isEmpty ? const _Answer('Again.') : script.removeAt(0);
    for (final r in a.approvals) {
      await req.approveTool!(r);
    }
    if (a.document case final doc?) {
      // An edit reads the agent first, as the helper must.
      final id = (doc['agent'] as Map?)?['id'];
      String? version;
      if (id != null) {
        final read = req.extraTools.singleWhere(
          (t) => t.name.endsWith('__agent_get'),
        );
        final got = await read.run({'id': id}, const ToolContext());
        version = (jsonDecode(got.text) as Map)['version'] as String;
      }
      final tool = req.extraTools.singleWhere(
        (t) => t.name.endsWith('__document_propose'),
      );
      final result = await tool.run({
        'document': doc,
        'summary': a.summary,
        'baseVersion': ?version,
      }, const ToolContext());
      expect(result.ok, isTrue, reason: result.text);
      yield ToolRan(
        tool.name,
        query: '',
        ok: result.ok,
        engineId: '',
        detail: result.text,
      );
    }
    yield TextDelta(a.text);
    yield const StreamDone(FinishReason.stop);
  }
}

/// A Context7 tool on Ask when risky, as the approval card's tests have it.
class _Tool implements ThirdPartyTool {
  @override
  ToolApprovalPolicy get approval => ToolApprovalPolicy.askWhenRisky;
  @override
  String get name => 'Context7__query-docs';
  @override
  String get serverId => 'ctx';
  @override
  String get serverTitle => 'Context7';
  @override
  String get mcpName => 'query-docs';
  @override
  String get toolTitle => 'Query Documentation';
  @override
  bool get readOnly => false;
  @override
  bool get fromGallery => true;
  @override
  bool get destructiveHint => false;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: '', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('');
}

const _coach = Agent(
  id: 'a1',
  name: 'Coach',
  surface: AgentSurface.chat,
  systemPrompt: 'Be kind.',
);

void main() {
  late AppDatabase db;
  late _Llm llm;
  final containers = <ProviderContainer>[];

  ProviderContainer buddy() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    final providers = ProviderRepo(db);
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
    // The user's own server, saved in Settings.
    await McpServerRepo(db).upsert(
      McpServerConfig(
        id: 'gh',
        title: 'GitHub',
        url: 'https://gh.invalid/mcp',
        createdAt: DateTime(2026),
      ),
    );
    await AgentLoader(AgentRepo(db)).saveAgent(_coach);
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens session w1 in the Workshop of a fresh Buddy (a fresh one stands
  /// for a restart).
  Future<void> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        buddy(),
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
  }

  ProviderContainer screen(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(ChangesPane)));

  Future<void> send(WidgetTester tester, String text) async {
    final ctl = screen(tester).read(workshopControllerProvider.notifier);
    await tester.runAsync(() => ctl.send(text));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<void> applyOpen(WidgetTester tester) async {
    final ctl = screen(tester).read(workshopControllerProvider.notifier);
    final p = screen(tester).read(workshopControllerProvider).openProposal!;
    expect(
      await tester.runAsync(() => ctl.apply(p, ctl.sectionsOf(p).toSet())),
      isTrue,
    );
    await settle(tester);
  }

  /// Taps Undo, checks the dialog's body, and confirms.
  Future<void> undo(WidgetTester tester, String body) async {
    final l10n = AppLocalizations.of(tester.element(find.byType(ChangesPane)));
    await tester.tap(findTooltip(l10n.actionUndo));
    await tester.pumpAndSettle();
    expect(find.text(body), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, l10n.actionUndo));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<Agent?> agent(WidgetTester tester, String id) =>
      tester.runAsync<Agent?>(() => AgentRepo(db).byId(id));

  Future<List<Skill>> skills(WidgetTester tester) async =>
      (await tester.runAsync(() => AgentRepo(db).allSkills()))!;

  Future<List<AgentRevision>> revisions(
    WidgetTester tester,
    String type,
    String id,
  ) async =>
      (await tester.runAsync(() => AgentRepo(db).revisionsFor(type, id)))!;

  Future<List<StoredMessage>> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => SessionRepo(db).messagesFor('w1')))!;

  /// A round whose reply was stopped, with [steps] as the MCP calls made.
  Future<void> seedStopped(List<ToolStep> steps) async {
    final sessions = SessionRepo(db);
    await sessions.insertMessage(
      const StoredMessage(
        id: 'w1_u1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('File the bug')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'w1_a1',
        sessionId: 'w1',
        createdAt: 2,
        incomplete: true,
        versions: [
          StoredMessageVersion(
            text: 'Filing it now.',
            modelRef: 'p1/m1',
            incomplete: true,
            toolSteps: steps,
          ),
        ],
        message: const Message(
          role: Role.assistant,
          parts: [TextPart('Filing it now.')],
          modelRef: 'p1/m1',
        ),
      ),
    );
  }

  group('REG-267.8 B: Retry of a stopped reply', () {
    const stoppedCall = ToolStep(
      serverId: 'gh',
      server: 'GitHub',
      tool: 'create_issue',
      ok: false,
      stopped: true,
    );

    testWidgets('one that called a service gets a new version: 2/2 shows the '
        'new answer, and ‹ goes back to version 1 with its call card', (
      tester,
    ) async {
      await seedStopped(const [stoppedCall]);
      await open(tester);
      expect(find.text('MCP tools · 1 call'), findsOneWidget);

      llm.script.add(const _Answer('Here you go.'));
      await tester.tap(findTooltip('Retry'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      expect(find.text('Here you go.'), findsOneWidget);
      expect(find.text('MCP tools · 1 call'), findsNothing);

      await tester.tap(find.byIcon(AppIcons.navPrev));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('Filing it now.'), findsOneWidget);
      expect(find.text('MCP tools · 1 call'), findsOneWidget);

      final saved = (await stored(tester)).last;
      expect(saved.versions, hasLength(2));
      expect(saved.versions!.first.toolSteps.single.stopped, isTrue);
      expect(saved.versions!.last.text, 'Here you go.');
    });

    testWidgets('one that touched nothing still restarts in place, no 1/2', (
      tester,
    ) async {
      await seedStopped(const []);
      await open(tester);
      llm.script.add(const _Answer('Here you go.'));
      await tester.tap(findTooltip('Retry'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('Filing it now.'), findsNothing);
      expect(find.text('Here you go.'), findsOneWidget);
      expect(find.text('1/2'), findsNothing);
      expect(find.text('2/2'), findsNothing);
      expect((await stored(tester)).last.versions, hasLength(1));
    });
  });

  // CHAT-54.3 B (owner, 2026-11-26): a tool call's Input has Save beside
  // its Copy, in the Workshop as in Chat, writing the JSON Copy gives.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('CHAT-54.3 B: a Workshop tool call\'s Input has Copy and '
        'Save, in ${locale.languageCode}', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      await seedStopped(const [
        ToolStep(
          serverId: 'gh',
          server: 'GitHub',
          tool: 'create_issue',
          ok: true,
          input: {'title': 'Crash', 'body': 'Steps:\n1. Open'},
          output: 'Created #12',
        ),
      ]);
      await open(tester, locale: locale);
      await tester.tap(
        find.text('${l10n.mcpStepsTitle} · ${l10n.mcpStepCount(1)}'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('create_issue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('${l10n.mcpStepInput} · 2'));
      await tester.pumpAndSettle();
      final actions = find.descendant(
        of: find.byType(McpToolStepDetails),
        matching: find.byType(MessageActions),
      );
      expect(actions, findsOneWidget);
      final copy = tester.widget<CopyButton>(
        find.descendant(of: actions, matching: find.byType(CopyButton)),
      );
      final save = tester.widget<SaveToFileButton>(
        find.descendant(of: actions, matching: find.byType(SaveToFileButton)),
      );
      expect(
        save.text,
        '{\n  "title": "Crash",\n  "body": "Steps:\\n1. Open"\n}',
      );
      expect(save.text, copy.text);
      expect(save.suggestedName, 'code.json');
      expect(save.stamped, isTrue);
      expect(
        find.descendant(of: actions, matching: findTooltip(l10n.actionSave)),
        findsOneWidget,
      );
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-44.3 A: the Workshop\'s approval card says session, for '
        'a tool on Ask when risky and for a web page, in '
        '${locale.languageCode}', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      await SettingsRepo(db).setBool('workshop.webEnabled', true);
      llm.script.add(
        _Answer(
          'Done.',
          approvals: [
            ToolApprovalRequest.thirdParty(_Tool(), const {'q': 'riverpod'}),
            const ToolApprovalRequest(
              toolName: 'web_fetch',
              toolTitle: 'web_fetch',
              input: {'url': 'https://example.org/docs'},
            ),
          ],
        ),
      );
      await open(tester, locale: locale);
      final ctl = screen(tester).read(workshopControllerProvider.notifier);
      final sent = ctl.send('Look it up');
      await settle(tester);
      // Each card is answered before the notes are checked, so a failed
      // check never leaves the reply waiting.
      final cards = find.byType(McpApprovalCard).evaluate().length;
      final toolNotes = (
        find.text(l10n.mcpApprovalOutsideNoteSession).evaluate().length,
        find.text(l10n.mcpApprovalOutsideNote).evaluate().length,
      );
      await tester.tap(find.text(l10n.mcpApprovalDeny));
      await settle(tester);
      final pageNotes = (
        find.text(l10n.mcpApprovalOpenNoteSession).evaluate().length,
        find.text(l10n.mcpApprovalOpenNote).evaluate().length,
      );
      await tester.tap(find.text(l10n.mcpApprovalDeny));
      await settle(tester);
      await tester.runAsync(() => sent);
      await tester.pumpAndSettle();
      expect(cards, 1);
      expect(toolNotes, (1, 0), reason: '(session note, chat note)');
      expect(pageNotes, (1, 0), reason: '(session note, chat note)');
      expect(find.text('Done.'), findsOneWidget);
    });
  }

  // REG-267.18's Buddy-side revert went with the owner's UNDO-AI A2
  // (2026-11-20): Undo under a round that applied something now asks the
  // helper, with what each Apply replaced; these are its rounds, so asked.
  group('UNDO-AI A2 (was REG-267.18): Undo of an applied round asks the '
      'helper with what each Apply replaced', () {
    /// Taps Undo under the last reply: no dialog, and the helper is asked.
    Future<Map<String, Map<String, Object?>>> askUndo(
      WidgetTester tester,
    ) async {
      final l10n = AppLocalizations.of(
        tester.element(find.byType(ChangesPane)),
      );
      await tester.tap(findTooltip(l10n.actionUndo));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text(l10n.workshopUndoTitle), findsNothing);
      return {for (final i in llm.undone.last) '${i['type']}:${i['name']}': i};
    }

    Map<String, Object?> earlier(Map<String, Object?> item) =>
        ((item['earlier']! as Map)['agent']! as Map).cast<String, Object?>();

    testWidgets('an applied agent change, with a new skill and an MCP server '
        'it turned on: the earlier version has the server explicitly off, '
        'the new skill is listed as made, and nothing is reverted', (
      tester,
    ) async {
      llm.script.add(
        const _Answer(
          'Stricter, with a skill.',
          summary: 'Make the coach strict',
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a1',
              'identity': {'name': 'Coach'},
              'instructions': 'Be strict.',
              'skills': [
                {
                  'new': {'name': 'Drills', 'instructions': 'Set drills.'},
                },
              ],
              'mcpServers': {'gh': true},
            },
          },
        ),
      );
      await open(tester);
      await send(tester, 'Make it strict');
      await applyOpen(tester);
      final applied = (await agent(tester, 'a1'))!;
      expect(applied.settings.tools[AgentToolIds.mcp('gh')], isTrue);

      final items = await askUndo(tester);
      final coach = items['agent:Coach']!;
      expect(coach['action'], 'edited');
      expect(earlier(coach)['instructions'], 'Be kind.');
      expect(earlier(coach)['mcpServers'], {'gh': false});
      expect(earlier(coach)['skills'] ?? const [], isEmpty);
      expect(items['skill:Drills']!['action'], 'created');
      // Buddy reverts nothing; the helper's proposals would.
      expect((await agent(tester, 'a1'))!.systemPrompt, 'Be strict.');
      expect(await skills(tester), hasLength(1));
      expect(await revisions(tester, 'agent', 'a1'), hasLength(1));
      expect(
        (await tester.runAsync(
          () => McpServerRepo(db).all(),
        ))!.map((s) => s.id),
        ['gh'],
      );
    });

    testWidgets('an applied new skill is listed as made, and stays until a '
        'deletion is applied', (tester) async {
      llm.script.add(
        const _Answer(
          'A skill for it.',
          summary: 'Add a drills skill',
          document: {
            'format': AgentSchema.skillFormat,
            'name': 'Drills',
            'instructions': 'Set drills.',
          },
        ),
      );
      await open(tester);
      await send(tester, 'Make a drills skill');
      await applyOpen(tester);
      final items = await askUndo(tester);
      expect(items.keys, ['skill:Drills']);
      expect(items['skill:Drills']!['action'], 'created');
      expect(await skills(tester), hasLength(1));
    });

    testWidgets('nothing applied: the plain body, and everything stays as it '
        'is', (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      llm.script.add(
        const _Answer(
          'Stricter.',
          summary: 'Make the coach strict',
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a1',
              'identity': {'name': 'Coach'},
              'instructions': 'Be strict.',
            },
          },
        ),
      );
      await open(tester);
      await send(tester, 'Make it strict');
      expect(
        screen(tester).read(workshopControllerProvider).openProposal,
        isNotNull,
      );
      expect(
        en.workshopUndoBody,
        'Your last message and its reply, with every version, are removed, '
        'and the message goes back in the message box.',
      );
      await undo(tester, en.workshopUndoBody);
      expect((await agent(tester, 'a1'))!.systemPrompt, 'Be kind.');
      expect(await revisions(tester, 'agent', 'a1'), isEmpty);
      expect(await stored(tester), isEmpty);
    });

    testWidgets('a restart between Apply and Undo keeps the records, in '
        'Chinese', (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      llm.script.add(
        const _Answer(
          'Stricter.',
          summary: 'Make the coach strict',
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a1',
              'identity': {'name': 'Coach'},
              'instructions': 'Be strict.',
            },
          },
        ),
      );
      await open(tester, locale: const Locale('zh'));
      await send(tester, 'Make it strict');
      await applyOpen(tester);
      // A fresh Buddy on the same database.
      await open(tester, locale: const Locale('zh'));
      final items = await askUndo(tester);
      expect(earlier(items['agent:Coach']!)['instructions'], 'Be kind.');
      expect(
        find.text(zh.workshopUndoRequested(zh.workshopUndoItem('Coach'))),
        findsOneWidget,
      );
    });

    Map<String, Object?> coach(
      String instructions, {
      List<Object?>? skills,
      Map<String, bool>? mcp,
    }) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'id': 'a1',
        'identity': {'name': 'Coach'},
        'instructions': instructions,
        'skills': ?skills,
        'mcpServers': ?mcp,
      },
    };

    testWidgets('several Applies in one round (one of them a Retry\'s): the '
        'helper gets the version from before the round', (tester) async {
      llm.script.addAll([
        _Answer(
          'Stricter.',
          summary: 'Strict',
          document: coach('Be strict.', mcp: {'gh': true}),
        ),
        _Answer(
          'Firmer.',
          summary: 'Firm',
          document: coach(
            'Be firm.',
            skills: [
              {
                'new': {'name': 'Drills', 'instructions': 'Set drills.'},
              },
            ],
          ),
        ),
      ]);
      await open(tester);
      await send(tester, 'Stricter');
      await applyOpen(tester);
      await tester.tap(findTooltip('Retry'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      await applyOpen(tester);
      expect((await agent(tester, 'a1'))!.systemPrompt, 'Be firm.');

      final items = await askUndo(tester);
      final first = earlier(items['agent:Coach']!);
      expect(first['instructions'], 'Be kind.');
      expect(first['mcpServers'], {'gh': false});
      expect(items['skill:Drills']!['action'], 'created');
      expect((await agent(tester, 'a1'))!.systemPrompt, 'Be firm.');
    });

    testWidgets('a save from Open in editor counts as an Apply', (
      tester,
    ) async {
      final en = lookupAppLocalizations(const Locale('en'));
      llm.script.add(
        _Answer('Stricter.', summary: 'Strict', document: coach('Be strict.')),
      );
      await open(tester);
      await send(tester, 'Stricter');
      await tester.tap(find.text(en.workshopOpenInEditor).first);
      await settle(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionSave).last);
      await settle(tester);
      await tester.pumpAndSettle();
      expect((await agent(tester, 'a1'))!.systemPrompt, 'Be strict.');
      final saved = (await stored(
        tester,
      )).last.message.parts.whereType<ProposalPart>().single;
      expect(saved.state, ProposalState.applied);
      expect(saved.applied?.before, isNotNull);

      final items = await askUndo(tester);
      expect(earlier(items['agent:Coach']!)['instructions'], 'Be kind.');
    });
  });
}
