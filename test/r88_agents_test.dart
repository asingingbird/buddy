import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's requests of 2026-11-20, in chat: the agent editor's History
/// and Test (was Test this agent) above the instructions, as the skill
/// editor's History, Import and Preview; and the skill editor's Import with
/// no ellipsis.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    // The app's fonts, so the rows wrap as they do for a user.
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  /// Unmounts the page, then closes the database it was reading.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
  }

  void window(WidgetTester tester, Size size, {double textScale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (textScale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
  }

  /// Pumps [home], letting its database reads finish in real time between
  /// frames.
  Future<void> host(WidgetTester tester, Widget home, Locale locale) async {
    await tester.pumpWidget(l10nProviderHost(c, home, locale: locale));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  Future<(Agent, Agent, Skill)> seed(WidgetTester tester) async {
    late (Agent, Agent, Skill) saved;
    await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      saved = (
        await loader.saveAgent(
          const Agent(
            id: 'chat',
            name: 'Travel planner',
            surface: AgentSurface.chat,
            systemPrompt: 'Plan trips step by step.',
          ),
        ),
        await loader.saveAgent(
          const Agent(id: 'draw', name: 'Painter', surface: AgentSurface.draw),
        ),
        await loader.saveSkill(
          const Skill(id: 's', name: 'Tone', instructions: 'Be kind.'),
        ),
      );
    });
    return saved;
  }

  // The words are written out, so a test can't pass through the keys.
  const words = {
    'en': (
      test: 'Test',
      history: 'History',
      instructions: 'INSTRUCTIONS',
      prefix: 'PROMPT PREFIX',
      import: 'Import',
    ),
    'zh': (
      test: '测试',
      history: '历史版本',
      instructions: '指令',
      prefix: '提示词前缀',
      import: '导入',
    ),
  };

  group('the agent editor: History and Test above the instructions', () {
    for (final (lang, size, scale) in [
      ('en', const Size(1280, 900), 1.0),
      ('zh', const Size(1280, 900), 1.0),
      ('en', const Size(390, 844), 1.0),
      ('zh', const Size(390, 844), 1.0),
      ('zh', const Size(320, 700), 2.0),
    ]) {
      final w = words[lang]!;
      testWidgets('$lang at ${size.width.round()} px, text ×$scale', (
        tester,
      ) async {
        window(tester, size, textScale: scale);
        final (agent, _, skill) = await seed(tester);
        await host(tester, AgentEditorScreen(agent: agent), Locale(lang));
        expect(tester.takeException(), isNull);
        expect(find.text('Test this agent'), findsNothing);
        expect(find.text('测试此智能体'), findsNothing);
        final test = find.widgetWithText(TextButton, w.test);
        final history = find.widgetWithText(TextButton, w.history);
        expect(test, findsOneWidget);
        expect(history, findsOneWidget);
        final label = tester.getRect(find.text(w.instructions));
        final field = tester.getRect(find.byType(TextField).at(2));
        expect(
          find.descendant(
            of: find.byType(TextField).at(2),
            matching: find.text('Plan trips step by step.'),
          ),
          findsOneWidget,
        );
        for (final button in [history, test]) {
          final rect = tester.getRect(button);
          // Under the label's top and above the instructions' box: in the
          // label's row, or in the lines it wraps to.
          expect(rect.top, greaterThanOrEqualTo(label.top - 24));
          expect(rect.bottom, lessThanOrEqualTo(field.top));
        }
        // History, then Test.
        expect(
          tester.getRect(history).right,
          lessThanOrEqualTo(tester.getRect(test).left),
        );
        if (size.width > 1000) {
          // One line: on the label's line, Test ending at the field's end.
          for (final button in [history, test]) {
            expect(
              tester.getRect(button).center.dy,
              closeTo(label.center.dy, 0.5),
            );
          }
          expect(tester.getRect(test).right, closeTo(field.right, 0.5));
        }
        // In the skill editor's style.
        final style = tester.widget<TextButton>(test).style;
        expect(tester.widget<TextButton>(history).style, style);
        final size0 = tester.getSize(test);
        await host(tester, SkillEditorScreen(skill: skill), Locale(lang));
        final import = find.widgetWithText(TextButton, w.import);
        expect(import, findsOneWidget);
        expect(tester.widget<TextButton>(import).style, style);
        expect(tester.getSize(import).height, size0.height);
        await finish(tester);
      });
    }

    testWidgets('a new agent has Test there, no History', (tester) async {
      window(tester, const Size(1280, 900));
      await seed(tester);
      await host(tester, const AgentEditorScreen(), const Locale('en'));
      final test = find.widgetWithText(TextButton, 'Test');
      expect(test, findsOneWidget);
      expect(find.widgetWithText(TextButton, 'History'), findsNothing);
      final label = tester.getRect(find.text('INSTRUCTIONS'));
      expect(tester.getRect(test).center.dy, closeTo(label.center.dy, 0.5));
      await finish(tester);
    });

    testWidgets("a Draw agent's are above its prompt prefix", (tester) async {
      window(tester, const Size(1280, 900));
      final (_, draw, _) = await seed(tester);
      await host(tester, AgentEditorScreen(agent: draw), const Locale('en'));
      final label = tester.getRect(find.text('PROMPT PREFIX'));
      final field = tester.getRect(find.byType(TextField).at(2));
      for (final text in ['History', 'Test']) {
        final rect = tester.getRect(find.widgetWithText(TextButton, text));
        expect(rect.center.dy, closeTo(label.center.dy, 0.5));
        expect(rect.bottom, lessThanOrEqualTo(field.top));
      }
      await finish(tester);
    });

    testWidgets('nothing is left at the foot, under the size box', (
      tester,
    ) async {
      window(tester, const Size(1280, 3000));
      final (agent, _, _) = await seed(tester);
      await host(tester, AgentEditorScreen(agent: agent), const Locale('en'));
      final size = tester.getRect(find.textContaining('Sent with every'));
      for (final button in find.byType(TextButton).evaluate()) {
        final rect = tester.getRect(find.byWidget(button.widget));
        expect(rect.top, lessThan(size.top));
      }
      await finish(tester);
    });
  });

  group("the skill editor's Import has no ellipsis", () {
    for (final lang in ['en', 'zh']) {
      testWidgets(lang, (tester) async {
        window(tester, const Size(1280, 900));
        final (_, _, skill) = await seed(tester);
        await host(tester, SkillEditorScreen(skill: skill), Locale(lang));
        expect(
          find.widgetWithText(TextButton, words[lang]!.import),
          findsOneWidget,
        );
        expect(find.text('Import…'), findsNothing);
        expect(find.text('导入…'), findsNothing);
        await finish(tester);
      });
    }
  });
}
