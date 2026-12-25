import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart'
    show XFile;
import 'package:flutter/rendering.dart' show RenderEditable, RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// The agent module's screens, driven the way a user does (design §5, §7):
/// the editors save through the loader, the skill library and Workshop render
/// in both languages and at both widths, and nothing overflows.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = c.read(providerRepoProvider);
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
        displayName: 'Cloud Model',
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
      ),
    );
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Locale locale = const Locale('en'),
    Size size = const Size(1000, 1400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });
    await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
    await tester.pumpAndSettle();
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    final loader = c.read(agentLoaderProvider);
    await loader.saveSkill(
      const Skill(
        id: 's1',
        name: 'Cite sources',
        description: 'Always cite',
        instructions: 'Cite every claim.',
      ),
    );
    await loader.saveAgent(
      const Agent(
        id: 'a1',
        name: 'Researcher',
        surface: AgentSurface.chat,
        avatar: '🔎',
        systemPrompt: 'Research carefully.',
        skillIds: ['s1'],
      ),
    );
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  // A saved Workshop session whose request and reply mention follow-ups, for
  // Search to find; [model] is the model it was saved with.
  Future<void> seedSession(WidgetTester tester, {String model = 'p1/m1'}) =>
      tester.runAsync(() async {
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          SessionRow(
            id: 'w1',
            kind: SessionKind.workshop,
            title: 'Coach',
            defaultModelRef: model,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (final (i, role, text) in const [
          (1, Role.user, 'Keep the follow-up questions short.'),
          (2, Role.assistant, 'Done: each follow-up stays on the topic.'),
        ]) {
          await sessions.insertMessage(
            StoredMessage(
              id: 'w1_$i',
              sessionId: 'w1',
              createdAt: i,
              message: Message(role: role, parts: [TextPart(text)]),
            ),
          );
        }
      });

  // Opens the Workshop's Search from the top bar and taps its field.
  Future<Finder> openSearch(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(findTooltip(l10n.commonSearch));
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: find.byType(FindBar),
      matching: find.byType(TextField),
    );
    await tester.tap(search);
    await tester.pumpAndSettle();
    return search;
  }

  testWidgets('AGT-25 Draw agents expose Edit with AI, Share and Test', (
    tester,
  ) async {
    final agent = await tester.runAsync(
      () => c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'draw',
              name: 'Draw fixture',
              surface: AgentSurface.draw,
            ),
          ),
    );
    await pump(tester, AgentEditorScreen(agent: agent));
    expect(find.text('Edit with AI'), findsOneWidget);
    // Test opens a new drawing with the agent (owner, 2026-11-16, request 31;
    // "Test" since 2026-11-20).
    expect(find.text('Test'), findsOneWidget);
    await pump(tester, const AgentsScreen());
    // The row's Share is in its ⋮ (owner, 2026-11-19, MENU-1 A; a button of
    // its own from request 33 until then).
    final more = find.descendant(
      of: find.byKey(const ValueKey('draw')),
      matching: findTooltip('More actions for Draw fixture'),
    );
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Share'), findsOneWidget);
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('XC-30.12 Workshop relative dates in ${locale.languageCode}', (
      tester,
    ) async {
      final now = DateTime.now();
      await tester.runAsync(() async {
        for (final (id, age) in [
          ('minutes', const Duration(minutes: 3)),
          ('hours', const Duration(hours: 2)),
          ('days', const Duration(days: 2)),
          ('older', const Duration(days: 8)),
        ]) {
          await c
              .read(sessionRepoProvider)
              .upsertSession(
                SessionRow(
                  id: id,
                  kind: SessionKind.workshop,
                  title: id,
                  createdAt: 1,
                  updatedAt: now.subtract(age).millisecondsSinceEpoch,
                ),
              );
        }
      });
      await pump(
        tester,
        Scaffold(
          body: WorkshopSessionsDrawer(
            currentId: null,
            onOpen: (_) {},
            onNew: () {},
          ),
        ),
        locale: locale,
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(WorkshopSessionsDrawer)),
      );
      expect(find.textContaining(l10n.relTimeMinutes(3)), findsOneWidget);
      expect(find.textContaining(l10n.relTimeHours(2)), findsOneWidget);
      expect(find.textContaining(l10n.relTimeDays(2)), findsOneWidget);
      final old = now.subtract(const Duration(days: 8));
      expect(
        find.textContaining(
          '${old.year}-${old.month.toString().padLeft(2, '0')}-${old.day.toString().padLeft(2, '0')}',
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('AGT-27.3 History highlights localized settings values', (
    tester,
  ) async {
    final agent = await tester.runAsync(() async {
      final loader = c.read(agentLoaderProvider);
      final base = await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.chat,
          settings: AgentSettings(
            temperatureSet: true,
            temperature: 0.2,
            reasoningEffortSet: true,
            reasoningEffort: ReasoningEffort.low,
            tools: {AgentToolIds.web: false},
          ),
        ),
      );
      return loader.saveAgent(
        base.copyWith(
          settings: const AgentSettings(
            temperatureSet: true,
            temperature: 0.8,
            reasoningEffortSet: true,
            reasoningEffort: ReasoningEffort.high,
            tools: {AgentToolIds.web: true},
          ),
        ),
      );
    });
    await pump(tester, AgentHistoryScreen.agent(agent: agent!));
    await tester.tap(find.byType(ExpansionTile).first);
    await tester.pumpAndSettle();
    expect(find.text('- Temperature: 0.8'), findsOneWidget);
    expect(find.text('+ Temperature: 0.2'), findsOneWidget);
    expect(find.textContaining('reasoningEffort'), findsNothing);
    expect(find.textContaining('Reasoning effort: Low'), findsOneWidget);
    expect(find.textContaining('Web access: Off'), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-28.3 History reads a saved XHigh as the pinned Claude '
        'runs it (${locale.languageCode})', (tester) async {
      final agent = await tester.runAsync(() async {
        await c
            .read(providerRepoProvider)
            .upsertModel(
              ent.Model(
                id: 'claude',
                providerId: 'p1',
                apiName: 'claude-opus-5-5',
                displayName: 'Claude Opus 5.5',
                caps: ent.ModelCapabilities.infer('claude-opus-5-5'),
              ),
            );
        final loader = c.read(agentLoaderProvider);
        final base = await loader.saveAgent(
          const Agent(
            id: 'a',
            name: 'A',
            surface: AgentSurface.chat,
            modelRef: 'p1/claude',
            settings: AgentSettings(
              temperatureSet: true,
              temperature: 0.2,
              reasoningEffortSet: true,
              reasoningEffort: ReasoningEffort.xhigh,
            ),
          ),
        );
        return loader.saveAgent(
          base.copyWith(
            settings: const AgentSettings(
              temperatureSet: true,
              temperature: 0.8,
              reasoningEffortSet: true,
              reasoningEffort: ReasoningEffort.low,
            ),
          ),
        );
      });
      await pump(
        tester,
        AgentHistoryScreen.agent(agent: agent!),
        locale: locale,
      );
      await tester.tap(find.byType(ExpansionTile).first);
      await tester.pumpAndSettle();
      final zh = locale.languageCode == 'zh';
      // REG-196.2: Chinese joins label and value with a full-width colon.
      expect(
        find.text(zh ? '+ 随机度：0.2' : '+ Temperature: 0.2'),
        findsOneWidget,
      );
      expect(
        find.text(zh ? '+ 思考强度：高' : '+ Reasoning effort: High'),
        findsOneWidget,
      );
      expect(
        find.text(zh ? '- 思考强度：低' : '- Reasoning effort: Low'),
        findsOneWidget,
      );
      expect(find.textContaining(zh ? '超高' : 'XHigh'), findsNothing);
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-28.4 a skill search that matches nothing says so; a '
        'library with nothing left to add keeps its own text '
        '(${locale.languageCode})', (tester) async {
      final agent = await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        for (final (id, name) in const [
          ('s1', 'Cite sources'),
          ('s2', 'Plain English'),
          ('s3', 'Step by step'),
        ]) {
          await loader.saveSkill(
            Skill(id: id, name: name, instructions: '$name.'),
          );
        }
        return loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'Researcher',
            surface: AgentSurface.chat,
            skillIds: ['s1'],
          ),
        );
      });
      await pump(tester, AgentEditorScreen(agent: agent!), locale: locale);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AgentEditorScreen)),
      );
      final zh = locale.languageCode == 'zh';
      final noMatches = zh ? '没有匹配的技能' : 'No matching skills';
      Future<void> openPicker() async {
        await tester.ensureVisible(find.text(l10n.agentAddFromLibrary).first);
        await tester.tap(find.text(l10n.agentAddFromLibrary).first);
        await tester.pumpAndSettle();
      }

      Future<void> search(String query) async {
        // The picker's search box: its hint goes once it holds text.
        await tester.enterText(
          find
              .descendant(
                of: find.byType(SearchBox),
                matching: find.byType(TextField),
              )
              .last,
          query,
        );
        await tester.pumpAndSettle();
      }

      await openPicker();
      await search(zh ? '翻译' : 'translate');
      expect(find.text(noMatches), findsOneWidget);
      expect(find.text(l10n.skillPickerEmpty), findsNothing);
      await search('Plain');
      expect(find.text(noMatches), findsNothing);
      await tester.tap(find.text('Plain English'));
      await tester.pumpAndSettle();
      await openPicker();
      await tester.tap(find.text('Step by step'));
      await tester.pumpAndSettle();
      // Every skill is on the agent now: the picker says so, with or without
      // a search.
      await openPicker();
      expect(find.text(l10n.skillPickerEmpty), findsOneWidget);
      await search(zh ? '翻译' : 'translate');
      expect(find.text(l10n.skillPickerEmpty), findsOneWidget);
      expect(find.text(noMatches), findsNothing);
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-29 Draw agent rows name the image-model pin as History '
        'does (${locale.languageCode})', (tester) async {
      await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        for (final (id, surface, modelRef) in const [
          ('keep', AgentSurface.draw, null),
          ('default', AgentSurface.draw, ''),
          ('removed', AgentSurface.draw, 'p1/gone'),
          ('pinned', AgentSurface.draw, 'p1/m1'),
          ('chat', AgentSurface.chat, 'p1/gone'),
        ]) {
          await loader.saveAgent(
            Agent(id: id, name: id, surface: surface, modelRef: modelRef),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      final zh = locale.languageCode == 'zh';
      final expected = {
        'keep': zh ? '任意模型' : 'Any model',
        'default': zh ? '模型默认' : 'Model default',
        'removed': zh ? '已移除的模型' : 'Removed model',
        'pinned': 'Cloud Model',
        // Chat agents are unchanged.
        'chat': zh ? '任意模型' : 'Any model',
      };
      await pump(tester, const AgentsScreen(), locale: locale);
      for (final MapEntry(key: id, value: label) in expected.entries) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey(id)),
            matching: find.text(
              label.characters
                  .map((c) => c == ' ' ? '\u00a0' : c)
                  .join('\u2060'),
            ),
          ),
          findsOneWidget,
          reason: id,
        );
      }
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAgentPicker(
                context,
                surface: AgentSurface.draw,
                selectedId: null,
                onSelected: (_) {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
        locale: locale,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      for (final id in ['keep', 'default', 'removed', 'pinned']) {
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text(id),
              matching: find.byType(ListTile),
            ),
            matching: find.text(expected[id]!),
          ),
          findsOneWidget,
          reason: 'picker $id',
        );
      }
    });
  }

  testWidgets('the agent editor shows the five parts and the size', (
    tester,
  ) async {
    await seed(tester);
    final agent = (await tester.runAsync(
      () => c.read(agentRepoProvider).byId('a1'),
    ))!;
    await pump(tester, AgentEditorScreen(agent: agent));
    expect(find.text('IDENTITY'), findsOneWidget);
    expect(find.text('INSTRUCTIONS'), findsOneWidget);
    expect(find.text('SETTINGS'), findsOneWidget);
    expect(find.text('SKILLS'), findsOneWidget);
    expect(find.text('Cite sources'), findsOneWidget);
    expect(find.textContaining('Sent with every message'), findsOneWidget);
    expect(find.text('Edit with AI'), findsOneWidget);
    expect(find.text('Test'), findsOneWidget);
  });
  testWidgets('REG-125 saved Claude XHigh selects effective High in editor', (
    tester,
  ) async {
    await c
        .read(providerRepoProvider)
        .upsertModel(
          ent.Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'claude-opus-5-5',
            displayName: 'Claude Opus 5.5',
            caps: ent.ModelCapabilities.infer('claude-opus-5-5'),
          ),
        );
    const draft = Agent(
      id: 'claude-draft',
      name: 'Claude',
      surface: AgentSurface.chat,
      modelRef: 'p1/m1',
      settings: AgentSettings(
        reasoningEffort: ReasoningEffort.xhigh,
        reasoningEffortSet: true,
      ),
    );
    await pump(tester, const AgentEditorScreen(draft: draft));
    expect(find.text('XHigh'), findsNothing);
    final high = find.widgetWithText(ChoiceChip, 'High');
    expect(tester.widget<ChoiceChip>(high).selected, isTrue);
  });

  testWidgets('removing a skill in the editor keeps it in the library', (
    tester,
  ) async {
    await seed(tester);
    final agent = (await tester.runAsync(
      () => c.read(agentRepoProvider).byId('a1'),
    ))!;
    await pump(tester, AgentEditorScreen(agent: agent));
    await tester.tap(findTooltip('Remove from this agent'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final after = await tester.runAsync(() async {
      final repo = c.read(agentRepoProvider);
      return (await repo.byId('a1'), await repo.allSkills());
    });
    expect(after!.$1!.skillIds, isEmpty);
    expect(after.$2.single.name, 'Cite sources');
  });

  testWidgets('new Draw editor saves local defaults and editable live skills', (
    tester,
  ) async {
    await seed(tester);
    const draft = Agent(
      id: 'new-draw',
      name: 'Painter',
      surface: AgentSurface.draw,
      promptPrefix: 'Paint clearly.',
      skillIds: ['s1'],
      settings: AgentSettings(draw: {'n': 2}),
    );
    await pump(tester, const AgentEditorScreen(draft: draft));
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AgentEditorScreen)),
    );
    final remove = findTooltip(l10n.agentRemoveSkill);
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.actionSave));
    await tester.pumpAndSettle();
    final saved = await tester.runAsync(
      () => c.read(agentRepoProvider).byId('new-draw'),
    );
    expect(saved!.settings.draw, {'n': 2});
    expect(saved.skillIds, isEmpty);
    expect(
      await tester.runAsync(() => c.read(agentRepoProvider).skillById('s1')),
      isNotNull,
    );
  });

  testWidgets('a skill saved in the skill editor reaches the library', (
    tester,
  ) async {
    await pump(tester, const SkillEditorScreen());
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Rubric');
    await tester.enterText(
      find.widgetWithText(
        TextField,
        'Score each answer on fluency, vocabulary, grammar and pronunciation, '
        'then give one tip.',
      ),
      'Score it.',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final skills = await tester.runAsync(
      () => c.read(agentRepoProvider).allSkills(),
    );
    expect(skills!.single.name, 'Rubric');
    expect(skills.single.instructions, 'Score it.');
  });

  // The page's scrollbar moves evenly through a long skill: a list guessed
  // the length below the tall instructions box and jumped near its end
  // (owner, 2026-11-21).
  testWidgets('a long skill scrolls with one length from top to bottom', (
    tester,
  ) async {
    // A saved skill an agent uses: its Used by section follows the box.
    await seed(tester);
    final long = Skill(
      id: 's1',
      name: 'Cite sources',
      description: 'Always cite',
      instructions: [
        for (var i = 0; i < 200; i++) 'Step $i: check the answer.',
      ].join('\n'),
    );
    await tester.runAsync(() async {
      await c.read(agentLoaderProvider).saveSkill(long);
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    await pump(
      tester,
      SkillEditorScreen(skill: long),
      size: const Size(400, 800),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    position.jumpTo(0);
    await tester.pump();
    final lengths = <double>{position.maxScrollExtent};
    while (position.pixels < position.maxScrollExtent) {
      position.jumpTo(position.pixels + 200);
      await tester.pump();
      lengths.add(position.maxScrollExtent);
    }
    expect(lengths, hasLength(1));
    expect(lengths.single, greaterThan(3000));
  });

  testWidgets('a duplicate skill name is refused in the editor', (
    tester,
  ) async {
    await seed(tester);
    await pump(tester, const SkillEditorScreen());
    await tester.enterText(
      find.widgetWithText(TextField, 'Name'),
      'CITE SOURCES',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('A skill with this name already exists.'), findsOneWidget);
  });

  testWidgets("a Draw agent's history compares its prompt, and an older "
      'revision without one shows no false change', (tester) async {
    late Agent agent;
    await tester.runAsync(() async {
      final loader = c.read(agentLoaderProvider);
      final repo = c.read(agentRepoProvider);
      final d = await loader.saveAgent(
        const Agent(
          id: 'd1',
          name: 'Painter',
          surface: AgentSurface.draw,
          promptPrefix: 'watercolour',
        ),
      );
      await loader.saveAgent(d.copyWith(promptPrefix: 'oil paint'));
      // A revision from before prompts were recorded: same name, no prompt.
      final old = AgentLoader.revisionSnapshot(d);
      (old['agent']! as Map).remove(kRevisionPromptPrefixKey);
      await repo.addRevision(
        AgentRevision(
          id: 'old',
          targetType: 'agent',
          targetId: 'd1',
          snapshot: jsonEncode(old),
          source: 'import',
          note: '',
          createdAt: DateTime(2020),
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
      agent = (await repo.byId('d1'))!;
    });
    await pump(tester, AgentHistoryScreen.agent(agent: agent));

    await tester.tap(find.text('Edited by you'));
    await tester.pumpAndSettle();
    expect(find.textContaining('watercolour'), findsWidgets);

    await tester.tap(find.text('Imported'));
    await tester.pumpAndSettle();
    expect(find.text('Same as the current version.'), findsOneWidget);
  });

  testWidgets('history shows a saved revision with a diff', (tester) async {
    await seed(tester);
    await tester.runAsync(() async {
      final loader = c.read(agentLoaderProvider);
      final a = (await c.read(agentRepoProvider).byId('a1'))!;
      await loader.saveAgent(a.copyWith(systemPrompt: 'Research quickly.'));
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    final agent = (await tester.runAsync(
      () => c.read(agentRepoProvider).byId('a1'),
    ))!;
    await pump(tester, AgentHistoryScreen.agent(agent: agent));
    expect(find.text('Edited by you'), findsOneWidget);
    await tester.tap(find.text('Edited by you'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Research carefully.'), findsOneWidget);
    expect(find.text('Restore'), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final size in const [Size(380, 800), Size(1200, 900)]) {
      // Settings › Agents and Settings › Skills, and the Workshop tool, each
      // on its own (owner, 2026-11-14).
      testWidgets('the Agents and Skills pages and the Workshop tool render '
          '(${locale.languageCode}, ${size.width.toInt()})', (tester) async {
        await seed(tester);
        await pump(tester, const AgentsScreen(), locale: locale, size: size);
        expect(find.text('Researcher'), findsOneWidget);
        expect(find.text('Cite sources'), findsNothing);
        await pump(tester, const SkillsScreen(), locale: locale, size: size);
        expect(find.text('Cite sources'), findsOneWidget);
        await pump(
          tester,
          const WorkshopScreen(inTab: true),
          locale: locale,
          size: size,
        );
        expect(find.byType(WorkshopOptionsBar), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('a Workshop session renders (${locale.languageCode}, '
          '${size.width.toInt()})', (tester) async {
        await seed(tester);
        await pump(
          tester,
          WorkshopScreen.forAgent(targetId: 'a1'),
          locale: locale,
          size: size,
        );
        expect(find.textContaining('Researcher'), findsWidgets);
        expect(find.textContaining('Cloud Model'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in [390.0, 860.0]) {
      testWidgets('Workshop owns off-default reasoning in its options panel '
          '$locale/$width', (tester) async {
        await pump(
          tester,
          const WorkshopScreen(),
          locale: locale,
          size: Size(width, 1000),
        );
        final l10n = lookupAppLocalizations(locale);
        final bar = find.byType(WorkshopOptionsBar);
        expect(bar, findsOneWidget);
        expect(tester.widget<WorkshopOptionsBar>(bar).showReasoning, isFalse);
        expect(
          find.text(l10n.chatShowReasoning),
          findsNothing,
          reason: 'no separate reasoning ListTile outside the dropdown',
        );
        expect(
          find.descendant(of: bar, matching: find.byIcon(AppIcons.keepContext)),
          findsNothing,
        );
        // The options bar, or on a phone the one button it folds into, as
        // Chat's (owner, 2026-11-16).
        final trigger = find.descendant(
          of: bar,
          matching: find.byWidgetPredicate(
            (w) => w is CapabilityBar || w is FoldedCapabilityButton,
          ),
        );
        final triggerRect = tester.getRect(trigger);
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        final anchor = tester.widget<MenuAnchor>(
          find.descendant(of: bar, matching: find.byType(MenuAnchor)),
        );
        final popupRect = tester.getRect(
          find.byWidget(anchor.menuChildren.single),
        );
        expect(
          popupRect.left,
          closeTo(
            (triggerRect.center.dx - popupRect.width / 2).clamp(
              8.0,
              width - 8 - popupRect.width,
            ),
            1,
          ),
        );
        expect(find.text(l10n.chatKeepContext), findsNothing);
        expect(find.byIcon(AppIcons.keepContext), findsNothing);
        final toggle = find.byWidgetPredicate(
          (widget) =>
              widget is AppSwitch && widget.label == l10n.chatShowReasoning,
        );
        expect(tester.widget<AppSwitch>(toggle).value, isFalse);
        expect(
          find.widgetWithText(ListTile, l10n.chatShowReasoning),
          findsNothing,
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<WorkshopOptionsBar>(bar).showReasoning, isTrue);
        expect(tester.widget<AppSwitch>(toggle).value, isTrue);
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        expect(find.text(l10n.chatShowReasoning), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await pump(
          tester,
          const WorkshopScreen(),
          locale: locale,
          size: Size(width, 1000),
        );
        expect(
          tester
              .widget<WorkshopOptionsBar>(find.byType(WorkshopOptionsBar))
              .showReasoning,
          isFalse,
          reason: 'reasoning visibility is not persisted',
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('with no tool-capable model the Workshop says why', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await c.read(providerRepoProvider).deleteModel('m1');
    });
    await pump(tester, const WorkshopScreen());
    expect(
      find.text('The Workshop needs a model that can use tools.'),
      findsOneWidget,
    );
  });

  // The test font draws every glyph a full em wide, so Chinese measures as on
  // a device but English wraps far more than it does in Roboto: English is
  // checked at the default text size, Chinese at the largest.
  for (final (locale, textSize) in const [
    (Locale('en'), UiTextSizeNotifier.defaultSize),
    (Locale('zh'), UiTextSizeNotifier.maxSize),
  ]) {
    testWidgets('AGT-28.2 with the keyboard up the 320x568 Workshop header '
        'folds to its toolbar, and AGT-30 its Conversation/Changes row '
        'folds too; Working on stays over the box (${locale.languageCode}, '
        '$textSize)', (tester) async {
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seed(tester);
      await pump(
        tester,
        WorkshopScreen.forAgent(targetId: 'a1'),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      final workingOn = find.text(l10n.workshopWorkingOn('Researcher'));
      final options = find.byType(WorkshopOptionsBar);
      final model = find.text('Cloud Model');
      final tabs = find.text(l10n.workshopConversation);
      expect(workingOn, findsOneWidget);
      expect(options, findsOneWidget);
      expect(model, findsOneWidget);
      expect(tabs, findsOneWidget);
      final field = find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      );
      // Focus alone (a hardware keyboard) keeps the header.
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(workingOn, findsOneWidget);
      expect(tabs, findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      // The model row folds, as Chat's; the options stay in the toolbar and
      // Working on over the box (owner, 2026-11-16).
      expect(workingOn, findsOneWidget);
      expect(options, findsOneWidget);
      expect(model, findsNothing);
      expect(tabs, findsNothing);
      expect(findTooltip(l10n.workshopNewSession), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Closing the keyboard restores the header.
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(workingOn, findsOneWidget);
      expect(options, findsOneWidget);
      expect(model, findsOneWidget);
      expect(tabs, findsOneWidget);
    });

    testWidgets('AGT-30 typing in the 320x568 Workshop\'s Search folds its '
        'model row and Conversation/Changes row, and AGT-31.7 its message box '
        '(${locale.languageCode}, $textSize)', (tester) async {
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seedSession(tester);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      final options = find.byType(WorkshopOptionsBar);
      final model = find.text('Cloud Model');
      final tabs = find.text(l10n.workshopConversation);
      final box = find.byType(ChatInputBar);
      expect(options, findsOneWidget);
      expect(tabs, findsOneWidget);
      final search = await openSearch(tester, l10n);
      // Focus alone (a hardware keyboard) keeps them.
      expect(options, findsOneWidget);
      expect(tabs, findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      expect(options, findsOneWidget);
      expect(model, findsNothing);
      expect(tabs, findsNothing);
      expect(tester.takeException(), isNull);
      // The field being typed in and the matches show above the keyboard; the
      // message box folds until the keyboard closes.
      expect(tester.getBottomLeft(search).dy, lessThanOrEqualTo(268));
      expect(
        tester.getSize(find.byKey(const ValueKey('following-list'))).height,
        greaterThan(0),
      );
      expect(box, findsNothing);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(options, findsOneWidget);
      expect(tabs, findsOneWidget);
      expect(box, findsOneWidget);
    });

    testWidgets('AGT-31.7 the 320x568 Workshop\'s message box folds for '
        'Search with the gap above it and comes back with its draft and files '
        'when the keyboard or Search closes (${locale.languageCode}, '
        '$textSize)', (tester) async {
      // Staged files are saved under the app's support folder.
      final root = Directory.systemTemp.createTempSync('workshop-fold-');
      final paths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        root.deleteSync(recursive: true);
      });
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seedSession(tester);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      final box = find.byType(ChatInputBar);
      await tester.enterText(
        find.descendant(of: box, matching: find.byType(TextField)),
        'Shorter',
      );
      await tester.runAsync(
        () =>
            tester.widget<FileDropTarget>(find.byType(FileDropTarget)).onFiles!(
              [
                XFile.fromData(
                  utf8.encode('notes'),
                  name: 'notes.md',
                  path: 'notes.md',
                ),
              ],
            ),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.chatAddAttachment));
      await tester.pumpAndSettle();
      final panelOpen = findTooltip(l10n.chatCloseAttachmentMenu);
      void expectBoxAsLeft() {
        for (final finder in [
          find.text('Shorter'),
          find.text('notes.md'),
          panelOpen,
        ]) {
          expect(find.descendant(of: box, matching: finder), findsOneWidget);
        }
      }

      expectBoxAsLeft();
      final search = await openSearch(tester, l10n);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      // The matches get the height down to the keyboard's top.
      expect(box, findsNothing);
      expect(
        tester.getBottomLeft(find.byKey(const ValueKey('following-list'))).dy,
        268,
      );
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expectBoxAsLeft();
      // Closing Search brings it back too, the + panel still open. With the
      // file the box is then taller than the room left above this keyboard,
      // so it scrolls with the conversation as one page (AGT-31.10).
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(box, findsNothing);
      await tester.tap(findTooltip(l10n.commonSearch));
      await tester.pumpAndSettle();
      expectBoxAsLeft();
      expect(tester.takeException(), isNull);
    });

    testWidgets('AGT-31.7 the 320x568 Workshop\'s "pick a model" note folds '
        'with its message box for Search (${locale.languageCode}, '
        '$textSize)', (tester) async {
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seedSession(tester, model: 'p1/gone');
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      final note = find.text(l10n.workshopPickModel);
      expect(note, findsOneWidget);
      final search = await openSearch(tester, l10n);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(note, findsNothing);
      expect(
        tester.getBottomLeft(find.byKey(const ValueKey('following-list'))).dy,
        268,
      );
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(note, findsOneWidget);
    });

    testWidgets('AGT-31.7 the 320x568 Workshop keeps its message box with '
        'Search open while the box has the keyboard, and with a hardware '
        'keyboard (${locale.languageCode}, $textSize)', (tester) async {
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seedSession(tester);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        size: const Size(320, 568),
      );
      final l10n = lookupAppLocalizations(locale);
      final box = find.byType(ChatInputBar);
      final search = await openSearch(tester, l10n);
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      // Search's field has focus without a keyboard inset.
      expect(box, findsOneWidget);
      await tester.tap(
        find.descendant(of: box, matching: find.byType(TextField)),
      );
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      // The box's own keyboard folds the model row, not the box or Search.
      expect(find.text('Cloud Model'), findsNothing);
      expect(find.byType(FindBar), findsOneWidget);
      expect(box, findsOneWidget);
      expect(tester.getBottomLeft(box).dy, lessThanOrEqualTo(268));
      expect(tester.takeException(), isNull);
      // Back in Search's field, the box folds.
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(box, findsNothing);
    });

    testWidgets('AGT-31.7 the wide Workshop keeps its message box while '
        'Search has the keyboard (${locale.languageCode}, $textSize)', (
      tester,
    ) async {
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await seedSession(tester);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'), locale: locale);
      final l10n = lookupAppLocalizations(locale);
      final search = await openSearch(tester, l10n);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      expect(find.byType(WorkshopOptionsBar), findsOneWidget);
      expect(find.byType(ChatInputBar), findsOneWidget);
      expect(
        tester.getBottomLeft(find.byType(ChatInputBar)).dy,
        lessThanOrEqualTo(1100),
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-31.9 Workshop Search marks the current match in your '
        'request (${locale.languageCode})', (tester) async {
      await seedSession(tester);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'), locale: locale);
      final l10n = lookupAppLocalizations(locale);
      final search = await openSearch(tester, l10n);
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      // From the reply's match back to the request's.
      await tester.tap(findTooltip(l10n.searchPreviousMatch));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      final request = tester.widget<SelectableText>(
        find.byWidgetPredicate(
          (w) =>
              w is SelectableText &&
              (w.data ?? w.textSpan!.toPlainText()) ==
                  'Keep the follow-up questions short.',
        ),
      );
      final marked = <String>[];
      void visit(InlineSpan span) {
        if (span is! TextSpan) return;
        if (span.style?.backgroundColor == SearchMarks.current) {
          marked.add(span.toPlainText());
        }
        span.children?.forEach(visit);
      }

      final text = request.textSpan;
      if (text != null) visit(text);
      expect(marked, ['follow']);
    });
  }

  // AGT-31.10: with Search open, the message box focused and a file attached,
  // at 320x568 and Text size 20 the conversation and the box scroll as one
  // page (owner, 2026-11-08, CHAT-31.4's rule) rather than overflowing.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    // The box's field, shown or scrolled away in the page.
    final field = find.descendant(
      of: find.byType(ChatInputBar, skipOffstage: false),
      matching: find.byType(TextField, skipOffstage: false),
    );

    /// Whether the message box is part of the conversation's scroll.
    bool onePage() => find
        .ancestor(
          of: find.byType(ChatInputBar, skipOffstage: false),
          matching: find.byType(CustomScrollView, skipOffstage: false),
        )
        .evaluate()
        .isNotEmpty;

    /// Whether [rect] shows between Search's bar and the keyboard's top.
    bool inPage(WidgetTester tester, Rect rect) =>
        rect.top >= tester.getRect(find.byType(FindBar)).bottom &&
        rect.bottom <= 268;

    /// The text holding the current match (a request's or a reply's), and
    /// where the match is drawn.
    (String, Rect) currentMatch(WidgetTester tester) {
      for (final o in tester.allRenderObjects) {
        final text = o is RenderParagraph
            ? o.text
            : o is RenderEditable
            ? o.text
            : null;
        if (text == null) continue;
        var offset = 0;
        TextSelection? match;
        void walk(InlineSpan span) {
          if (match != null || span is! TextSpan) return;
          if (span.style?.backgroundColor == SearchMarks.current) {
            match = TextSelection(
              baseOffset: offset,
              extentOffset: offset + span.toPlainText().length,
            );
            return;
          }
          offset += span.text?.length ?? 0;
          span.children?.forEach(walk);
        }

        walk(text);
        final selection = match;
        if (selection == null) continue;
        final boxes = o is RenderParagraph
            ? o.getBoxesForSelection(selection)
            : (o as RenderEditable).getBoxesForSelection(selection);
        final rect = boxes
            .map((box) => box.toRect())
            .reduce((a, b) => a.expandToInclude(b));
        return (
          text.toPlainText(),
          rect.shift((o as RenderBox).localToGlobal(Offset.zero)),
        );
      }
      throw StateError('No current match');
    }

    void expectBoxAsLeft() {
      for (final text in ['Shorter', 'notes.md']) {
        expect(
          find.descendant(
            of: find.byType(ChatInputBar, skipOffstage: false),
            matching: find.text(text, skipOffstage: false),
          ),
          findsOneWidget,
        );
      }
    }

    /// The Workshop ([screen]) at Text size 20 in a [size] window, with a
    /// draft and a staged file in its message box.
    Future<void> pumpWithStagedFile(
      WidgetTester tester,
      Widget screen, {
      Size size = const Size(320, 568),
    }) async {
      // Staged files are saved under the app's support folder.
      final root = Directory.systemTemp.createTempSync('workshop-page-');
      final paths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        root.deleteSync(recursive: true);
      });
      await tester.runAsync(
        () =>
            c.read(uiTextSizeProvider.notifier).set(UiTextSizeNotifier.maxSize),
      );
      await pump(tester, screen, locale: locale, size: size);
      await tester.enterText(field, 'Shorter');
      await tester.runAsync(
        () =>
            tester.widget<FileDropTarget>(find.byType(FileDropTarget)).onFiles!(
              [
                XFile.fromData(
                  utf8.encode('notes'),
                  name: 'notes.md',
                  path: 'notes.md',
                ),
              ],
            ),
      );
      await tester.pumpAndSettle();
    }

    /// The saved session as [pumpWithStagedFile] leaves it, with Search open
    /// on "follow" and the box focused (scrolled to first when the page took
    /// it).
    Future<void> searchWithStagedFile(
      WidgetTester tester, {
      Size size = const Size(320, 568),
    }) async {
      await seedSession(tester);
      await pumpWithStagedFile(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        size: size,
      );
      final search = await openSearch(tester, l10n);
      await tester.enterText(search, 'follow');
      await tester.pumpAndSettle();
      // In one page the box may be below the end of the window.
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pumpAndSettle();
    }

    testWidgets('AGT-31.10 a new 320x568 Workshop session at Text size 20 '
        'scrolls its hint and an open + panel with a file as one page '
        '(${locale.languageCode})', (tester) async {
      await pumpWithStagedFile(tester, const WorkshopScreen());
      await tester.tap(field);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.chatAddAttachment));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      // The box, tapped in the page, shows whole: its foot at the keyboard's
      // top.
      expect(tester.getRect(find.byType(ChatInputBar)).bottom, 268);
      expectBoxAsLeft();
    });

    testWidgets('AGT-31.10 with Search open, the message box focused and a '
        'file attached, the 320x568 Workshop at Text size 20 scrolls its '
        'conversation and box as one page and nothing overflows '
        '(${locale.languageCode})', (tester) async {
      await searchWithStagedFile(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(onePage(), isTrue);
      // The box keeps the keyboard, and Send shows above it.
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(
        inPage(tester, tester.getRect(findTooltip(l10n.actionSend))),
        isTrue,
      );
      expectBoxAsLeft();
    });

    testWidgets('AGT-31.10 the Workshop\'s message box keeps its focus, draft '
        'and file as it moves into the one page and back '
        '(${locale.languageCode})', (tester) async {
      await searchWithStagedFile(tester, size: const Size(390, 844));
      final focus = tester.widget<TextField>(field).focusNode!;
      expect(onePage(), isFalse);
      expect(focus.hasFocus, isTrue);
      // The small phone's window, with the box's keyboard up.
      tester.view.physicalSize = const Size(320, 568);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(onePage(), isTrue);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expectBoxAsLeft();
      // Back in the taller window the box is below the conversation again.
      tester.view.resetViewInsets();
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(onePage(), isFalse);
      expect(focus.hasFocus, isTrue);
      expectBoxAsLeft();
      expect(tester.takeException(), isNull);
    });

    testWidgets('AGT-31.10 Search steps through the matches in the '
        'Workshop\'s one page (${locale.languageCode})', (tester) async {
      await searchWithStagedFile(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(onePage(), isTrue);
      expect(find.text('2/2'), findsOneWidget);
      await tester.tap(findTooltip(l10n.searchPreviousMatch));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      final inRequest = currentMatch(tester);
      expect(inRequest.$1, 'Keep the follow-up questions short.');
      expect(inPage(tester, inRequest.$2), isTrue);
      await tester.tap(findTooltip(l10n.searchNextMatch));
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      final inReply = currentMatch(tester);
      expect(inReply.$1, 'Done: each follow-up stays on the topic.');
      expect(inPage(tester, inReply.$2), isTrue);
      // Stepping leaves the keyboard with the box.
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  // XC-71 line 3: on a page over an editor the Working on line's words were
  // its label and again its tooltip on one node, which iOS joins, so
  // VoiceOver would likely say them twice.
  testWidgets('over an editor, Working on is read once, by its label, and '
      'keeps its tooltip', (tester) async {
    final semantics = tester.ensureSemantics();
    await seed(tester);
    await pump(tester, WorkshopScreen.forAgent(targetId: 'a1'));
    final words = lookupAppLocalizations(
      const Locale('en'),
    ).workshopWorkingOn('Researcher');

    expect(
      tester.getSemantics(find.text(words)),
      isSemantics(label: words, tooltip: ''),
    );
    expect(findTooltip(words), findsOneWidget);
    semantics.dispose();
  });
}
