import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('AGT-27.3 Workshop settings diff in ${locale.languageCode}', (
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
      await c.read(agentRegistryProvider.future);
      final base = await c
          .read(agentLoaderProvider)
          .saveAgent(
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
      await c.read(agentRegistryProvider.notifier).refresh();
      c.listen(workshopControllerProvider, (_, _) {});
      final proposal = ProposalPart(
        id: 'settings',
        summary: 'Settings',
        baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
        document: {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'a',
            'settings': {
              'temperature': 0.8,
              'reasoningEffort': 'high',
              'tools': {'web': true},
            },
          },
        },
      );
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: ChangesPane(
              proposal: proposal,
              onApply: (_) async {},
              onDiscard: () {},
              onOpenInEditor: (_) {},
            ),
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      // REG-196.2: Chinese joins label and value with a full-width colon.
      final lines = locale.languageCode == 'zh'
          ? const ['- 随机度：0.2', '+ 随机度：0.8', '+ 思考强度：高', '+ 工具 · 联网访问：开']
          : const [
              '- Temperature: 0.2',
              '+ Temperature: 0.8',
              '+ Reasoning effort: High',
              '+ Tools · Web access: On',
            ];
      for (final line in lines) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      expect(find.textContaining('reasoningEffort'), findsNothing);
    });

    testWidgets(
      'UNC-39 manual fields are named and unticked in ${locale.languageCode}',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          await pumpEventQueue();
          c.dispose();
          await db.close();
        });
        await c.read(agentRegistryProvider.future);
        final loader = c.read(agentLoaderProvider);
        final base = await loader.saveAgent(
          const Agent(
            id: 'a',
            name: 'A',
            surface: AgentSurface.chat,
            systemPrompt: 'Old rules',
          ),
        );
        final current = await loader.saveAgent(base.copyWith(name: 'B'));
        await c.read(agentRegistryProvider.notifier).refresh();
        final prior = ProposalPart(
          id: 'prior',
          summary: 'Instructions',
          state: ProposalState.superseded,
          baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a',
              'identity': {'name': 'A'},
              'instructions': 'New rules',
            },
          },
        );
        final fresh = ProposalPart(
          id: 'fresh',
          summary: 'Revert name',
          baseSnapshot: AgentSchema.emitAgent(current, includeModel: false),
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a',
              'identity': {'name': 'A'},
              'instructions': 'New rules',
            },
          },
        );
        c.listen(workshopControllerProvider, (_, _) {});
        final ctl = c.read(workshopControllerProvider.notifier);
        // Persisted Workshop fixtures exercise the same historic baselines a
        // fresh helper read/reproposal leaves behind; no provider is contacted.
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'workshop',
            title: 'Review',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (final p in [prior, fresh]) {
          await sessions.insertMessage(
            StoredMessage(
              id: p.id,
              sessionId: 'workshop',
              createdAt: p == prior ? 1 : 2,
              message: Message(role: Role.assistant, parts: [p]),
            ),
          );
        }
        await ctl.open('workshop');
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            Scaffold(
              body: ChangesPane(
                proposal: fresh,
                onApply: (_) async {},
                onOpenInEditor: (_) {},
                onDiscard: () {},
              ),
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(ChangesPane));
        final l10n = AppLocalizations.of(context);
        expect(
          find.text(l10n.workshopManualFields(l10n.agentName)),
          findsOneWidget,
        );
        expect(
          tester
              .widgetList<Checkbox>(find.byType(Checkbox))
              .map((c) => c.value),
          [false, true],
        );
        final warning = tester.widget<Text>(find.text(l10n.agtProposalChanged));
        expect(warning.style!.color, Theme.of(context).colorScheme.onSurface);
        expect(find.byIcon(AppIcons.statusWarning), findsOneWidget);
        await tester.tap(find.byType(Checkbox).first);
        await tester.pump();
        expect(
          tester.widget<Checkbox>(find.byType(Checkbox).first).value,
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    // AGT-31.12: nothing was edited on both sides; the target is gone.
    testWidgets('AGT-31.12 a proposal whose agent was deleted says it no '
        'longer applies, not that fields changed on both sides, in '
        '${locale.languageCode}', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      final base = await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.chat,
          systemPrompt: 'Old rules',
        ),
      );
      const document = {
        'format': AgentSchema.agentFormat,
        'agent': {'id': 'a', 'instructions': 'New rules'},
      };
      final read = ProposalPart(
        id: 'read',
        summary: 'Rules',
        baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
        document: document,
      );
      // An older proposal, stored without the version it was based on.
      const unread = ProposalPart(
        id: 'unread',
        summary: 'Rules',
        document: document,
      );
      await loader.deleteAgent('a');
      await c.read(agentRegistryProvider.notifier).refresh();
      c.listen(workshopControllerProvider, (_, _) {});
      final ctl = c.read(workshopControllerProvider.notifier);
      final l10n = lookupAppLocalizations(locale);
      final gone = find.text(
        l10n.workshopNoLongerApplies(l10n.workshopTargetDeleted),
      );
      for (final proposal in [read, unread]) {
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            Scaffold(
              body: ChangesPane(
                key: ValueKey(proposal.id),
                proposal: proposal,
                onApply: (checked) => ctl.apply(proposal, checked),
                onOpenInEditor: (_) {},
                onDiscard: () {},
              ),
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.agtProposalChanged), findsNothing);
        expect(gone, findsOneWidget, reason: proposal.id);
        // Apply's refusal says the same, once; Changes no longer lets it be
        // pressed (AGT-33.3), so it's asked for directly.
        await ctl.apply(proposal, ctl.sectionsOf(proposal).toSet());
        await tester.pumpAndSettle();
        expect(c.read(workshopControllerProvider).applyError, isNotNull);
        expect(gone, findsOneWidget, reason: proposal.id);
        expect(find.text(l10n.agtProposalChanged), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    // AGT-33.3 (owner, 2026-11-10, B): nothing that is bound to fail. Retry
    // is offered only while the proposal's reply is the last reply (owner,
    // 2026-11-15): this one belongs to no reply here, so the pane only says
    // it no longer applies.
    testWidgets('AGT-33.3 a proposal whose agent was deleted says so at once, '
        'its ticks greyed and ticked and Apply greyed, with no Retry when its '
        'reply is not the last, in ${locale.languageCode}', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      await loader.saveSkill(const Skill(id: 's1', name: 'Plain language'));
      await loader.saveAgent(
        const Agent(id: 'a', name: 'A', surface: AgentSurface.chat),
      );
      await loader.deleteAgent('a');
      await c.read(agentRegistryProvider.notifier).refresh();
      const proposal = ProposalPart(
        id: 'p',
        summary: 'Almanac',
        document: {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'a',
            'identity': {'name': 'Almanac'},
            'instructions': 'Quote the almanac when it helps.',
            'skills': [
              {'ref': 's1'},
            ],
          },
        },
      );
      c.listen(workshopControllerProvider, (_, _) {});
      final l10n = lookupAppLocalizations(locale);
      var applied = 0;
      Set<String>? opened;
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: ChangesPane(
              proposal: proposal,
              onApply: (_) async => applied++,
              onOpenInEditor: (checked) => opened = checked,
              onDiscard: () {},
            ),
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();

      void expectTicksGreyedAndTicked(String tab) {
        final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox));
        expect(boxes, isNotEmpty, reason: tab);
        for (final box in boxes) {
          expect(box.value, isTrue, reason: tab);
          expect(box.onChanged, isNull, reason: tab);
        }
      }

      expectTicksGreyedAndTicked('Profile');
      await tester.tap(find.text(l10n.workshopSkillsTab(1)));
      await tester.pumpAndSettle();
      expectTicksGreyedAndTicked('Skills');

      final apply = find.widgetWithText(FilledButton, l10n.workshopApply(4));
      expect(tester.widget<FilledButton>(apply).onPressed, isNull);
      await tester.tap(apply, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(applied, 0);

      // The red line, before anything was tried, and nothing to press.
      final redLine = find.text(
        l10n.workshopNoLongerApplies(l10n.workshopTargetDeleted),
      );
      expect(redLine, findsOneWidget);
      expect(find.widgetWithText(TextButton, l10n.actionRetry), findsNothing);

      // Open in editor takes the whole proposal, to make the agent again.
      await tester.tap(
        find.widgetWithText(OutlinedButton, l10n.workshopOpenInEditor),
      );
      await tester.pumpAndSettle();
      expect(opened, {'identity', 'instructions', 'settings', 'skill:0'});

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('AGT-28.3 Changes read a proposed XHigh as the pinned Claude '
      'runs it', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final base = await tester.runAsync(() async {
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
        ent.Model(
          id: 'claude',
          providerId: 'p1',
          apiName: 'anthropic/claude-sonnet-4.5',
          displayName: 'Claude Sonnet 4.5',
          caps: ent.ModelCapabilities.infer('anthropic/claude-sonnet-4.5'),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final saved = await c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.chat,
              modelRef: 'p1/claude',
              settings: AgentSettings(
                reasoningEffortSet: true,
                reasoningEffort: ReasoningEffort.xhigh,
              ),
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      return saved;
    });
    c.listen(workshopControllerProvider, (_, _) {});
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: ChangesPane(
            proposal: ProposalPart(
              id: 'settings',
              summary: 'Settings',
              baseSnapshot: AgentSchema.emitAgent(base!, includeModel: false),
              document: {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'id': 'a',
                  'settings': {'temperature': 0.5, 'reasoningEffort': 'xhigh'},
                },
              },
            ),
            onApply: (_) async {},
            onDiscard: () {},
            onOpenInEditor: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The saved XHigh and the proposed one both read High: no change there.
    expect(find.text('+ Temperature: 0.5'), findsOneWidget);
    expect(find.text('  Reasoning effort: High'), findsOneWidget);
    expect(find.textContaining('XHigh'), findsNothing);
  });
}
