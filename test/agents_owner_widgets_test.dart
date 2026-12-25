import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/check_issue_text.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/attached_session_chip.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'agents_owner_decisions_test.dart' show DecisionLlm;
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _TestDocumentPicker extends FileSelectorPlatform {
  _TestDocumentPicker([this.file]);
  final XFile? file;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [
    if (file != null)
      file!
    else
      XFile.fromData(
        Uint8List.fromList('agent fixture'.codeUnits),
        name: 'fixture.txt',
        path: '/tmp/fixture.txt',
      ),
  ];
}

class _TestPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late DecisionLlm llm;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('agent-test-inputs-');
    PathProviderPlatform.instance = _TestPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = DecisionLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await c
        .read(providerRepoProvider)
        .upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'P',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.com',
            keyRef: 'k',
          ),
        );
    await c
        .read(providerRepoProvider)
        .upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'deepseek-reasoner',
            displayName: 'M',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
    await c.read(providersControllerProvider.future);
    await c.read(agentsProvider.future);
    await c.read(agentRegistryProvider.future);
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });
  Future<void> pump(WidgetTester tester, Widget widget) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, widget));
    await tester.pumpAndSettle();
  }

  for (final photo in [false, true]) {
    testWidgets(
      'AGT22 REG145 Workshop ${photo ? 'photo normalizes' : 'refused send preserves draft'}',
      (tester) async {
        final oldPicker = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _TestDocumentPicker(
          XFile.fromData(
            photo
                ? image.encodePng(image.Image(width: 3000, height: 20))
                : Uint8List.fromList([1]),
            name: photo ? 'wide.png' : 'video.mp4',
            path: photo ? '/tmp/wide.png' : '/tmp/video.mp4',
          ),
        );
        addTearDown(() => FileSelectorPlatform.instance = oldPicker);
        await c
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'm',
                providerId: 'p',
                apiName: 'model',
                displayName: 'M',
                caps: ent.ModelCapabilities(
                  tools: true,
                  vision: true,
                  documents: true,
                  video: true,
                ),
              ),
            );
        c.invalidate(providersControllerProvider);
        await c.read(providersControllerProvider.future);
        await pump(tester, const WorkshopScreen());
        await tester.runAsync(() async {
          final input = tester.widget<ChatInputBar>(find.byType(ChatInputBar));
          (photo ? input.onAttach : input.onAttachDoc)();
          await db
              .select(db.attachments)
              .watch()
              .firstWhere((rows) => rows.isNotEmpty)
              .timeout(const Duration(seconds: 5));
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        if (photo) {
          final row = await tester.runAsync(
            () => db.select(db.attachments).getSingle(),
          );
          final bytes = await tester.runAsync(
            () => c.read(attachmentStoreProvider).bytesOf(row!.id),
          );
          expect(row!.mime, 'image/jpeg');
          expect(image.decodeImage(bytes!)!.width, 2048);
        } else {
          await tester.enterText(
            find.byType(TextField).last,
            'keep my request',
          );
          await tester.runAsync(() async {
            await c
                .read(providerRepoProvider)
                .upsertModel(
                  const ent.Model(
                    id: 'm',
                    providerId: 'p',
                    apiName: 'model',
                    displayName: 'M',
                    caps: ent.ModelCapabilities(tools: true, documents: true),
                  ),
                );
            c.invalidate(providersControllerProvider);
            await c.read(providersControllerProvider.future);
          });
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            await tester.tap(
              find.widgetWithIcon(IconButton, AppIcons.send).last,
            );
            await pumpEventQueue();
          });
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<TextField>(find.byType(TextField).last)
                .controller!
                .text,
            'keep my request',
          );
          expect(find.text('video.mp4'), findsOneWidget);
          expect(c.read(workshopControllerProvider).messages, isEmpty);
          expect(llm.requests, isEmpty);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(pumpEventQueue);
      },
      variant: TargetPlatformVariant({TargetPlatform.linux}),
    );
  }

  testWidgets(
    'REG137 hostile pasted frontmatter stays editable without freezing',
    (tester) async {
      await pump(tester, const SkillEditorScreen());
      final field = find.byType(TextField).last;
      final raw =
          '---\nname: Probe\nother: ${'[' * 40000}${']' * 40000}\n---\nbody';
      // The same text after a space is no front matter, so it isn't parsed:
      // what typing that much costs on this machine in this run. On a loaded
      // machine it stretches (IMP-24); a parse holds the editor for seconds.
      final typing = Stopwatch()..start();
      await tester.enterText(field, ' $raw');
      typing.stop();
      await tester.pump();
      final watch = Stopwatch()..start();
      await tester.enterText(field, raw);
      expect(
        watch.elapsedMilliseconds,
        lessThan(100 + 2 * typing.elapsedMilliseconds),
        reason: 'the same text unparsed took ${typing.elapsedMilliseconds} ms',
      );
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        raw,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final skill in [false, true]) {
    testWidgets(
      'AGT-02 ${skill ? 'skill' : 'agent'} reloads after History restore',
      (tester) async {
        final current = await tester.runAsync(() async {
          final loader = c.read(agentLoaderProvider);
          Object current;
          if (skill) {
            final original = await loader.saveSkill(
              const Skill(id: 's', name: 'S', instructions: 'original'),
            );
            current = await loader.saveSkill(
              original.copyWith(instructions: 'changed'),
            );
          } else {
            final original = await loader.saveAgent(
              const Agent(
                id: 'a',
                name: 'A',
                surface: AgentSurface.chat,
                systemPrompt: 'original',
              ),
            );
            current = await loader.saveAgent(
              original.copyWith(systemPrompt: 'changed'),
            );
          }
          await c.read(agentRegistryProvider.notifier).refresh();
          return current;
        });
        await pump(
          tester,
          skill
              ? SkillEditorScreen(skill: current as Skill)
              : AgentEditorScreen(agent: current as Agent),
        );
        await tester.ensureVisible(find.text('History'));
        await tester.tap(find.text('History'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ExpansionTile).first);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text('Restore'));
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        final contents = tester
            .widgetList<TextField>(find.byType(TextField))
            .map((field) => field.controller?.text);
        expect(contents, contains('original'));
        expect(contents, isNot(contains('changed')));
      },
    );
  }

  testWidgets(
    'AGT-02 new editor adopts AI-created agent instead of duplicating',
    (tester) async {
      await pump(tester, const AgentEditorScreen());
      await tester.enterText(find.byType(TextField).first, 'Draft');
      await tester.tap(find.text('Edit with AI'));
      await tester.pumpAndSettle();
      llm.proposal = {
        'format': 'buddy.agent/2',
        'agent': {
          'identity': {'name': 'Created'},
          'instructions': 'AI instructions',
        },
      };
      final field = find
          .descendant(
            of: find.byType(WorkshopScreen),
            matching: find.byType(TextField),
          )
          .last;
      await tester.enterText(field, 'create');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithIcon(IconButton, AppIcons.send).last);
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
      expect(
        llm.requests.where((request) => request.extraTools.isNotEmpty),
        isNotEmpty,
      );
      expect(find.textContaining('Apply ('), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.textContaining('Apply (').last);
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reload saved version'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'Created',
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('Save'));
        await pumpEventQueue();
      });
      expect(
        await tester.runAsync(() => c.read(agentRepoProvider).all()),
        hasLength(1),
      );
    },
  );

  Future<void> propose(
    WidgetTester tester,
    Map<String, Object?> document,
  ) async {
    llm.proposal = document;
    await tester.enterText(
      find
          .descendant(
            of: find.byType(WorkshopScreen),
            matching: find.byType(TextField),
          )
          .last,
      'create coach',
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithIcon(IconButton, AppIcons.send).last);
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
  }

  Map<String, Object?> newDocument(bool skill, String name) => skill
      ? {
          'format': AgentSchema.skillFormat,
          'name': name,
          'instructions': 'AI instructions',
        }
      : {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': name},
            'instructions': 'AI instructions',
          },
        };

  for (final skill in [false, true]) {
    testWidgets(
      'AGT-02 mixed Apply retains ${skill ? 'skill' : 'agent'} adoption',
      (tester) async {
        await pump(
          tester,
          skill ? const SkillEditorScreen() : const AgentEditorScreen(),
        );
        await tester.enterText(find.byType(TextField).first, 'Draft');
        await tester.tap(find.text('Edit with AI'));
        await tester.pumpAndSettle();
        for (final ownType in [true, false]) {
          await propose(
            tester,
            newDocument(
              ownType ? skill : !skill,
              ownType ? 'Created' : 'Other',
            ),
          );
          await tester.runAsync(() async {
            await tester.tap(find.textContaining('Apply (').last);
            await pumpEventQueue();
          });
          await tester.pumpAndSettle();
        }
        await tester.pageBack();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(find.text('Reload saved version'), findsOneWidget);
        await tester.tap(find.text('Reload saved version'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          'Created',
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('Save'));
          await pumpEventQueue();
        });
        expect(
          await tester.runAsync(
            () async => skill
                ? await c.read(agentRepoProvider).allSkills()
                : await c.read(agentRepoProvider).all(),
          ),
          hasLength(1),
        );
      },
    );
  }

  for (final skill in [false, true]) {
    testWidgets(
      'REG-29 ${skill ? 'skill' : 'agent'} editor ignores unrelated AI creation',
      (tester) async {
        final original = await tester.runAsync(() async {
          final loader = c.read(agentLoaderProvider);
          final item = skill
              ? await loader.saveSkill(const Skill(id: 's', name: 'Original'))
              : await loader.saveAgent(
                  const Agent(
                    id: 'a',
                    name: 'Original',
                    surface: AgentSurface.chat,
                  ),
                );
          await c.read(agentRegistryProvider.notifier).refresh();
          return item;
        });
        await pump(
          tester,
          skill
              ? SkillEditorScreen(skill: original as Skill)
              : AgentEditorScreen(agent: original as Agent),
        );
        await tester.enterText(
          find.byType(TextField).at(1),
          'unsaved original description',
        );
        await tester.tap(find.text('Edit with AI'));
        await tester.pumpAndSettle();
        await propose(tester, newDocument(skill, 'Variant'));
        await tester.runAsync(() async {
          await tester.tap(find.textContaining('Apply (').last);
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(find.text('Saved version changed'), findsNothing);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          'Original',
        );
        expect(
          tester
              .widget<TextField>(find.byType(TextField).at(1))
              .controller!
              .text,
          'unsaved original description',
        );
        await tester.enterText(
          find.byType(TextField).at(1),
          'manual original description',
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('Save'));
          await pumpEventQueue();
        });
        final library = c.read(agentLibraryProvider);
        final savedOriginal = skill ? library.skill('s')! : library.agent('a')!;
        expect(
          savedOriginal is Skill
              ? savedOriginal.description
              : (savedOriginal as Agent).description,
          'manual original description',
        );
        expect(
          skill
              ? library.skills.map((s) => s.name)
              : library.agents.map((a) => a.name),
          containsAll(['Original', 'Variant']),
        );
      },
    );

    testWidgets(
      'REG-72 ${skill ? 'skill' : 'agent'} Keep local rebuilds saved identity',
      (tester) async {
        await pump(
          tester,
          skill ? const SkillEditorScreen() : const AgentEditorScreen(),
        );
        await tester.enterText(find.byType(TextField).first, 'Draft');
        await tester.tap(find.text('Edit with AI'));
        await tester.pumpAndSettle();
        await propose(tester, newDocument(skill, 'Created'));
        await tester.runAsync(() async {
          await tester.tap(find.textContaining('Apply (').last);
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        final library = c.read(agentLibraryProvider);
        final savedId = skill
            ? library.skills.single.id
            : library.agents.single.id;
        await tester.pageBack();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Keep local edits'));
        await tester.pumpAndSettle();
        expect(find.text(skill ? 'Edit skill' : 'Edit agent'), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          'Draft',
        );
        await tester.ensureVisible(find.text('History'));
        expect(find.text('History'), findsOneWidget);
        if (!skill) expect(find.text('Works in'), findsNothing);
        await tester.runAsync(() async {
          await tester.tap(find.text('Save'));
          await pumpEventQueue();
        });
        final updated = c.read(agentLibraryProvider);
        expect(skill ? updated.skills : updated.agents, hasLength(1));
        expect(
          skill ? updated.skills.single.id : updated.agents.single.id,
          savedId,
        );
        expect(
          skill ? updated.skills.single.name : updated.agents.single.name,
          'Draft',
        );
      },
    );

    testWidgets(
      'AGT-17 ${skill ? 'skill' : 'agent'} nested AI preserves the outer session',
      (tester) async {
        await pump(tester, const WorkshopScreen());
        await propose(tester, newDocument(skill, 'Coach'));
        final outer = ProviderScope.containerOf(
          tester.element(find.byType(ChangesPane)),
        );
        final before = outer.read(workshopControllerProvider);
        await tester.tap(find.text('Open in editor'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit with AI'));
        await tester.pumpAndSettle();
        final nested = ProviderScope.containerOf(
          tester.element(find.byType(ChangesPane)),
        );
        expect(nested, isNot(same(outer)));
        expect(nested.read(workshopControllerProvider).sessionId, isNull);
        expect(
          outer.read(workshopControllerProvider).messages,
          before.messages,
        );
        await tester.pageBack();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text('Save'));
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        expect(find.text('create coach'), findsOneWidget);
        expect(
          outer.read(workshopControllerProvider).sessionId,
          before.sessionId,
        );
        expect(outer.read(workshopControllerProvider).openProposal, isNull);
        expect(find.text('Proposal: Applied'), findsOneWidget);
        final stored = await tester.runAsync(
          () => c.read(sessionRepoProvider).messagesFor(before.sessionId!),
        );
        expect(
          stored!
              .expand((m) => m.message.parts)
              .whereType<ProposalPart>()
              .single
              .state,
          ProposalState.applied,
        );
        final library = c.read(agentLibraryProvider);
        expect(skill ? library.skills : library.agents, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          l10nProviderHost(c, WorkshopScreen(sessionId: before.sessionId)),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(find.text('create coach'), findsOneWidget);
        expect(find.text('Proposal: Applied'), findsOneWidget);
        expect(find.textContaining('Apply ('), findsNothing);
        expect(
          skill
              ? c.read(agentLibraryProvider).skills
              : c.read(agentLibraryProvider).agents,
          hasLength(1),
        );
      },
    );
  }

  for (final skill in [false, true]) {
    testWidgets(
      'REG-31 ${skill ? 'skill' : 'agent'} diff matches field-level Apply',
      (tester) async {
        final proposal = await tester.runAsync(() async {
          final loader = c.read(agentLoaderProvider);
          final base = skill
              ? await loader.saveSkill(
                  const Skill(
                    id: 's',
                    name: 'A',
                    description: 'base description',
                  ),
                )
              : await loader.saveAgent(
                  const Agent(
                    id: 'a',
                    name: 'A',
                    description: 'base description',
                    surface: AgentSurface.chat,
                    settings: AgentSettings(
                      temperatureSet: true,
                      temperature: 0.4,
                    ),
                  ),
                );
          if (base is Skill) {
            await loader.saveSkill(
              base.copyWith(description: 'manual description'),
            );
          } else {
            await loader.saveAgent(
              (base as Agent).copyWith(
                description: 'manual description',
                settings: const AgentSettings(
                  temperatureSet: true,
                  temperature: 0.4,
                  tools: {AgentToolIds.web: true},
                ),
              ),
            );
          }
          await c.read(agentRegistryProvider.notifier).refresh();
          return ProposalPart(
            id: 'rename',
            summary: 'Rename',
            baseSnapshot: base is Skill
                ? AgentSchema.emitSkill(base)
                : AgentSchema.emitAgent(base as Agent, includeModel: false),
            document: skill
                ? {
                    'format': AgentSchema.skillFormat,
                    'id': 's',
                    'name': 'AI name',
                  }
                : {
                    'format': AgentSchema.agentFormat,
                    'agent': {
                      'id': 'a',
                      'identity': {'name': 'AI name'},
                      'settings': {'temperature': 0.8},
                    },
                  },
          );
        });
        final ctl = c.read(workshopControllerProvider.notifier);
        await pump(
          tester,
          Scaffold(
            body: ChangesPane(
              proposal: proposal,
              onApply: (checked) async {
                await ctl.apply(proposal!, checked);
              },
              onDiscard: () {},
              onOpenInEditor: (_) {},
            ),
          ),
        );
        expect(ctl.conflictsOf(proposal!), isEmpty);
        expect(
          tester.widget<Checkbox>(find.byType(Checkbox).first).value,
          isTrue,
        );
        final diff = tester.widget<DiffView>(find.byType(DiffView).first);
        expect(diff.after, contains('AI name'));
        expect(diff.after, contains('manual description'));
        expect(diff.after, isNot(contains('base description')));
        if (!skill) {
          final settings = tester.widget<DiffView>(find.byType(DiffView).at(1));
          expect(settings.after, contains('0.8'));
          expect(settings.after, contains('Web access: On'));
        }
        await tester.runAsync(() async {
          await tester.tap(find.textContaining('Apply ('));
          await pumpEventQueue();
        });
        final lib = c.read(agentLibraryProvider);
        expect(skill ? lib.skill('s')!.name : lib.agent('a')!.name, 'AI name');
        expect(
          skill ? lib.skill('s')!.description : lib.agent('a')!.description,
          'manual description',
        );
        if (!skill) {
          expect(lib.agent('a')!.settings.temperature, 0.8);
          expect(lib.agent('a')!.settings.tools[AgentToolIds.web], isTrue);
        }
      },
    );
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'AGT-18 proposal chip uses ${locale.languageCode} punctuation',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, const WorkshopScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        await propose(tester, newDocument(false, 'Coach'));
        expect(
          find.text(
            locale.languageCode == 'zh' ? '提案：可应用' : 'Proposal: Ready to apply',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('AGT-14 checker fields are localized in ${locale.languageCode}', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Builder(
            builder: (context) {
              final l10n = AppLocalizations.of(context);
              return Scaffold(
                body: Column(
                  children: [
                    Text(
                      checkIssueText(
                        l10n,
                        const CheckIssue(
                          'agent.identity.name',
                          'At most 60 characters, please.',
                        ),
                      ),
                    ),
                    Text(
                      checkIssueText(
                        l10n,
                        const CheckIssue(
                          'agent.skills[0].new.name',
                          'A name is required.',
                        ),
                      ),
                    ),
                    Text(
                      checkIssueText(
                        l10n,
                        const CheckIssue(
                          'agent.skills',
                          'No saved copy is available to restore this deleted skill.',
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('agent.'), findsNothing);
      expect(
        find.textContaining(locale.languageCode == 'zh' ? '名称' : 'Name'),
        findsNWidgets(2),
      );
      expect(
        find.textContaining(
          locale.languageCode == 'zh' ? '保存副本' : 'No saved copy',
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('REG-33 refused proposals stay clearly refused after reopening', (
    tester,
  ) async {
    final agent = await tester.runAsync(() async {
      final saved = await c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(id: 'a', name: 'A', surface: AgentSurface.chat),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      return saved;
    });
    await pump(tester, const WorkshopScreen());
    await propose(tester, AgentSchema.emitAgent(agent!, includeModel: false));
    expect(find.text('Changes not proposed'), findsOneWidget);
    expect(find.text('Proposed changes'), findsNothing);
    final route = ProviderScope.containerOf(
      tester.element(find.byType(ChangesPane)),
    );
    final sessionId = route.read(workshopControllerProvider).sessionId!;
    expect(route.read(workshopControllerProvider).openProposal, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      l10nProviderHost(c, WorkshopScreen(sessionId: sessionId)),
    );
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    expect(find.text('Changes not proposed'), findsOneWidget);
    expect(find.text('Proposed changes'), findsNothing);
  });

  // The Workshop has no title now, and Working on sits over the message box
  // (owner, 2026-11-16): at every width it stays clear of the top bar and the
  // box.
  testWidgets('REG-30 Working on never overlaps the top bar or the box', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [240.0, 360.0, 600.0, 900.0, 1300.0, 2000.0]) {
      tester.view.physicalSize = Size(width, 1600);
      await tester.pumpWidget(l10nProviderHost(c, const WorkshopScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Workshop'), findsNothing, reason: 'width $width');
      final workingOn = tester.getRect(find.textContaining('Working on:'));
      final bar = tester.getRect(find.byType(AppBar));
      final box = tester.getRect(find.byType(ChatInputBar));
      expect(workingOn.top, greaterThanOrEqualTo(bar.bottom), reason: '$width');
      expect(workingOn.bottom, lessThanOrEqualTo(box.top), reason: '$width');
    }
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    // The attached chat is a document-style chip in the box and on the sent
    // request (owner, 2026-11-16, request 28 note 2), the same on both; a
    // chat with no name kept is called "Chat".
    for (final label in const ['10:30', null]) {
      testWidgets('XC-36.12 an attached chat ${label ?? 'with no name'} '
          'reads the same on the chip and once sent ($locale)', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        tester.view.physicalSize = const Size(1100, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            WorkshopScreen(
              attachedChat: 'User: hi\n\nAgent: hello',
              attachedLabel: label == null
                  ? null
                  : AttachedLabel.time(label).encoded,
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final zh = locale.languageCode == 'zh';
        final shown = label == null
            ? l10n.navChat
            : (zh ? '10:30 的对话' : 'Chat from 10:30');
        Finder onChip() => find.descendant(
          of: find.byType(AttachedSessionChip),
          matching: find.text(shown),
        );
        expect(onChip(), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'fix it');
        await tester.pump();
        await tester.tap(findTooltip(l10n.actionSend));
        await tester.pumpAndSettle();
        expect(onChip(), findsOneWidget);
      });
    }
  }
}
