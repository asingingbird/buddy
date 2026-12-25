import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Round 78: the seventeenth review's agent and skill lines (REG-278,
/// AGT-47 lines 2 to 4).
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  /// A letter under [marks] combining acute accents: one character.
  String heavy(int marks) => 'a${'\u0301' * marks}';

  group('REG-278: a limit counts UTF-16 units too', () {
    const checker = AgentChecker();
    const ctx = CheckContext(agents: {}, skills: {});

    List<String> agentErrors({String name = 'Tutor', String? description}) => [
      for (final e
          in checker
              .check(
                {
                  'format': AgentSchema.agentFormat,
                  'agent': {
                    'identity': {'name': name, 'description': ?description},
                  },
                },
                ctx,
                CheckMode.import,
              )
              .errors)
        '${e.path}: ${e.message}',
    ];

    List<String> skillErrors({String name = 'Drills', String? description}) => [
      for (final e
          in checker
              .check(
                {
                  'format': AgentSchema.skillFormat,
                  'name': name,
                  'description': ?description,
                },
                ctx,
                CheckMode.import,
              )
              .errors)
        '${e.path}: ${e.message}',
    ];

    // Each of its characters too complex to display safely, it is refused
    // as such (owner, 2026-11-19, too-complex characters: reject at every
    // way in; it was refused as too long before).
    test('a 60-character name of megabytes is refused', () {
      final name = List.filled(60, heavy(20000)).join();
      expect(name.length, 1200060);
      expect(agentErrors(name: name), [
        'agent.identity.name: Contains a character too complex to display safely.',
      ]);
      expect(skillErrors(name: List.filled(64, heavy(5000)).join()), [
        'name: Contains a character too complex to display safely.',
      ]);
    });

    test('so is a 160-character agent description of 800,160 units', () {
      final description = List.filled(160, heavy(5000)).join();
      expect(description.length, 800160);
      expect(agentErrors(description: description), [
        'agent.identity.description: Contains a character too complex to display safely.',
      ]);
    });

    test('real names still pass: emoji sequences and accented letters', () {
      // AGT-18's name, and emoji with skin tones (19 units each).
      expect(agentErrors(name: List.filled(20, '👩‍🏫').join()), isEmpty);
      expect(
        agentErrors(name: List.filled(60, '👨🏻‍👩🏻‍👧🏻‍👦🏻').join()),
        isEmpty,
      );
      expect(
        skillErrors(name: List.filled(64, '🏴󠁧󠁢󠁳󠁣󠁴󠁿').join()),
        isEmpty,
      );
      // Long accents still pass when each character fits the safety bound.
      expect(agentErrors(name: heavy(63) * 24), isEmpty);
      expect(agentErrors(name: heavy(150) * 24), [
        'agent.identity.name: Contains a character too complex to display safely.',
      ]);
      expect(
        agentErrors(description: List.filled(160, '👩‍💻').join()),
        isEmpty,
      );
    });

    test("a row's head is bounded by units as well as by characters", () {
      final text = List.filled(1500, heavy(200)).join();
      final head = TailKeptText.shownHead(text);
      expect(head.length, lessThanOrEqualTo(TailKeptText.maxShown * 4));
      expect(head.length % heavy(200).length, 0, reason: 'whole characters');
      expect(head, isNotEmpty);
      // Plain text is cut as before, at 1,000 characters.
      expect(TailKeptText.shownHead('word ' * 400).length, 1000);
    });

    testWidgets('a lead whose first character is too long to lay out draws '
        'the tail alone', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: TailKeptText(lead: heavy(10000), tail: '1 skill'),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          '1 skill'.characters
              .map((c) => c == ' ' ? '\u00a0' : c)
              .join('\u2060'),
        ),
        findsOneWidget,
      );
    });
  });

  group('AGT-47 lines 2 and 3: the library import', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory dir;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      dir = await Directory.systemTemp.createTemp('r78-agents');
    });

    tearDown(() async {
      c.dispose();
      await db.close();
      if (dir.existsSync()) await dir.delete(recursive: true);
    });

    /// Imports the file [name] holding [bytes], as Open with does.
    Future<void> import(
      WidgetTester tester,
      String name,
      List<int> bytes,
    ) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final path = '${dir.path}/$name';
      await tester.runAsync(() async {
        await File(path).writeAsBytes(bytes);
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Consumer(
            builder: (context, ref, _) => ElevatedButton(
              onPressed: () =>
                  importAgentOrSkill(context, ref, incomingPath: path),
              child: const Text('Import'),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('Import'));
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.byType(Dialog).evaluate().isNotEmpty) break;
      }
      await tester.pump();
    }

    for (final (name, bytes) in [
      ('bin.md', utf8.encode('ab\u0000cd')),
      (
        'utf16.md',
        [
          for (final u in 'Hello skill'.codeUnits) ...[u, 0],
        ],
      ),
    ]) {
      testWidgets('line 3: a file with NUL bytes is refused as not text '
          '($name)', (tester) async {
        await import(tester, name, bytes);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text(en.skillImportNotText), findsOneWidget);
        final skills = (await tester.runAsync(
          () => c.read(agentRepoProvider).allSkills(),
        ))!;
        expect(skills, isEmpty);
      });
    }

    testWidgets("line 2: an inline skill's instructions are cut in the "
        "preview as the agent's are, and imported whole", (tester) async {
      final long = ('word ' * 400000).trim();
      await import(
        tester,
        'tutor.bs',
        utf8.encode(
          jsonEncode({
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Tutor'},
              'instructions': 'Teach.',
              'skills': [
                {
                  'new': {'name': 'Big', 'instructions': long},
                },
              ],
            },
          }),
        ),
      );
      expect(find.byType(Dialog), findsOneWidget);
      final texts = [
        for (final t in tester.widgetList<Text>(
          find.descendant(of: find.byType(Dialog), matching: find.byType(Text)),
        ))
          t.data ?? '',
      ];
      final skill = texts.singleWhere((t) => t.startsWith('Big\n'));
      expect(skill.length, 'Big\n'.length + 50000 + 1);
      expect(skill, endsWith('…'));
      await tester.tap(find.widgetWithText(FilledButton, en.importAction));
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.byType(Dialog).evaluate().isEmpty) break;
      }
      final skills = (await tester.runAsync(
        () => c.read(agentRepoProvider).allSkills(),
      ))!;
      expect(skills.single.instructions, long);
    });
  });

  testWidgets('line 2: a diff of every line lists at most 50,000 characters, '
      'then "…"', (tester) async {
    final before = List.generate(2100, (i) => 'old line $i ${'x' * 80}');
    final after = List.generate(2100, (i) => 'new line $i ${'y' * 80}');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DiffView(before: before.join('\n'), after: after.join('\n')),
          ),
        ),
      ),
    );
    final texts = [
      for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? '',
    ];
    final shown = texts.fold<int>(0, (n, t) => n + t.length);
    // The budget, with each row's "+ " or "- " and the last line's overrun.
    expect(shown, lessThan(52000));
    expect(texts.last, '…');
    // A diff it computes is shown as before.
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: DiffView(before: 'Be kind.', after: 'Be kind.\nAsk.'),
        ),
      ),
    );
    expect(find.text('  Be kind.'), findsOneWidget);
    expect(find.text('+ Ask.'), findsOneWidget);
  });

  testWidgets('line 2: so does a computed diff of long lines', (tester) async {
    final before = List.generate(200, (i) => '${'a' * 5000}$i');
    final after = List.generate(200, (i) => '${'b' * 5000}$i');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DiffView(before: before.join('\n'), after: after.join('\n')),
          ),
        ),
      ),
    );
    final texts = [
      for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? '',
    ];
    expect(texts.fold<int>(0, (n, t) => n + t.length), lessThan(60000));
    expect(texts.last, '…');
  });

  group("AGT-47 line 4: an editor opened during a skill's Undo window", () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    testWidgets('saves without the skill once its removal commits', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final agent = (await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(id: 's1', name: 'Drills', instructions: 'Set drills.'),
        );
        final a = await loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            skillIds: ['s1'],
          ),
        );
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
        c.read(agentRegistryProvider.notifier).removeSkill('s1');
        await pumpEventQueue();
        return a;
      }))!;
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      await tester.pumpWidget(
        l10nProviderHost(c, AgentEditorScreen(agent: agent)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, en.agentDescription),
        'Patient',
      );
      await tester.pump();

      // The toast closes: the skill is deleted for good.
      toast.complete(ToastDismissReason.dismissed);
      await tester.runAsync(() async {
        for (var i = 0; i < 50; i++) {
          if ((await c.read(agentRepoProvider).allSkills()).isEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.tap(find.widgetWithText(TextButton, en.actionSave));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final saved = (await tester.runAsync(
        () => c.read(agentRepoProvider).byId('a1'),
      ))!;
      expect(saved.description, 'Patient');
      expect(saved.skillIds, isEmpty);
    });
  });
}
