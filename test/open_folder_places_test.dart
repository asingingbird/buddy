import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart' show ProviderKind;
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/open_location.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

/// Open dialogs that record the folder each opened in; the user backs out.
class _Dialogs extends FileSelectorPlatform {
  final opened = <String?>[];

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened.add(initialDirectory);
    return const [];
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened.add(initialDirectory);
    return null;
  }
}

/// A Draw composer that takes references.
class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
  );
}

/// Owner, 2026-11-25: every open dialog on a computer opens in the folder the
/// last one picked from. Each place that opens one is checked here, with the
/// folder remembered beforehand.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late ProviderContainer c;
  late _Dialogs dialogs;
  late Directory dir;
  late String kept;
  late FileSelectorPlatform oldDialogs;
  late PathProviderPlatform oldPaths;

  group('Tools and imports', () {
    setUp(() async {
      oldDialogs = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = dialogs = _Dialogs();
      oldPaths = PathProviderPlatform.instance;
      dir = await Directory.systemTemp.createTemp('open-folder-places');
      kept = (Directory('${dir.path}/kept')..createSync()).path;
      PathProviderPlatform.instance = _Paths(dir.path);
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_Draw.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
        ],
      );
      final providers = c.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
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
      await c.read(settingsRepoProvider).setString(lastOpenFolderKey, kept);
    });

    tearDown(() async {
      c.dispose();
      await db.close();
      await dir.delete(recursive: true);
      FileSelectorPlatform.instance = oldDialogs;
      PathProviderPlatform.instance = oldPaths;
    });

    Future<void> pump(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(c, child));
      await tester.pumpAndSettle();
    }

    /// Frames with real time between them, for the settings read before the
    /// dialog opens.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5 && dialogs.opened.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    /// Taps the composer's attachment [label], opening its panel first.
    Future<void> attach(WidgetTester tester, String label, String open) async {
      if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
        await tester.tap(findTooltip(open));
        await tester.pumpAndSettle();
      }
      tester
          .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
          .options
          .singleWhere((o) => o.label == label)
          .onTap();
      await settle(tester);
    }

    for (final screen in ['Chat', 'Workshop']) {
      for (final photo in [true, false]) {
        testWidgets('$screen: attaching a ${photo ? 'picture' : 'file'}', (
          tester,
        ) async {
          await pump(
            tester,
            screen == 'Chat' ? const ChatScreen() : const WorkshopScreen(),
          );
          if (screen == 'Chat') {
            c.read(chatControllerProvider.notifier).setModel('p/m');
          } else {
            c.read(workshopControllerProvider.notifier).setModel('p/m');
          }
          await tester.pumpAndSettle();
          await attach(
            tester,
            photo ? en.chatAttachPhoto : en.chatAttachFile,
            en.chatAddAttachment,
          );
          expect(dialogs.opened, [kept]);
        }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      }
    }

    testWidgets('Draw: adding a reference picture', (tester) async {
      await pump(tester, const DrawScreen());
      await attach(tester, en.chatAttachPhoto, en.drawAddReference);
      expect(dialogs.opened, [kept]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('OCR: Choose image', (tester) async {
      await pump(tester, const OcrScreen());
      await tester.tap(find.text(en.ocrActionChooseImage));
      await settle(tester);
      expect(dialogs.opened, [kept]);
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Translate: Choose image', (tester) async {
      await pump(tester, const TranslateScreen());
      await tester.tap(
        findTooltip(en.ocrActionChooseImage).hitTestable().first,
      );
      await settle(tester);
      expect(dialogs.opened, [kept]);
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the skill editor\'s Import', (tester) async {
      await pump(tester, const SkillEditorScreen());
      await tester.tap(find.text(en.skillImportFile));
      await settle(tester);
      expect(dialogs.opened, [kept]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    for (final kind in ['agent or skill', 'MCP server']) {
      testWidgets('importing an $kind', (tester) async {
        await pump(
          tester,
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => kind == 'MCP server'
                  ? importMcpServer(context, ref)
                  : importAgentOrSkill(context, ref),
              child: const Text('Import'),
            ),
          ),
        );
        await tester.tap(find.text('Import'));
        await settle(tester);
        expect(dialogs.opened, [kept]);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }
  });

  // The fixture brings its own dialogs and database.
  group('Back up & restore', () {
    for (final change in [false, true]) {
      backupTestWidgets(
        change ? 'the Restore page\'s Change file…' : 'Choose backup file…',
        (tester) async {
          final fixture = BackupUiFixture();
          await fixture.init(tester);
          final folder = '${fixture.root.path}/backups';
          await tester.runAsync(() async {
            await Directory(folder).create();
            await fixture.container
                .read(settingsRepoProvider)
                .setString(lastOpenFolderKey, folder);
          });
          await fixture.pump(
            tester,
            change
                ? BackupRestoreScreen(
                    filePath: '${fixture.root.path}/missing.bbk',
                  )
                : const BackupSettingsScreen(),
          );
          await backupTap(
            tester,
            find.text(change ? en.backupChangeFile : en.backupChooseFile),
          );
          await backupWait(tester, () => fixture.picker.opens == 1);
          expect(fixture.picker.openedIn, [folder]);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
