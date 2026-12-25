import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The owner's request of 2026-11-16: a Skills row in Draw's AGENTS card,
/// under the agent, as in Chat. Draw's choice is one for the app, as its
/// agent is, follows the Draw agent as a chat's follows its agent, and the
/// skills on are what an image request's instruction carries.

class _Images implements ImageService {
  final requests = <ImageRequest>[];

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    requests.add(req);
    return Stream.fromIterable(const [ImageServiceDone()]);
  }

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

final _en = lookupAppLocalizations(const Locale('en'));

/// A token line's words before its count, to find it whatever the count.
String _lead(String Function(String tokens) line) =>
    line('\u{E000}').split('\u{E000}').first;

const _rubric = Skill(
  id: 'rubric',
  name: 'Rubric',
  description: 'Score the picture',
  instructions: 'Score it.',
);
const _ink = Skill(
  id: 'ink',
  name: 'Ink',
  description: 'Line work',
  instructions: 'Use ink lines.',
);
const _light = Skill(
  id: 'light',
  name: 'Light',
  description: 'Lighting',
  instructions: 'Soft light.',
);

void main() {
  late AppDatabase db;
  late _Images images;
  late ProviderContainer c;

  ProviderContainer containerOn(AppDatabase db) => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      imageServiceProvider.overrideWithValue(images),
      chatControllerProvider.overrideWith(_EmptyChat.new),
    ],
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    images = _Images();
    c = containerOn(db);
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  /// Picks agent [id] as the picker does; the pin and defaults it applies
  /// finish in the background.
  Future<void> pickAgent(WidgetTester tester, String? id) async {
    unawaited(c.read(drawAgentIdProvider.notifier).set(id));
    await tester.pumpAndSettle();
  }

  Future<void> pumpDraw(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openOptions(WidgetTester tester) async {
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
  }

  Finder rowOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(ListTile));

  /// Opens the Skills sheet from the options, sets each skill named in
  /// [set] on or off, and closes the sheet and the options.
  Future<void> setSkills(WidgetTester tester, Map<String, bool> set) async {
    await openOptions(tester);
    await tester.tap(rowOf(_en.chatSkills));
    await tester.pumpAndSettle();
    expect(find.byType(SkillsSheet), findsOneWidget);
    for (final MapEntry(key: name, value: on) in set.entries) {
      final row = rowOf(name);
      final now = tester
          .widget<Switch>(
            find.descendant(of: row, matching: find.byType(Switch)),
          )
          .value;
      if (now != on) await tester.tap(row);
      await tester.pumpAndSettle();
    }
    Navigator.of(tester.element(find.byType(SkillsSheet))).pop();
    await tester.pumpAndSettle();
    // The options dropdown stays open after the sheet; close it.
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
  }

  /// Generates [prompt] and returns the request it sent.
  Future<ImageRequest> generate(
    WidgetTester tester, {
    String prompt = 'a red bicycle',
  }) async {
    final before = images.requests.length;
    await tester.runAsync(() async {
      final draw = c.read(drawControllerProvider.notifier);
      unawaited(draw.setModel('p1/img'));
      draw.setPrompt(prompt);
      await draw.generate();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    // The first drawing's "set a Title model" reminder would cover the
    // options; it is not what these tests look at.
    await tester.pumpAndSettle();
    c.read(notificationServiceProvider.notifier).hideToast();
    await tester.pumpAndSettle();
    expect(images.requests.length, before + 1);
    return images.requests.last;
  }

  // Shown with nothing in the library too, so the user finds skills (owner,
  // 2026-11-16); it read the old rule, hidden until the library had one.
  testWidgets('the Skills row and cell show while the library is empty: 0, '
      'Off', (tester) async {
    await pumpDraw(tester);
    final cells = tester
        .widget<CapabilityBar>(find.byType(CapabilityBar))
        .cells;
    expect(cells.map((cell) => cell.icon).take(2), [
      AppIcons.agent,
      AppIcons.skill,
    ]);
    expect((cells[1].status as CapText).value, '0');
    await openOptions(tester);
    expect(rowOf(_en.agentNone), findsOneWidget);
    expect(
      find.descendant(
        of: rowOf(_en.chatSkills),
        matching: find.text(_en.chatSkillsOff),
      ),
      findsOneWidget,
    );
  });

  group('with a library', () {
    /// The library (Rubric, Ink, Light) and two Draw agents: Painter with
    /// Rubric, Sketcher with Light.
    setUp(() async {
      final repo = c.read(agentRepoProvider);
      for (final s in const [_rubric, _ink, _light]) {
        await repo.upsertSkill(s);
      }
      final agents = c.read(agentsProvider.notifier);
      await agents.save(
        const Agent(
          id: 'painter',
          name: 'Painter',
          surface: AgentSurface.draw,
          promptPrefix: 'watercolor style',
          skillIds: ['rubric'],
        ),
      );
      await agents.save(
        const Agent(
          id: 'sketcher',
          name: 'Sketcher',
          surface: AgentSurface.draw,
          promptPrefix: 'pencil sketch',
          skillIds: ['light'],
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    testWidgets('the AGENTS card shows Skills right after the agent, and the '
        'bar its count after the agent cell', (tester) async {
      // Tall enough that the sheet builds its size box with the test font.
      await pumpDraw(tester, size: const Size(1280, 2400));
      await pickAgent(tester, 'painter');

      final cells = tester
          .widget<CapabilityBar>(find.byType(CapabilityBar))
          .cells;
      final icons = [for (final cell in cells) cell.icon];
      expect(icons.indexOf(AppIcons.skill), icons.indexOf(AppIcons.agent) + 1);
      final count = cells[icons.indexOf(AppIcons.skill)].status as CapText;
      expect(count.value, '1');

      await openOptions(tester);
      final agentRow = rowOf('Painter');
      final skillsRow = rowOf(_en.chatSkills);
      expect(skillsRow, findsOneWidget);
      expect(
        find.descendant(
          of: skillsRow,
          matching: find.text(_en.chatSkillsOn(1)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: skillsRow, matching: find.byType(FromAgentMark)),
        findsOneWidget,
        reason: 'the agent brought a skill',
      );
      // In the agent's card, right under it.
      final card = find.ancestor(
        of: agentRow,
        matching: find.byType(SettingsCard),
      );
      expect(find.descendant(of: card, matching: skillsRow), findsOneWidget);
      expect(
        tester.getRect(skillsRow).top,
        greaterThanOrEqualTo(tester.getRect(agentRow).bottom),
      );

      // The sheet: Draw's hint, the agent's skill first, marked, then the
      // others.
      await tester.tap(skillsRow);
      await tester.pumpAndSettle();
      final sheet = find.byType(SkillsSheet);
      expect(sheet, findsOneWidget);
      expect(
        find.descendant(of: sheet, matching: find.text(_en.drawSkillsHint)),
        findsOneWidget,
      );
      // The size box speaks of image prompts, not messages.
      expect(
        find.descendant(
          of: sheet,
          matching: find.textContaining(_lead(_en.drawSkillsSizeEveryPrompt)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: sheet,
          matching: find.textContaining(_lead(_en.chatSkillsSizeEveryMessage)),
        ),
        findsNothing,
      );
      expect(
        tester.getRect(rowOf('Rubric')).top,
        lessThan(tester.getRect(rowOf('Ink')).top),
      );
      expect(
        find.descendant(
          of: rowOf('Rubric'),
          matching: find.byType(FromAgentMark),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rowOf('Ink'), matching: find.byType(FromAgentMark)),
        findsNothing,
      );
    });

    testWidgets('the sheet keeps Chat\'s size line when no other is given', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showSkillsSheet(
                context,
                SkillsSheetConfig(
                  choice: SkillChoice.none,
                  hint: _en.chatSkillsHint,
                  onChanged: (_, _) {},
                  onReset: () {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(_lead(_en.chatSkillsSizeEveryMessage)),
        findsOneWidget,
      );
      expect(
        find.textContaining(_lead(_en.drawSkillsSizeEveryPrompt)),
        findsNothing,
      );
    });

    testWidgets('a skill turned on or off in the sheet changes the next '
        'image request', (tester) async {
      await pumpDraw(tester);
      await pickAgent(tester, 'painter');

      expect(
        (await generate(tester)).agentInstruction,
        'watercolor style\n\n# Skills\n\n## Rubric\nScore it.',
      );
      await setSkills(tester, {'Rubric': false, 'Ink': true});
      final request = await generate(tester);
      expect(
        request.agentInstruction,
        'watercolor style\n\n# Skills\n\n## Ink\nUse ink lines.',
      );
      expect(
        request.effectivePrompt,
        'watercolor style\n\n# Skills\n\n## Ink\nUse ink lines.\n\n'
        'a red bicycle',
      );
    });

    testWidgets('picking an agent turns its skills on; switching agents '
        'turns them off and keeps the user\'s', (tester) async {
      await pumpDraw(tester);
      await setSkills(tester, {'Ink': true});

      await pickAgent(tester, 'painter');
      expect(
        (await generate(tester)).agentInstruction,
        'watercolor style\n\n# Skills\n\n## Rubric\nScore it.\n\n'
        '## Ink\nUse ink lines.',
        reason: "the agent's skill first, then the user's",
      );

      await pickAgent(tester, 'sketcher');
      expect(
        (await generate(tester)).agentInstruction,
        'pencil sketch\n\n# Skills\n\n## Light\nSoft light.\n\n'
        '## Ink\nUse ink lines.',
      );

      // Reset to agent puts back the agent's skill the user turned off.
      await setSkills(tester, {'Light': false});
      expect(
        (await generate(tester)).agentInstruction,
        'pencil sketch\n\n# Skills\n\n## Ink\nUse ink lines.',
      );
      await openOptions(tester);
      await tester.tap(rowOf(_en.chatSkills));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(_en.agentResetToAgent));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(SkillsSheet))).pop();
      await tester.pumpAndSettle();
      expect(
        (await generate(tester)).agentInstruction,
        'pencil sketch\n\n# Skills\n\n## Light\nSoft light.\n\n'
        '## Ink\nUse ink lines.',
      );

      await pickAgent(tester, null);
      expect(
        (await generate(tester)).agentInstruction,
        '# Skills\n\n## Ink\nUse ink lines.',
      );
    });

    testWidgets('a deleted agent\'s skills turn off and the user\'s stay', (
      tester,
    ) async {
      await pumpDraw(tester);
      await pickAgent(tester, 'painter');
      await setSkills(tester, {'Ink': true});

      await tester.runAsync(() async {
        await c.read(agentsProvider.notifier).delete('painter');
        c
            .read(notificationServiceProvider.notifier)
            .pendingToast!
            .complete(ToastDismissReason.dismissed);
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
      expect(c.read(drawAgentIdProvider), isNull);
      expect(
        (await generate(tester)).agentInstruction,
        '# Skills\n\n## Ink\nUse ink lines.',
      );
    });

    testWidgets('an agent that gains a skill turns it on', (tester) async {
      await pumpDraw(tester);
      await pickAgent(tester, 'painter');
      await tester.runAsync(() async {
        final painter = await c.read(agentRepoProvider).byId('painter');
        await c
            .read(agentsProvider.notifier)
            .save(painter!.copyWith(skillIds: ['rubric', 'light']));
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
      expect(
        (await generate(tester)).agentInstruction,
        'watercolor style\n\n# Skills\n\n## Rubric\nScore it.\n\n'
        '## Light\nSoft light.',
      );
    });

    testWidgets('with no agent, a skill the user turned on still prefixes '
        'the prompt', (tester) async {
      await pumpDraw(tester);
      await setSkills(tester, {'Ink': true});

      expect(
        (await generate(tester)).effectivePrompt,
        '# Skills\n\n## Ink\nUse ink lines.\n\na red bicycle',
      );
    });

    testWidgets('the choice survives a restart', (tester) async {
      await pumpDraw(tester);
      await pickAgent(tester, 'painter');
      await setSkills(tester, {'Rubric': false, 'Ink': true});

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        c.dispose();
      });
      // A fresh container on the same database, as at the next launch.
      c = containerOn(db);
      await pumpDraw(tester);
      expect(c.read(drawAgentIdProvider), 'painter');
      expect(
        (await generate(tester)).agentInstruction,
        'watercolor style\n\n# Skills\n\n## Ink\nUse ink lines.',
        reason: "the agent's skill stays off, the user's stays on",
      );
    });
  });
}
