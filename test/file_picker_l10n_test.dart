import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ProviderKind;
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/file_type_groups.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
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

class _Picker extends FileSelectorPlatform {
  List<XTypeGroup>? groups;
  Completer<List<XFile>>? pending;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    groups = acceptedTypeGroups;
    return pending == null ? <XFile>[] : await pending!.future;
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    groups = acceptedTypeGroups;
    return null;
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    groups = acceptedTypeGroups;
    return null;
  }
}

class _DeferredFile extends XFile {
  _DeferredFile() : super('/document.pdf', name: 'document.pdf');
  final started = Completer<void>();
  final release = Completer<void>();
  int reads = 0;

  @override
  Future<int> length() async {
    started.complete();
    await release.future;
    return 3;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    return Uint8List.fromList([1, 2, 3]);
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _Picker picker;
  late Directory dir;
  late FileSelectorPlatform oldPicker;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPicker = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker = _Picker();
    oldPaths = PathProviderPlatform.instance;
    dir = await Directory.systemTemp.createTemp('picker-l10n');
    PathProviderPlatform.instance = _Paths(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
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
            apiName: 'm',
            displayName: 'M',
            caps: ent.ModelCapabilities(
              vision: true,
              documents: true,
              tools: true,
            ),
          ),
        );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
  });
  tearDown(() async {
    c.dispose();
    await db.close();
    await dir.delete(recursive: true);
    FileSelectorPlatform.instance = oldPicker;
    PathProviderPlatform.instance = oldPaths;
  });
  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, child, locale: const Locale('zh')),
    );
    await tester.pumpAndSettle();
  }

  for (final screen in ['chat', 'workshop']) {
    testWidgets('$screen image and document filters follow Chinese UI', (
      tester,
    ) async {
      await pump(
        tester,
        screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
      );
      if (screen == 'chat') {
        c.read(chatControllerProvider.notifier).setModel('p/m');
      }
      if (screen == 'workshop') {
        c.read(workshopControllerProvider.notifier).setModel('p/m');
      }
      await tester.pumpAndSettle();
      if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
        await tester.tap(
          findTooltip(
            lookupAppLocalizations(const Locale('zh')).chatAddAttachment,
          ),
        );
        await tester.pumpAndSettle();
      }
      final panel = tester.widget<ComposerAttachmentPanel>(
        find.byType(ComposerAttachmentPanel),
      );
      final l10n = lookupAppLocalizations(const Locale('zh'));
      for (final label in [l10n.chatAttachPhoto, l10n.chatAttachFile]) {
        panel.options.singleWhere((o) => o.label == label).onTap();
        await tester.pump();
        expect(
          picker.groups!.single.label,
          label == l10n.chatAttachPhoto ? '图片' : '文档',
        );
        expect(
          picker.groups!.single.extensions,
          label == l10n.chatAttachPhoto
              ? FileTypeGroups.images.extensions
              : FileTypeGroups.documents.extensions,
        );
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  testWidgets('REG196 Workshop closed while a picked file\'s length is read', (
    tester,
  ) async {
    await pump(tester, const WorkshopScreen());
    c.read(workshopControllerProvider.notifier).setModel('p/m');
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('zh'));
    if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
      await tester.tap(findTooltip(l10n.chatAddAttachment));
      await tester.pumpAndSettle();
    }
    picker.pending = Completer<List<XFile>>();
    tester
        .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
        .options
        .singleWhere((o) => o.label == l10n.chatAttachFile)
        .onTap();
    await tester.pump();
    final file = _DeferredFile();
    picker.pending!.complete([file]);
    final clock = Stopwatch()..start();
    while (!file.started.isCompleted &&
        clock.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(file.started.isCompleted, isTrue);
    await tester.pumpWidget(const SizedBox());
    file.release.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(file.reads, 0);
    expect(await tester.runAsync(db.select(db.attachments).get), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('backup picker uses Buddy 备份', (tester) async {
    await pump(tester, const BackupSettingsScreen());
    await tester.tap(
      find.text(lookupAppLocalizations(const Locale('zh')).backupChooseFile),
    );
    await tester.pump();
    expect(picker.groups!.single.label, 'Buddy 备份');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('skill instructions picker uses 文本', (tester) async {
    await pump(tester, const SkillEditorScreen());
    // "Import" beside Preview (owner, 2026-11-16, request 30), with no
    // ellipsis (owner, 2026-11-20).
    expect(find.text('导入'), findsOneWidget);
    await tester.tap(
      find.text(lookupAppLocalizations(const Locale('zh')).skillImportFile),
    );
    await tester.pump();
    expect(picker.groups!.single.label, '文本');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('Scribe Save uses the shared Markdown catalog label', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setString(
            'scribe.history',
            jsonEncode([
              const ScribeEntry(
                id: 'note',
                input: 'Source',
                output: 'Result',
                phase: ScribePhase.done,
                mode: ScribeMode.rewrite,
              ).toJson(),
            ]),
          );
    });
    await pump(tester, const ScribeScreen());
    await tester.tap(
      findTooltip(lookupAppLocalizations(const Locale('zh')).actionSave),
    );
    await tester.pump();
    expect(picker.groups!.single.label, 'Markdown');
    expect(
      picker.groups!.single.extensions,
      FileTypeGroups.markdown.extensions,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final kind in ['agent', 'skill', 'import']) {
    testWidgets('$kind sharing picker uses the Chinese catalog', (
      tester,
    ) async {
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () {
              if (kind == 'agent') {
                shareAgent(
                  context,
                  ref,
                  const Agent(id: 'a', name: 'A', surface: AgentSurface.chat),
                );
              } else if (kind == 'skill') {
                shareSkill(
                  context,
                  ref,
                  const Skill(id: 's', name: 'S', instructions: 'Text'),
                );
              } else {
                importAgentOrSkill(context, ref);
              }
            },
            child: const Text('Go'),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pump();
      // A skill's Share asks Buddy file or Markdown first.
      if (kind == 'skill') {
        await tester.pumpAndSettle();
        await tester.tap(find.text('Markdown（.md）'));
        await tester.pump();
      }
      expect(
        picker.groups!.single.label,
        kind == 'skill' ? 'Markdown' : 'Buddy 智能体或技能',
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  for (final multiple in [true, false]) {
    test(
      'desktop shared image picker localizes both selection modes ($multiple)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await pickImages(
          lookupAppLocalizations(const Locale('zh')),
          settings: null,
          multiple: multiple,
        );
        expect(picker.groups!.single.label, '图片');
        expect(
          picker.groups!.single.mimeTypes,
          FileTypeGroups.images.mimeTypes,
        );
        expect(
          picker.groups!.single.uniformTypeIdentifiers,
          FileTypeGroups.images.uniformTypeIdentifiers,
        );
      },
    );
  }
  test('conversation export filter uses 文档', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await deliverShare(
      ShareFile(
        name: 'chat.html',
        bytes: Uint8List(0),
        mimeType: 'text/html',
        subject: 'Chat',
      ),
      lookupAppLocalizations(const Locale('zh')),
    );
    expect(picker.groups!.single.label, '文档');
    expect(picker.groups!.single.extensions, ['html']);
  });
}
