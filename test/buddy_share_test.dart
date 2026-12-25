import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/buddy_share.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Buddy share files (owner, 2026-11-21): an agent, a skill and an MCP server
/// are all shared as `.bs`, whose JSON `format` says which; import from any
/// library page sends one where it belongs; a skill's Share asks Buddy file
/// or Markdown.
void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  group('what a share file holds', () {
    test('its format says: a server, else an agent or skill', () {
      expect(
        buddyShareKindOf(
          jsonEncode({'format': mcpShareFormat, 'server': <String, Object>{}}),
        ),
        BuddyShareKind.mcpServer,
      );
      for (final format in [AgentSchema.agentFormat, AgentSchema.skillFormat]) {
        expect(
          buddyShareKindOf(jsonEncode({'format': format})),
          BuddyShareKind.agentOrSkill,
          reason: format,
        );
      }
      expect(buddyShareKindOf('not json'), isNull);
      expect(buddyShareKindOf('[1, 2]'), isNull);
      expect(buddyShareKindOf('{"name": "x"}'), isNull);
    });

    test('a .bs in any case is one, and opens through the agents and '
        'skills\' import', () {
      expect(isBuddyShareName('Coach.BS'), isTrue);
      expect(isBuddyShareName('Coach.bs.txt'), isFalse);
      expect(
        incomingFileKind('/inbox/Coach.bs'),
        IncomingFileKind.agentOrSkill,
      );
      expect(mcpShareExt, buddyShareExt);
    });
  });

  group('pages', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _Files files;
    late FileSelectorPlatform previousFiles;
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('buddy-share-');
      db = AppDatabase(NativeDatabase.memory());
      files = _Files('${root.path}/saved');
      previousFiles = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = files;
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
    });

    tearDown(() async {
      FileSelectorPlatform.instance = previousFiles;
      debugDefaultTargetPlatformOverride = null;
      c.dispose();
      await db.close();
      await root.delete(recursive: true);
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }

    /// Settings' Skills and MCP servers pages under one router, on a
    /// computer (Share saves through Save as…, the fake [_Files]).
    Future<GoRouter> pumpApp(WidgetTester tester, String location) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 's1',
                name: 'Plain words',
                avatar: '🦉',
                description: 'Short sentences.',
                instructions: 'Write plainly.',
              ),
            );
        await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a1',
                name: 'Coach',
                surface: AgentSurface.chat,
                skillIds: ['s1'],
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      final router = GoRouter(
        initialLocation: location,
        routes: [
          GoRoute(
            path: AgentsScreen.route,
            builder: (_, _) => const AgentsScreen(),
          ),
          GoRoute(
            path: SkillsScreen.route,
            builder: (_, _) => const SkillsScreen(),
          ),
          GoRoute(
            path: McpServersScreen.route,
            builder: (_, _) => const McpServersScreen(),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/add/:entry',
            builder: (_, s) => McpServerSetupScreen(
              entryId: s.pathParameters['entry']!,
              prefill: s.extra is McpServerPrefill
                  ? s.extra! as McpServerPrefill
                  : null,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await settle(tester);
      return router;
    }

    Future<void> finish(WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 9));
    }

    Future<void> shareSkillRow(WidgetTester tester) async {
      await tester.tap(findTooltip(en.moreActionsNamed('Plain words')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionShare));
      await settle(tester);
    }

    String saved() => File('${root.path}/saved').readAsStringSync();

    testWidgets('a skill\'s Share asks first; Buddy file saves its whole '
        'document, avatar too, as .bs', (tester) async {
      await pumpApp(tester, SkillsScreen.route);
      await shareSkillRow(tester);
      expect(find.text(en.skillShareTitle('Plain words')), findsOneWidget);
      expect(find.text(en.skillShareBuddyHint), findsOneWidget);
      expect(find.text(en.skillShareMarkdownHint), findsOneWidget);
      await tester.tap(find.text(en.skillShareBuddy));
      await settle(tester);
      expect(files.suggestedName, 'Plain words.bs');
      final doc = jsonDecode(saved()) as Map<String, Object?>;
      expect(doc.keys.first, 'format');
      expect(doc['format'], AgentSchema.skillFormat);
      expect(doc['name'], 'Plain words');
      expect(doc['avatar'], '🦉');
      expect(doc['instructions'], 'Write plainly.');
      expect(doc.containsKey('id'), isFalse);
      await finish(tester);
    });

    testWidgets('Markdown saves it for other apps, without the avatar; '
        'Cancel saves nothing', (tester) async {
      await pumpApp(tester, SkillsScreen.route);
      await shareSkillRow(tester);
      await tester.tap(find.text(en.actionCancel));
      await settle(tester);
      expect(files.saves, 0);

      await shareSkillRow(tester);
      await tester.tap(find.text(en.skillShareMarkdown));
      await settle(tester);
      expect(files.suggestedName, 'Plain words.md');
      expect(saved(), startsWith('---\nname: "Plain words"\n'));
      expect(saved(), endsWith('Write plainly.'));
      expect(saved(), isNot(contains('🦉')));
      await finish(tester);
    });

    testWidgets('an agent\'s Share saves a .bs holding its agent document', (
      tester,
    ) async {
      await pumpApp(tester, AgentsScreen.route);
      await tester.tap(findTooltip(en.moreActionsNamed('Coach')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionShare));
      await settle(tester);
      expect(files.suggestedName, 'Coach.bs');
      final doc = jsonDecode(saved()) as Map<String, Object?>;
      expect(doc.keys.first, 'format');
      expect(doc['format'], AgentSchema.agentFormat);
      await finish(tester);
    });

    testWidgets('a server\'s Share saves a .bs', (tester) async {
      await tester.runAsync<void>(
        () => c
            .read(mcpServerRepoProvider)
            .upsert(
              McpServerConfig(
                id: 'nt',
                title: 'Notes',
                url: 'https://notes.example.com/mcp',
                createdAt: DateTime(2026),
              ),
            ),
      );
      await pumpApp(tester, McpServersScreen.route);
      await tester.tap(findTooltip(en.moreActionsNamed('Notes')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionShare));
      await settle(tester);
      expect(files.suggestedName, 'Notes.bs');
      expect(
        (jsonDecode(saved()) as Map<String, Object?>)['format'],
        mcpShareFormat,
      );
      await finish(tester);
    });

    testWidgets('a server\'s .bs imported on Skills opens the servers\' add '
        'page filled in', (tester) async {
      files.open = XFile.fromData(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'format': mcpShareFormat,
              'server': {
                'title': 'Home',
                'url': 'https://home.example/mcp',
                'authKind': 'none',
              },
            }),
          ),
        ),
        name: 'Home.bs',
        path: '${root.path}/Home.bs',
      );
      final router = await pumpApp(tester, SkillsScreen.route);
      await chooseNew(tester, en.skillNew, en.agentImport);
      await settle(tester);
      expect(
        router.state.uri.path,
        '${McpServersScreen.route}/add/$mcpCustomServerId',
      );
      final setup = tester.widget<McpServerSetupScreen>(
        find.byType(McpServerSetupScreen),
      );
      expect(setup.prefill?.url, 'https://home.example/mcp');
      await finish(tester);
    });

    testWidgets('Import offers .bs and the common formats, never Buddy\'s '
        'earlier names; a .bs that holds none of the three says so', (
      tester,
    ) async {
      files.open = XFile.fromData(
        Uint8List.fromList(utf8.encode('not json')),
        name: 'Broken.bs',
        path: '${root.path}/Broken.bs',
      );
      await pumpApp(tester, SkillsScreen.route);
      await chooseNew(tester, en.skillNew, en.agentImport);
      await settle(tester);
      expect(
        files.offered,
        unorderedEquals(['bs', 'json', 'md', 'markdown', 'txt']),
      );
      expect(
        c
            .read(notificationServiceProvider.notifier)
            .pendingToast
            ?.notice
            .message,
        en.shareImportNotValid,
      );
      await finish(tester);
    });

    testWidgets('MCP servers\' Import offers .bs and .json; a broken .bs says '
        'it holds none of the three', (tester) async {
      files.open = XFile.fromData(
        Uint8List.fromList(utf8.encode('not json')),
        name: 'Broken.bs',
        path: '${root.path}/Broken.bs',
      );
      await pumpApp(tester, McpServersScreen.route);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentImport);
      await settle(tester);
      expect(files.offered, unorderedEquals(['bs', 'json']));
      expect(
        c
            .read(notificationServiceProvider.notifier)
            .pendingToast
            ?.notice
            .message,
        en.shareImportNotValid,
      );
      await finish(tester);
    });

    testWidgets('a skill\'s .bs imported on MCP servers opens the skill\'s '
        'import preview', (tester) async {
      files.open = XFile.fromData(
        Uint8List.fromList(
          utf8.encode(
            AgentSchema.encode(
              AgentSchema.emitSkill(
                const Skill(
                  id: '',
                  name: 'Kind tone',
                  instructions: 'Be kind.',
                ),
                includeId: false,
              ),
            ),
          ),
        ),
        name: 'Kind tone.bs',
        path: '${root.path}/Kind tone.bs',
      );
      await pumpApp(tester, McpServersScreen.route);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentImport);
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Kind tone'), findsWidgets);
      expect(find.text(en.mcpImportNotValid), findsNothing);
      await finish(tester);
    });
  });
}

class _Files extends FileSelectorPlatform {
  _Files(this.savePath);
  final String savePath;
  var saves = 0;
  String? suggestedName;
  XFile? open;

  /// The extensions the last open dialog offered.
  List<String>? offered;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    suggestedName = options.suggestedName;
    return FileSaveLocation(savePath);
  }

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    offered = [for (final g in acceptedTypeGroups!) ...?g.extensions];
    return [?open];
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    offered = [for (final g in acceptedTypeGroups!) ...?g.extensions];
    return open;
  }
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
