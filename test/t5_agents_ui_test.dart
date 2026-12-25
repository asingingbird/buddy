import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image_codec;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/row_menu.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Directory temp;
  late _StagedStore store;
  const channel = MethodChannel('plugins.flutter.io/file_selector');
  // PLAT-23: on Android the runner picks documents and imports
  // (`pickFiles`); it answers with what each test's file_selector mock picks.
  const runner = MethodChannel('incoming_file');

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(runner, (call) async {
          if (call.method != 'pickFiles') return null;
          final Object? paths;
          try {
            paths = await channel.invokeMethod<Object?>('openFiles');
          } on MissingPluginException {
            return const <Object?>[];
          }
          return [
            for (final path in (paths as List?)?.cast<String>() ?? <String>[])
              {
                'name': path.split('/').last,
                'path': path,
                'size': File(path).lengthSync(),
              },
          ];
        });
    db = AppDatabase(NativeDatabase.memory());
    store = _StagedStore(db);
    temp = await Directory.systemTemp.createTemp('t5_agents_');
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
      ],
    );
    final repo = container.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    for (final kind in ModelKind.values) {
      await repo.upsertModel(
        ent.Model(
          id: kind.name,
          providerId: 'p',
          apiName: kind.name,
          displayName: '${kind.name} model',
          kind: kind,
          caps: ent.ModelCapabilities(
            tools: true,
            vision: kind == ModelKind.chat,
            documents: kind == ModelKind.chat,
            imageGen: kind == ModelKind.image,
          ),
        ),
      );
    }
    await container.read(providersControllerProvider.future);
    await container.read(agentRegistryProvider.future);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(runner, null);
    debugDefaultTargetPlatformOverride = null;
    await pumpEventQueue();
    container.dispose();
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, screen));
    await tester.pumpAndSettle();
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'agent rows localize singular and plural skill counts in ${locale.languageCode}',
      (tester) async {
        await tester.runAsync(() async {
          final loader = container.read(agentLoaderProvider);
          await loader.saveSkill(const Skill(id: 's1', name: 'First skill'));
          await loader.saveSkill(const Skill(id: 's2', name: 'Second skill'));
          await loader.saveAgent(
            const Agent(
              id: 'a1',
              name: 'One skill',
              surface: AgentSurface.chat,
              skillIds: ['s1'],
            ),
          );
          await loader.saveAgent(
            const Agent(
              id: 'a2',
              name: 'Two skills',
              surface: AgentSurface.chat,
              skillIds: ['s1', 's2'],
            ),
          );
          await container.read(agentRegistryProvider.notifier).refresh();
        });
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(container, const AgentsScreen(), locale: locale),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(locale);
        expect(
          find.text(
            '${l10n.agentModelAny.characters.map((c) => c == ' ' ? '\u00a0' : c).join('\u2060')}\u00a0· ${l10n.agentSkillCount(1).characters.map((c) => c == ' ' ? '\u00a0' : c).join('\u2060')}',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            '${l10n.agentModelAny.characters.map((c) => c == ' ' ? '\u00a0' : c).join('\u2060')}\u00a0· ${l10n.agentSkillCount(2).characters.map((c) => c == ' ' ? '\u00a0' : c).join('\u2060')}',
          ),
          findsOneWidget,
        );
        expect(
          l10n.agentSkillCount(1),
          locale.languageCode == 'en' ? '1 skill' : '1 个技能',
        );
        expect(
          l10n.agentSkillCount(2),
          locale.languageCode == 'en' ? '2 skills' : '2 个技能',
        );
      },
    );
  }

  testWidgets(
    'agent and linked skill delete use shared red confirmation; Share stays first',
    (tester) async {
      const skill = Skill(id: 's', name: 'Rubric');
      const agent = Agent(
        id: 'a',
        name: 'Coach',
        surface: AgentSurface.chat,
        skillIds: ['s'],
      );
      await tester.runAsync(() async {
        final loader = container.read(agentLoaderProvider);
        await loader.saveSkill(skill);
        await loader.saveAgent(agent);
        await container.read(agentRegistryProvider.notifier).refresh();
      });
      await pump(tester, const AgentsScreen());
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AgentsScreen)),
      );
      await chooseRowAction(tester, l10n, agent.name, l10n.actionDelete);
      await tester.pumpAndSettle();
      final agentDialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: agentDialog,
          matching: find.text(l10n.agentDeleteConfirm(agent.name)),
        ),
        findsOneWidget,
      );
      final agentDelete = tester.widget<FilledButton>(
        find.descendant(
          of: agentDialog,
          matching: find.widgetWithText(FilledButton, l10n.agentDelete),
        ),
      );
      final scheme = Theme.of(tester.element(agentDialog)).colorScheme;
      expect(agentDelete.style!.backgroundColor!.resolve({}), scheme.error);
      expect(agentDelete.style!.foregroundColor!.resolve({}), scheme.onError);
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
      // Settings › Skills (owner, 2026-11-14).
      await pump(tester, const SkillsScreen());
      final row = find.ancestor(
        of: find.text(skill.name),
        matching: find.byType(ListTile),
      );
      // One ⋮ holding Share and Delete (owner, 2026-11-19, MENU-1 A).
      final actions = tester
          .widgetList<IconButton>(
            find.descendant(of: row, matching: find.byType(IconButton)),
          )
          .toList();
      expect(actions, hasLength(1));
      expect(actions.single.tooltip, l10n.moreActionsNamed(skill.name));
      await tester.tap(findTooltip(l10n.moreActionsNamed(skill.name)));
      await tester.pumpAndSettle();
      final items = tester
          .widgetList<MenuItemButton>(find.byType(MenuItemButton))
          .toList();
      expect(
        [for (final i in items) (i.child! as Text).data],
        [l10n.actionShare, l10n.actionDelete],
      );
      expect((items.first.leadingIcon! as Icon).icon, AppIcons.share);
      await tester.tap(find.text(l10n.actionDelete));
      await tester.pumpAndSettle();
      final skillDialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: skillDialog,
          matching: find.text(l10n.skillDeleteConfirm(skill.name, agent.name)),
        ),
        findsOneWidget,
      );
      final skillDelete = tester.widget<FilledButton>(
        find.descendant(
          of: skillDialog,
          matching: find.widgetWithText(FilledButton, l10n.skillDelete),
        ),
      );
      expect(skillDelete.style!.backgroundColor!.resolve({}), scheme.error);
      expect(skillDelete.style!.foregroundColor!.resolve({}), scheme.onError);
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
      expect(find.text(skill.name), findsOneWidget);
    },
  );

  testWidgets(
    'Markdown skill starts in source and preview preserves editable body',
    (tester) async {
      await pump(tester, const SkillEditorScreen());
      final source = find.byKey(const ValueKey('skill-markdown-source'));
      expect(source, findsOneWidget);
      expect(find.byType(AppSwitch), findsNothing);
      const markdown =
          '## Style\n- Muted colours\n\n### Reference\nKeep headings.';
      await tester.enterText(source, markdown);
      final l10n = AppLocalizations.of(tester.element(source));
      await tester.tap(find.text(l10n.skillPreview));
      await tester.pumpAndSettle();
      expect(source, findsNothing);
      expect(
        find.byKey(const ValueKey('skill-markdown-preview')),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.skillSource));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(source).controller!.text, markdown);
    },
  );

  testWidgets(
    'pasted SKILL front matter fills only blank metadata and saves body',
    (tester) async {
      await pump(tester, const SkillEditorScreen());
      const body = '## Rules\nKeep Markdown intact.\n';
      final source = find.byKey(const ValueKey('skill-markdown-source'));
      await tester.enterText(
        source,
        '---\nname: Imported\ndescription: Shared style\n---\n$body',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(source).controller!.text, body);
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(fields[0].controller!.text, 'Imported');
      expect(fields[1].controller!.text, 'Shared style');
      await tester.enterText(
        source,
        '---\nname: Replacement\ndescription: Other\n---\n$body',
      );
      await tester.pumpAndSettle();
      expect(fields[0].controller!.text, 'Imported');
      expect(fields[1].controller!.text, 'Shared style');
      final l10n = AppLocalizations.of(tester.element(source));
      await tester.tap(find.text(l10n.actionSave));
      await tester.pumpAndSettle();
      final saved = await tester.runAsync(
        () => container.read(agentRepoProvider).allSkills(),
      );
      expect(saved!.single.instructions, body);
      expect(saved.single.name, 'Imported');
    },
  );

  testWidgets(
    'file import appends Markdown to Instructions with separate accessible action',
    (tester) async {
      final path = '${temp.path}/style.md';
      await tester.runAsync(
        () => File(path).writeAsString(
          '---\nname: File style\ndescription: From disk\n---\n## File rules\nNo watermarks.',
        ),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => [path]);
      await pump(tester, const SkillEditorScreen());
      final source = find.byKey(const ValueKey('skill-markdown-source'));
      await tester.enterText(source, '## Existing rules');
      final l10n = AppLocalizations.of(tester.element(source));
      // "Import", beside Preview above the source (owner, 2026-11-16,
      // request 30), with no ellipsis (owner, 2026-11-20).
      expect(l10n.skillImportFile, 'Import');
      final action = find.widgetWithText(TextButton, l10n.skillImportFile);
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      final bounds = tester.getRect(action);
      expect(bounds.height, greaterThanOrEqualTo(48));
      expect(bounds.bottom, lessThanOrEqualTo(tester.getRect(source).top));
      expect(
        bounds.center.dy,
        closeTo(
          tester
              .getCenter(find.widgetWithText(TextButton, l10n.skillPreview))
              .dy,
          0.5,
        ),
      );
      // Frame settling does not await system-file I/O. Await the async action
      // wired to this button, retaining the geometry and persistence checks.
      await tester.runAsync(
        tester.widget<TextButton>(action).onPressed! as Future<void> Function(),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(source).controller!.text,
        '## Existing rules\n\n## File rules\nNo watermarks.',
      );
      await tester.tap(find.text(l10n.actionSave));
      await tester.pumpAndSettle();
      final saved = await tester.runAsync(
        () => container.read(agentRepoProvider).allSkills(),
      );
      expect(saved!.single.name, 'File style');
      expect(
        saved.single.instructions,
        '## Existing rules\n\n## File rules\nNo watermarks.',
      );
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  testWidgets(
    'agent surface segments suppress checks while retaining selection',
    (tester) async {
      await pump(tester, const AgentEditorScreen());
      final picker = find.byType(SegmentedButton<AgentSurface>);
      expect(
        tester.widget<SegmentedButton<AgentSurface>>(picker).showSelectedIcon,
        isFalse,
      );
      expect(tester.widget<SegmentedButton<AgentSurface>>(picker).selected, {
        AgentSurface.chat,
      });
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<AgentSurface>>(picker).selected, {
        AgentSurface.draw,
      });
      expect(
        find.descendant(of: picker, matching: find.byIcon(Icons.check)),
        findsNothing,
      );
    },
  );

  testWidgets('exported agent imports through preview with its skills', (
    tester,
  ) async {
    const skill = Skill(
      id: 's',
      name: 'Rubric',
      instructions: 'Score answers.',
    );
    const agent = Agent(
      id: 'a',
      name: 'Coach',
      surface: AgentSurface.chat,
      systemPrompt: 'Help practice.',
      skillIds: ['s'],
    );
    await tester.runAsync(() async {
      await container.read(agentLoaderProvider).saveSkill(skill);
      await container.read(agentLoaderProvider).saveAgent(agent);
      await container.read(agentRegistryProvider.notifier).refresh();
    });
    final path = '${temp.path}/coach.bs';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'getSavePath' ? path : [path],
        );
    Future<void>? exporting;
    Future<void>? importing;
    await pump(
      tester,
      Consumer(
        builder: (context, ref, _) => Scaffold(
          body: Column(
            children: [
              TextButton(
                onPressed: () => exporting = shareAgent(context, ref, agent),
                child: const Text('Export'),
              ),
              TextButton(
                onPressed: () => importing = importAgentOrSkill(context, ref),
                child: const Text('Open import'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.tap(find.text('Export'));
      await exporting;
      expect(
        AgentSchema.decode(await File(path).readAsString())['format'],
        AgentSchema.agentFormat,
      );
      debugDefaultTargetPlatformOverride = null;
      await tester.tap(find.text('Open import'));
      // Import awaits the preview closing; wait for the preview to open below,
      // not for the complete import action here.
      await pumpEventQueue();
    });
    final previewDeadline = DateTime.now().add(const Duration(seconds: 10));
    while (find.text('Coach').evaluate().isEmpty &&
        DateTime.now().isBefore(previewDeadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('Coach'), findsOneWidget);
    expect(find.text('Help practice.'), findsOneWidget);
    expect(find.text('Rubric'), findsOneWidget);
    final instruction = tester.widget<Text>(find.text('Help practice.'));
    expect(instruction.maxLines, isNull);
    expect(find.text('Rubric\nScore answers.'), findsOneWidget);
    final button = find.widgetWithText(FilledButton, 'Import');
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);

    await tester.runAsync(() async {
      await tester.tap(button);
      await importing;
    });
    await tester.pumpAndSettle();

    final saved = await tester.runAsync(
      () => container.read(agentRepoProvider).all(),
    );
    expect(saved, hasLength(2));
    final imported = saved!.firstWhere((a) => a.id != agent.id);
    expect(imported.systemPrompt, agent.systemPrompt);
    expect(imported.skillIds, ['s']);
  });

  testWidgets('editor picker offers only chat models', (tester) async {
    const agent = Agent(id: 'a', name: 'Coach', surface: AgentSurface.chat);
    await pump(tester, const AgentEditorScreen(agent: agent));

    await tester.tap(find.text('Any model'));
    await tester.pumpAndSettle();

    expect(find.text('chat model'), findsWidgets);
    for (final kind in ModelKind.values.where((k) => k != ModelKind.chat)) {
      expect(find.text('${kind.name} model'), findsNothing);
    }
  });

  testWidgets('Draw editor retains image models', (tester) async {
    await pump(
      tester,
      const AgentEditorScreen(initialSurface: AgentSurface.draw),
    );

    await tester.tap(find.text('Keep current').first);
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AgentEditorScreen)),
    );
    await tester.tap(find.text(l10n.drawSelectModel));
    await tester.pumpAndSettle();

    expect(find.text('image model'), findsWidgets);
    expect(find.text('chat model'), findsNothing);
  });

  testWidgets('skill identity and inline diffs include avatar and name', (
    tester,
  ) async {
    const before = Skill(id: 's', name: 'Old name', avatar: 'A');
    const after = Skill(id: 's', name: 'New name', avatar: 'B');
    await tester.runAsync(() async {
      await container.read(agentLoaderProvider).saveSkill(before);
      await container.read(agentRegistryProvider.notifier).refresh();
    });
    final proposal = ProposalPart(
      id: 'proposal',
      document: AgentSchema.emitSkill(after),
      summary: 'Identity edit',
    );
    await pump(
      tester,
      Scaffold(
        body: ChangesPane(
          proposal: proposal,
          onApply: (_) async {},
          onDiscard: () {},
          onOpenInEditor: (_) {},
        ),
      ),
    );

    expect(find.textContaining('A Old name'), findsWidgets);
    expect(find.textContaining('B New name'), findsWidgets);
    final l10n = AppLocalizations.of(tester.element(find.byType(ChangesPane)));
    expect(AgentSchemaText.skill(before, l10n), contains('A Old name'));
    expect(AgentSchemaText.skill(after, l10n), contains('B New name'));
  });

  for (final image in [false, true]) {
    for (final latePicker in [false, true]) {
      testWidgets(
        'Workshop releases ${image ? 'image' : 'document'} when ${latePicker ? 'picker finishes after close' : 'closed before send'}',
        (tester) async {
          final picked = Completer<List<String>>();
          final file = File(
            '${temp.path}/${image ? 'image.png' : 'notes.txt'}',
          );
          await tester.runAsync(() async {
            if (image) {
              await file.writeAsBytes(
                image_codec.encodePng(image_codec.Image(width: 2, height: 2)),
              );
            } else {
              await file.writeAsString('Reference notes');
            }
          });
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (_) => picked.future);
          await pump(tester, const WorkshopScreen());
          final composer = tester.widget<ChatInputBar>(
            find.byType(ChatInputBar),
          );
          await tester.runAsync(() async {
            if (image) {
              debugDefaultTargetPlatformOverride = TargetPlatform.linux;
              composer.onAttach();
            } else {
              composer.onAttachDoc();
            }
          });
          if (!latePicker) {
            await tester.runAsync(() async {
              picked.complete([file.path]);
              await store.saved.future.timeout(const Duration(seconds: 5));
              await pumpEventQueue();
            });
            await tester.pumpAndSettle();
            expect(store.staged, hasLength(1));
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() async {
            if (latePicker) picked.complete([file.path]);
            await pumpEventQueue();
          });
          debugDefaultTargetPlatformOverride = null;

          expect(store.staged, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets('Workshop discards attachment save finishing after close', (
    tester,
  ) async {
    final file = File('${temp.path}/notes.txt');
    await tester.runAsync(() => file.writeAsString('Reference notes'));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => [file.path]);
    store.saving = Completer<String>();
    await pump(tester, const WorkshopScreen());
    await tester.runAsync(() async {
      tester.widget<ChatInputBar>(find.byType(ChatInputBar)).onAttachDoc();
      await store.saved.future;
    });
    expect(store.staged, contains('file-0'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      store.saving!.complete('file-0');
      await pumpEventQueue();
    });

    expect(store.staged, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history displays pinned model names instead of opaque refs', (
    tester,
  ) async {
    const agent = Agent(
      id: 'a',
      name: 'Coach',
      surface: AgentSurface.chat,
      modelRef: 'p/chat',
    );
    await tester.runAsync(() async {
      final loader = container.read(agentLoaderProvider);
      await loader.saveAgent(agent);
      await loader.saveAgent(agent.copyWith(modelRef: 'p/image'));
      await container.read(agentRegistryProvider.notifier).refresh();
    });
    await pump(tester, const AgentHistoryScreen.agent(agent: agent));

    await tester.tap(find.text('Edited by you'));
    await tester.pumpAndSettle();

    expect(find.textContaining('chat model'), findsWidgets);
    expect(find.textContaining('image model'), findsWidgets);
    expect(find.textContaining('p/chat'), findsNothing);
    expect(find.textContaining('p/image'), findsNothing);
  });

  for (final deleted in [false, true]) {
    testWidgets(
      'AGT-18 export ${deleted ? 'omits a deleted pin' : 'keeps a resolved portable pin'}',
      (tester) async {
        final agent = Agent(
          id: 'a',
          name: 'Pinned',
          surface: AgentSurface.chat,
          modelRef: deleted ? 'private-provider/1730000' : 'p/chat',
        );
        final file = File('${temp.path}/pinned.bs');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              channel,
              (call) async => call.method == 'getSavePath' ? file.path : null,
            );
        await pump(
          tester,
          Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () => shareAgent(context, ref, agent),
                child: const Text('Export'),
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          await tester.tap(find.text('Export'));
          for (var i = 0; i < 200; i++) {
            if (await file.exists()) {
              try {
                AgentSchema.decode(await file.readAsString());
                break;
              } on FormatException {
                /* Wait for the write to finish. */
              }
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          debugDefaultTargetPlatformOverride = null;
        });
        final document = AgentSchema.decode(
          await tester.runAsync(file.readAsString) ?? '',
        );
        if (deleted) {
          expect(document['agent'] as Map, isNot(contains('model')));
          expect(AgentSchema.encode(document), isNot(contains('1730000')));
        } else {
          final parsed = AgentSchema.parseAgent(document);
          expect(parsed.modelName, 'chat');
          expect(parsed.modelKind, ProviderKind.openAiCompatible.name);
        }
      },
    );
  }

  testWidgets('incoming agent preview never deletes a desktop original', (
    tester,
  ) async {
    final file = File('${temp.path}/original.bs');
    final document = AgentSchema.encode(
      AgentSchema.emitAgent(
        const Agent(id: 'a', name: 'Original', surface: AgentSurface.chat),
        includeId: false,
      ),
    );
    await tester.runAsync(() => file.writeAsString(document));
    await pump(
      tester,
      Consumer(
        builder: (context, ref, _) => Scaffold(
          body: TextButton(
            onPressed: () =>
                importAgentOrSkill(context, ref, incomingPath: file.path),
            child: const Text('Open incoming'),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('Open incoming'));
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    for (
      var frame = 0;
      frame < 100 && find.text('Cancel').evaluate().isEmpty;
      frame++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.runAsync(pumpEventQueue);
    expect(await tester.runAsync(file.readAsString), document);
  });

  for (final (name, bytes, header) in [
    ('bad-header.md', utf8.encode('---\nname: [unclosed\n---\nBody'), true),
    ('binary.md', const [0xff, 0xfe, 0x00], false),
  ]) {
    testWidgets('REG196 incoming $name names why it was not imported', (
      tester,
    ) async {
      final file = File('${temp.path}/$name');
      await tester.runAsync(() => file.writeAsBytes(bytes));
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  importAgentOrSkill(context, ref, incomingPath: file.path),
              child: const Text('Open incoming'),
            ),
          ),
        ),
      );
      final l10n = lookupAppLocalizations(const Locale('en'));
      final message = header
          ? l10n.skillMarkdownInvalidHeader
          : l10n.importNotValid;
      await tester.runAsync(() async {
        await tester.tap(find.text('Open incoming'));
        await pumpEventQueue();
      });
      for (
        var frame = 0;
        frame < 100 && find.text(message).evaluate().isEmpty;
        frame++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.text(message), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _StagedStore extends AttachmentStore {
  _StagedStore(super.db);
  final staged = <String>{};
  final saved = Completer<void>();
  Completer<String>? saving;

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = 'file-${staged.length}';
    staged.add(id);
    if (!saved.isCompleted) saved.complete();
    return saving == null ? id : saving!.future;
  }

  @override
  Future<void> discardIfUnreferenced(String id) async => staged.remove(id);
}
