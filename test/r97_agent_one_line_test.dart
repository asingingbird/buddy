import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The twenty-third review's answers on the one-line fields of agents and
/// skills (owner, 2026-11-28): AGT-57.1 A, an agent's description is folded
/// to one line wherever it is saved, as a skill's is; AGT-57.2 A, a line
/// break pasted into an agent's Name or Description or a skill's Name is a
/// space, as in a skill's Description; and on iOS the system menu's own
/// Paste in those four fields (owner, 2026-11-29, IOS-ALLOW-PASTE B).
void main() {
  Map<String, Object?> doc(String name, String description) => {
    'format': AgentSchema.agentFormat,
    'agent': {
      'surface': 'chat',
      'identity': {'name': name, 'description': description},
      'instructions': 'Help.',
    },
  };

  group('AGT-57.1 A: an agent description is folded to one line', () {
    late AppDatabase db;
    late AgentRepo repo;
    late AgentLoader loader;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = AgentRepo(db);
      loader = AgentLoader(repo);
    });
    tearDown(() => db.close());

    test('from a Workshop proposal (LF)', () async {
      final saved = await loader.applyAgentDocument(
        doc('From the Workshop', 'Helps with\nIELTS speaking'),
        source: RevisionSource.ai,
        mode: CheckMode.workshop,
      );
      expect(saved.description, 'Helps with IELTS speaking');
      expect((await repo.byId(saved.id))!.description, saved.description);
    });

    test('from an import (CRLF and a run of spaces)', () async {
      final saved = await loader.applyAgentDocument(
        doc('From a file', '  Helps with\r\n   IELTS\tspeaking  '),
        source: RevisionSource.import,
        mode: CheckMode.import,
      );
      expect(saved.description, 'Helps with IELTS speaking');
    });

    test('from the editor or any saveAgent caller (CR)', () async {
      final saved = await loader.saveAgent(
        const Agent(
          id: 'ed',
          name: 'From the editor',
          surface: AgentSurface.chat,
          description: 'Helps with\rIELTS speaking',
        ),
      );
      expect(saved.description, 'Helps with IELTS speaking');
      expect((await repo.byId('ed'))!.description, saved.description);
    });

    test('from a restore, through the loader and when the loader refuses '
        'the agent and its row is kept as it is', () async {
      final backup = AgentBackup.parse({
        'agents': [
          {
            'id': 'ok',
            'name': 'Restored',
            'surface': 'chat',
            'description': 'Helps with\nIELTS speaking',
          },
          {
            // A 70-character name: a format rule added later, so the row
            // is written as it is.
            'id': 'old',
            'name': 'N' * 70,
            'surface': 'chat',
            'description': 'Helps with\r\nIELTS speaking',
          },
        ],
      })!;
      await backup.restoreMapped(repo, replace: false);
      expect((await repo.byId('ok'))!.description, 'Helps with IELTS speaking');
      final old = (await repo.byId('old'))!;
      expect(old.name, 'N' * 70, reason: 'kept as it is');
      expect(old.description, 'Helps with IELTS speaking');
    });

    test('the 160 characters are counted folded, as a skill\'s 65,536', () {
      const checker = AgentChecker();
      // 171 characters as written, 102 once folded.
      final spaced = '${'a' * 100}${' ' * 70}b';
      List<CheckIssue> issues(String description) => checker
          .check(
            doc('Spaced', description),
            const CheckContext(skills: {}, agents: {}),
            CheckMode.workshop,
          )
          .errors;
      expect(issues(spaced), isEmpty);
      // Over 160 once folded is still refused.
      expect(issues('${'a' * 100} ${'b' * 60}').map((i) => i.message), [
        'At most 160 characters, please.',
      ]);
    });

    testWidgets('its Agents row is as tall as a one-line one', (tester) async {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        final l = c.read(agentLoaderProvider);
        await l.applyAgentDocument(
          doc('Two lines', 'Helps with\nIELTS'),
          source: RevisionSource.ai,
          mode: CheckMode.workshop,
        );
        await l.applyAgentDocument(
          doc('One line', 'Helps with IELTS'),
          source: RevisionSource.ai,
          mode: CheckMode.workshop,
        );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(c, const AgentsScreen()));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      double row(String name) => tester
          .getSize(
            find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
          )
          .height;
      expect(row('Two lines'), row('One line'));
      await tester.pumpWidget(const SizedBox());
    });

    // AGT-59 line 7: a row saved before the fold (by a pre-release build)
    // still holds its break; it reads as one line wherever it is shown.
    test('an agent or skill an earlier build stored with a break reads as '
        'one line', () async {
      await repo.upsert(
        const Agent(
          id: 'old',
          name: 'Old',
          surface: AgentSurface.chat,
          description: 'Helps with\nIELTS\r\n speaking',
        ),
      );
      await repo.upsertSkill(
        const Skill(id: 'notes', name: 'Notes', description: 'Takes\nnotes'),
      );
      expect(
        (await repo.byId('old'))!.description,
        'Helps with IELTS speaking',
      );
      expect(
        (await repo.all()).single.description,
        'Helps with IELTS speaking',
      );
      expect((await repo.skillById('notes'))!.description, 'Takes notes');
      expect((await repo.allSkills()).single.description, 'Takes notes');
    });

    testWidgets('such a stored agent\'s Agents row is as tall as a one-line '
        'one', (tester) async {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await repo.upsert(
          const Agent(
            id: 'two',
            name: 'Two lines',
            surface: AgentSurface.chat,
            description: 'Helps with\nIELTS',
          ),
        );
        await repo.upsert(
          const Agent(
            id: 'one',
            name: 'One line',
            surface: AgentSurface.chat,
            description: 'Helps with IELTS',
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(c, const AgentsScreen()));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      double row(String name) => tester
          .getSize(
            find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
          )
          .height;
      expect(row('Two lines'), row('One line'));
      await tester.pumpWidget(const SizedBox());
    });
  });

  // AGT-57.2 A: the agent's Name and Description and the skill's Name paste
  // as the skill's Description does (AGT-44.2): a line break is a space.
  group('AGT-57.2 A: a pasted line break becomes a space', () {
    late AppDatabase db;
    late ProviderContainer container;
    var clipboard = '';
    // How often the app read the clipboard's text itself.
    var clipboardReads = 0;
    // The iOS system menus shown: each one's items, as the platform gets
    // them.
    final systemMenus = <List<Map<Object?, Object?>>>[];

    setUp(() async {
      clipboardReads = 0;
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await container.read(agentRegistryProvider.future);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<void> open(WidgetTester tester, Widget screen) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') clipboardReads++;
          return switch (call.method) {
            'Clipboard.getData' => {'text': clipboard},
            'Clipboard.hasStrings' => {'value': clipboard.isNotEmpty},
            'ContextMenu.showSystemContextMenu' => systemMenus.add([
              for (final item in (call.arguments as Map)['items'] as List)
                (item as Map).cast<Object?, Object?>(),
            ]),
            _ => null,
          };
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(container, screen));
      await tester.pumpAndSettle();
    }

    TextEditingController field(WidgetTester tester, int index) => tester
        .widgetList<TextField>(find.byType(TextField))
        .elementAt(index)
        .controller!;

    Future<String> ctrlV(WidgetTester tester, int index, String text) async {
      await tester.tap(find.byType(TextField).at(index));
      await tester.pump();
      clipboard = text;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      return field(tester, index).text;
    }

    Future<String> menuPaste(
      WidgetTester tester,
      int index,
      String text,
    ) async {
      clipboard = text;
      await tester.longPress(find.byType(TextField).at(index));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsNothing, reason: 'the menu closes');
      return field(tester, index).text;
    }

    for (final (lf, label) in const [
      ('\n', 'LF'),
      ('\r\n', 'CR LF'),
      ('\r', 'CR'),
    ]) {
      testWidgets("the agent editor's Name and Description, Ctrl+V of $label", (
        tester,
      ) async {
        await open(tester, const AgentEditorScreen());
        expect(
          await ctrlV(tester, 0, 'IELTS${lf}speaking coach'),
          'IELTS speaking coach',
        );
        expect(
          await ctrlV(tester, 1, 'Helps with${lf}IELTS speaking'),
          'Helps with IELTS speaking',
        );
      });

      testWidgets("the skill editor's Name, Ctrl+V of $label", (tester) async {
        await open(tester, const SkillEditorScreen());
        expect(
          await ctrlV(tester, 0, 'Plain-language${lf}summaries'),
          'Plain-language summaries',
        );
        // Its Description as before (AGT-44.2).
        expect(
          await ctrlV(tester, 1, 'Use for one-line${lf}closers'),
          'Use for one-line closers',
        );
      });
    }

    testWidgets("the text menu's Paste does too, in all three fields", (
      tester,
    ) async {
      await open(tester, const AgentEditorScreen());
      expect(await menuPaste(tester, 0, 'IELTS\r\ncoach'), 'IELTS coach');
      expect(await menuPaste(tester, 1, 'Helps\nwith'), 'Helps with');
      await tester.pumpWidget(const SizedBox());
      await open(tester, const SkillEditorScreen());
      expect(
        await menuPaste(tester, 0, 'Plain\r\nsummaries'),
        'Plain summaries',
      );
    });

    testWidgets("the desktop right-click menu's Paste in the agent's Name", (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await open(tester, const AgentEditorScreen());
        await tester.tap(find.byType(TextField).first);
        await tester.pump();
        clipboard = 'IELTS\r\nspeaking coach';
        await tester.tap(
          find.byType(TextField).first,
          buttons: kSecondaryButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Paste'));
        await tester.pumpAndSettle();
        expect(field(tester, 0).text, 'IELTS speaking coach');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a Windows (CR LF) paste into the Name then saves, with no '
        'hidden character', (tester) async {
      await open(tester, const AgentEditorScreen());
      await ctrlV(tester, 0, 'IELTS\r\nspeaking coach');
      await ctrlV(tester, 1, 'Helps with\r\nIELTS speaking');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final saved = await tester.runAsync(
        () => container.read(agentRepoProvider).all(),
      );
      final agent = saved!.singleWhere((a) => a.name.startsWith('IELTS'));
      expect(agent.name, 'IELTS speaking coach');
      expect(agent.description, 'Helps with IELTS speaking');
    });

    // IOS-ALLOW-PASTE B (owner, 2026-11-29): on iOS the four fields keep the
    // system's own Paste, which iOS never asks about, where an app's own
    // Paste reads the clipboard and can bring iOS's "Allow Paste" question
    // (iOS 16 and later). Two lines pasted there join with nothing between,
    // as the keyboard's clipboard suggestion's do: Flutter's one-line field
    // drops the line break before any code of the app's sees it (device
    // check 799). Android and the computers keep the space (above).
    for (final (screen, index, label) in [
      (const AgentEditorScreen() as Widget, 0, "the agent's Name"),
      (const AgentEditorScreen() as Widget, 1, "the agent's Description"),
      (const SkillEditorScreen() as Widget, 0, "the skill's Name"),
      (const SkillEditorScreen() as Widget, 1, "the skill's Description"),
    ]) {
      testWidgets("the iOS system menu keeps the system's own Paste in "
          '$label', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        tester.platformDispatcher.supportsShowingSystemContextMenu = true;
        addTearDown(
          tester.platformDispatcher.resetSupportsShowingSystemContextMenu,
        );
        systemMenus.clear();
        try {
          await open(tester, screen);
          clipboard = 'First line\nSecond line';
          await tester.longPress(find.byType(TextField).at(index));
          await tester.pumpAndSettle();
          expect(systemMenus, isNotEmpty, reason: 'the system menu shows');
          final items = systemMenus.last;
          expect(
            items.where((i) => i['type'] == 'paste'),
            hasLength(1),
            reason: "the system's own Paste",
          );
          expect(
            items.where((i) => i['type'] == 'custom'),
            isEmpty,
            reason: "no Paste of the app's own",
          );
          expect(clipboardReads, 0, reason: 'the app reads no clipboard');
          // The system's Paste inserts the text natively, as the keyboard's
          // clipboard suggestion does; the one-line field joins the lines.
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'First line\nSecond line',
              selection: TextSelection.collapsed(offset: 22),
            ),
          );
          await tester.pumpAndSettle();
          expect(field(tester, index).text, 'First lineSecond line');
          expect(clipboardReads, 0);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });
}
