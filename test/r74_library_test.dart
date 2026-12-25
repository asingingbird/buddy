import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:buddy/ui/widgets/more_actions_menu.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/row_menu.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The owner's requests 30, 33 and 34 (2026-11-16): the skill editor's
/// History and Import beside Preview and its Used by agents opening their
/// editor; an agent row's Duplicate and Share as buttons beside a red
/// Delete, no ⋮; and files dropped anywhere on Settings › Agents or Skills
/// below the search row imported as Import imports them.
void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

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

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Researcher has the Summarize skill; Painter has none.
  Future<Skill> seed(WidgetTester tester) async {
    late Skill skill;
    await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      skill = await loader.saveSkill(
        const Skill(id: 's1', name: 'Summarize', instructions: 'Be brief.'),
      );
      await loader.saveAgent(
        Agent(
          id: 'a1',
          name: 'Researcher',
          surface: AgentSurface.chat,
          skillIds: [skill.id],
        ),
      );
      await loader.saveAgent(
        const Agent(id: 'a2', name: 'Painter', surface: AgentSurface.chat),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    return c.read(agentLibraryProvider).skill(skill.id)!;
  }

  Future<void> host(
    WidgetTester tester,
    Widget home, {
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(l10nProviderHost(c, home, locale: locale));
    await tester.pumpAndSettle();
  }

  group('request 30: the skill editor', () {
    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      testWidgets('${locale.languageCode}: History and Import sit beside '
          'Preview, in its style', (tester) async {
        window(tester, const Size(1280, 800));
        final skill = await seed(tester);
        await host(tester, SkillEditorScreen(skill: skill), locale: locale);

        expect(
          l10n.skillImportFile,
          // No ellipsis (owner, 2026-11-20).
          locale.languageCode == 'en' ? 'Import' : '导入',
        );
        final preview = find.widgetWithText(TextButton, l10n.skillPreview);
        final history = find.widgetWithText(TextButton, l10n.agentHistory);
        final import = find.widgetWithText(TextButton, l10n.skillImportFile);
        for (final button in [preview, history, import]) {
          expect(button, findsOneWidget);
        }
        final row = tester.getRect(preview);
        final label = tester.getRect(
          find.text(l10n.skillMarkdownInstructions.toUpperCase()).hitTestable(),
        );
        for (final button in [history, import]) {
          final rect = tester.getRect(button);
          expect(rect.center.dy, closeTo(row.center.dy, 0.5));
          expect(rect.height, row.height);
          expect(rect.left, greaterThanOrEqualTo(label.right));
          expect(
            tester.widget<TextButton>(button).style,
            tester.widget<TextButton>(preview).style,
          );
        }
        // History, Import, Preview, left to right.
        expect(
          tester.getRect(history).right,
          lessThanOrEqualTo(tester.getRect(import).left),
        );
        expect(tester.getRect(import).right, lessThanOrEqualTo(row.left));
        // Nothing of either is left below the instructions.
        final source = tester.getRect(
          find.byKey(const ValueKey('skill-markdown-source')),
        );
        expect(tester.getRect(history).bottom, lessThan(source.top));
        expect(find.text('Import from file…'), findsNothing);
      });
    }

    testWidgets('a new skill has Import and Preview, no History', (
      tester,
    ) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      await host(tester, const SkillEditorScreen());
      expect(find.widgetWithText(TextButton, _en.agentHistory), findsNothing);
      expect(
        tester
            .getCenter(find.widgetWithText(TextButton, _en.skillImportFile))
            .dy,
        closeTo(
          tester
              .getCenter(find.widgetWithText(TextButton, _en.skillPreview))
              .dy,
          0.5,
        ),
      );
    });

    testWidgets('a Used by agent opens its editor, and Back returns to the '
        'skill', (tester) async {
      window(tester, const Size(1280, 800));
      final skill = await seed(tester);
      await host(tester, SkillEditorScreen(skill: skill));

      final pill = find.widgetWithText(ActionChip, 'Researcher');
      await tester.ensureVisible(pill);
      await tester.pumpAndSettle();
      await tester.tap(pill);
      await tester.pumpAndSettle();
      final editor = tester.widget<AgentEditorScreen>(
        find.byType(AgentEditorScreen),
      );
      expect(editor.agent?.id, 'a1');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(find.byType(SkillEditorScreen), findsOneWidget);
      expect(find.text('Summarize'), findsWidgets);
    });
  });

  // Request 33's buttons are in each row's ⋮ since the owner's MENU-1 A
  // (2026-11-19; test/r86_agents_menu_test.dart); its other choices hold:
  // no Edit with AI on the row, Duplicate adds a copy, Delete is red.
  group('request 33: an agent row', () {
    testWidgets('has a ⋮ holding Duplicate, Share and a red Delete, and no '
        'Edit with AI', (tester) async {
      window(tester, const Size(390, 844));
      await seed(tester);
      await host(tester, const AgentsScreen());

      expect(find.byType(MoreActionsMenu), findsNWidgets(2));
      expect(find.text(_en.agentEditWithAi), findsNothing);
      expect(find.widgetWithIcon(IconButton, AppIcons.copy), findsNothing);
      expect(find.widgetWithIcon(IconButton, AppIcons.share), findsNothing);
      expect(find.widgetWithIcon(IconButton, AppIcons.delete), findsNothing);
      await tester.tap(findTooltip(_en.moreActionsNamed('Researcher')));
      await tester.pumpAndSettle();
      final items = tester
          .widgetList<MenuItemButton>(find.byType(MenuItemButton))
          .toList();
      expect(
        [for (final i in items) (i.child! as Text).data],
        [_en.actionDuplicate, _en.actionShare, _en.actionDelete],
      );
      expect(
        [for (final i in items) (i.leadingIcon! as Icon).icon],
        [AppIcons.copy, AppIcons.share, AppIcons.delete],
      );
      expect(find.text(_en.agentEditWithAi), findsNothing);
      final error = Theme.of(
        tester.element(find.text(_en.actionDelete)),
      ).colorScheme.error;
      expect(
        tester
            .renderObject<RenderParagraph>(find.text(_en.actionDelete))
            .text
            .style
            ?.color,
        error,
      );
      expect(_zh.actionDuplicate, '复制');
    });

    testWidgets('Duplicate adds a copy of the agent', (tester) async {
      window(tester, const Size(390, 844));
      await seed(tester);
      await host(tester, const AgentsScreen());
      await chooseRowAction(tester, _en, 'Painter', _en.actionDuplicate);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text(_en.agentCopyName('Painter')), findsOneWidget);
    });

    testWidgets('a skill row\'s Delete is red too', (tester) async {
      window(tester, const Size(390, 844));
      await seed(tester);
      await host(tester, const SkillsScreen());
      await tester.tap(findTooltip(_en.moreActionsNamed('Summarize')));
      await tester.pumpAndSettle();
      final error = Theme.of(
        tester.element(find.text(_en.actionDelete)),
      ).colorScheme.error;
      expect(
        tester
            .renderObject<RenderParagraph>(find.text(_en.actionDelete))
            .text
            .style
            ?.color,
        error,
      );
    });

    testWidgets('on a narrow phone at text ×2 the ⋮ goes below the name, '
        'which keeps its line', (tester) async {
      window(tester, const Size(320, 640));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await seed(tester);
      await host(tester, const AgentsScreen());
      final name = tester.getRect(find.text('Researcher'));
      expect(name.width, greaterThan(100));
      final more = tester.getRect(
        findTooltip(_en.moreActionsNamed('Researcher')),
      );
      expect(more.top, greaterThanOrEqualTo(name.bottom));
      expect(tester.takeException(), isNull);
    });
  });

  group('request 34: files dropped on the page', () {
    Finder dropZone() => find.byWidgetPredicate(
      (widget) => widget is FileDropTarget && widget.enabled,
    );

    Future<File> agentFile(
      WidgetTester tester,
      Directory dir, [
      String name = 'Trip planner',
    ]) async {
      final file = File('${dir.path}/$name.bs');
      await tester.runAsync(
        () => file.writeAsString(
          jsonEncode(
            AgentSchema.emitAgent(
              Agent(
                id: 'x',
                name: name,
                surface: AgentSurface.chat,
                systemPrompt: 'Plan trips.',
              ),
            ),
          ),
        ),
      );
      return file;
    }

    Finder inDialog(Finder f) =>
        find.descendant(of: find.byType(Dialog), matching: f);

    /// Pumps real time until [done] holds (a dialog's file read and parse).
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    Future<void> dropOn(
      WidgetTester tester,
      List<DropItem> items,
      Offset at,
    ) async {
      final zone = dropZone();
      final plugin = tester.widget<DropTarget>(
        find.descendant(of: zone, matching: find.byType(DropTarget)).first,
      );
      final origin = tester.getTopLeft(zone);
      plugin.onDragDone!(
        DropDoneDetails(
          files: items,
          localPosition: at - origin,
          globalPosition: at,
        ),
      );
      final receiving = tester.state<FileDropTargetState>(zone).receiving;
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.byType(Dialog).evaluate().isNotEmpty) break;
      }
      if (receiving != null && find.byType(Dialog).evaluate().isEmpty) {
        await tester.runAsync(() => receiving);
      }
      await tester.pump();
    }

    for (final (name, page) in const [
      ('Agents', AgentsScreen()),
      ('Skills', SkillsScreen()),
    ]) {
      testWidgets(
        '$name: the page below the search row takes a drop, with its hint '
        'while dragging, and imports it as Import does',
        (tester) async {
          window(tester, const Size(1280, 800));
          await seed(tester);
          final dir = Directory.systemTemp.createTempSync('r74-drop');
          addTearDown(() => dir.deleteSync(recursive: true));
          final file = await agentFile(tester, dir);
          await host(tester, page);

          final zone = dropZone();
          expect(zone, findsOneWidget);
          final search = tester.getRect(find.byType(AgentsSearchRow));
          final rect = tester.getRect(zone);
          // From the search row's foot to the page's.
          expect(rect.top, closeTo(search.bottom, 0.5));
          expect(rect.bottom, 800);
          expect(rect.width, 1280);

          // The hint while a file is dragged over the page's foot.
          final plugin = tester.widget<DropTarget>(
            find.descendant(of: zone, matching: find.byType(DropTarget)).first,
          );
          final foot = Offset(rect.center.dx, rect.bottom - 40);
          plugin.onDragEntered!(
            DropEventDetails(
              localPosition: foot - rect.topLeft,
              globalPosition: foot,
            ),
          );
          await tester.pump();
          expect(find.text(_en.fileDropImportHint), findsOneWidget);
          plugin.onDragExited!(
            DropEventDetails(
              localPosition: foot - rect.topLeft,
              globalPosition: foot,
            ),
          );
          await tester.pump();
          expect(find.text(_en.fileDropImportHint), findsNothing);

          await dropOn(tester, [DropItemFile(file.path)], foot);
          expect(find.byType(Dialog), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.textContaining('Trip planner'),
            ),
            findsWidgets,
          );
          // The user's own file stays where it is.
          expect(file.existsSync(), isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );
    }

    testWidgets(
      'a dropped folder or a file that is not an agent or skill is refused '
      'as Import refuses it',
      (tester) async {
        window(tester, const Size(1280, 800));
        await seed(tester);
        final dir = Directory.systemTemp.createTempSync('r74-drop');
        addTearDown(() => dir.deleteSync(recursive: true));
        final junk = File('${dir.path}/notes.json');
        await tester.runAsync(() => junk.writeAsString('{"hello": 1}'));
        await host(tester, const AgentsScreen());
        final at = tester.getCenter(dropZone());

        await dropOn(tester, [DropItemDirectory(dir.path, const [])], at);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text(_en.importNotValid), findsOneWidget);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();

        await dropOn(tester, [DropItemFile(junk.path)], at);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text(_en.importNotValid), findsOneWidget);
        expect(junk.existsSync(), isTrue);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'several files dropped together are imported one after another',
      (tester) async {
        window(tester, const Size(1280, 800));
        await seed(tester);
        final dir = Directory.systemTemp.createTempSync('r74-drop');
        addTearDown(() => dir.deleteSync(recursive: true));
        final one = await agentFile(tester, dir, 'Trip one');
        final two = await agentFile(tester, dir, 'Trip two');
        await host(tester, const AgentsScreen());

        await dropOn(tester, [
          DropItemFile(one.path),
          DropItemFile(two.path),
        ], tester.getCenter(dropZone()));
        expect(inDialog(find.textContaining('Trip one')), findsWidgets);
        expect(inDialog(find.textContaining('Trip two')), findsNothing);

        // Import the first: the second's preview follows.
        await tester.tap(
          inDialog(find.widgetWithText(FilledButton, _en.importAction)).first,
        );
        await until(
          tester,
          () => inDialog(find.textContaining('Trip two')).evaluate().isNotEmpty,
        );
        expect(inDialog(find.textContaining('Trip two')), findsWidgets);
        await tester.tap(inDialog(find.text(_en.actionCancel)));
        await until(tester, () => find.byType(Dialog).evaluate().isEmpty);

        await tester.runAsync(
          () => c.read(agentRegistryProvider.notifier).refresh(),
        );
        await tester.pumpAndSettle();
        final names = [
          for (final a in c.read(agentLibraryProvider).agents) a.name,
        ];
        expect(names, contains('Trip one'));
        expect(names, isNot(contains('Trip two')));
        expect(one.existsSync() && two.existsSync(), isTrue);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a folder dropped with a file is refused, and the file still imports',
      (tester) async {
        window(tester, const Size(1280, 800));
        await seed(tester);
        final dir = Directory.systemTemp.createTempSync('r74-drop');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = await agentFile(tester, dir);
        await host(tester, const AgentsScreen());

        await dropOn(tester, [
          DropItemDirectory(dir.path, const []),
          DropItemFile(file.path),
        ], tester.getCenter(dropZone()));
        expect(find.text(_en.importNotValid), findsOneWidget);
        expect(inDialog(find.textContaining('Trip planner')), findsWidgets);
        await tester.tap(inDialog(find.text(_en.actionCancel)));
        await until(tester, () => find.byType(Dialog).evaluate().isEmpty);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a dropped file that can\'t be read is refused, and the files after it '
      'still import',
      (tester) async {
        window(tester, const Size(1280, 800));
        await seed(tester);
        final dir = Directory.systemTemp.createTempSync('r74-drop');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = await agentFile(tester, dir);
        await host(tester, const AgentsScreen());

        // Gone by the time it is read, as a file the user may not read.
        await dropOn(tester, [
          DropItemFile('${dir.path}/Unreadable.bs'),
          DropItemFile(file.path),
        ], tester.getCenter(dropZone()));
        await until(
          tester,
          () => inDialog(
            find.textContaining('Trip planner'),
          ).evaluate().isNotEmpty,
        );
        expect(find.text(_en.importNotValid), findsOneWidget);
        expect(inDialog(find.textContaining('Trip planner')), findsWidgets);
        await tester.tap(inDialog(find.text(_en.actionCancel)));
        await until(tester, () => find.byType(Dialog).evaluate().isEmpty);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('phones take no drops: the page is as before', (tester) async {
      window(tester, const Size(390, 844));
      await seed(tester);
      await host(tester, const AgentsScreen());
      // The page draws no drop zone where the platform takes no drops.
      expect(find.byType(DropTarget), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
