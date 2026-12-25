import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-49.1 A (owner, 2026-11-18): an import preview draws at most the first
/// 100 skills and 100 problems, each under a line with the exact number not
/// shown; the import still takes every skill and asks every conflict.
void main() {
  ProviderContainer container() {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    return c;
  }

  String agentFile(List<Map<String, Object?>> skills) => jsonEncode({
    'format': 'buddy.agent/2',
    'agent': {
      'identity': {'name': 'Study helper'},
      'instructions': 'Help me study.',
      'skills': skills,
    },
  });

  List<Map<String, Object?>> inlineSkills(int count) => [
    for (var i = 0; i < count; i++)
      {
        'new': {'name': 'Skill $i', 'instructions': 'Use clear words $i.'},
      },
  ];

  Future<void> openPreview(
    WidgetTester tester,
    ProviderContainer c,
    String text, {
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                dropped: XFile.fromData(utf8.encode(text), name: 'large.bs'),
              ),
              child: const Text('open'),
            ),
          ),
        ),
        locale: locale,
      ),
    );
    await tester.tap(find.text('open'));
    final dialog = find.byType(AlertDialog);
    // Reading the file and the library need real time under suite load.
    for (var i = 0; i < 1200 && dialog.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(dialog, findsOneWidget);
    await tester.pumpAndSettle();
  }

  Iterable<Text> dialogTexts(WidgetTester tester) => tester.widgetList<Text>(
    find.descendant(of: find.byType(AlertDialog), matching: find.byType(Text)),
  );

  double top(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dy;

  Finder heading(String label) => find.byWidgetPredicate(
    (w) => w is SettingsSectionLabel && w.label == label,
  );

  FilledButton importButton(WidgetTester tester, {String label = 'Import'}) =>
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, label));

  testWidgets('250 inline skills: the first 100 are drawn under the count '
      'of the rest, and Import still adds all 250', (tester) async {
    final c = container();
    await openPreview(tester, c, agentFile(inlineSkills(250)));

    final more = find.text('150 more skills not shown.');
    expect(more, findsOneWidget);
    final names = dialogTexts(
      tester,
    ).where((t) => (t.data ?? '').startsWith('Skill 0, Skill 1,'));
    expect(names, hasLength(1));
    expect(names.single.data, endsWith('Skill 98, Skill 99'));
    // The count sits directly under the heading, above the names.
    expect(top(tester, heading('Skills')), lessThan(top(tester, more)));
    expect(
      top(tester, more),
      lessThan(top(tester, find.text(names.single.data!))),
    );
    final bodies = [
      for (final t in dialogTexts(tester))
        if (RegExp(r'^Skill \d+\n').hasMatch(t.data ?? '')) t.data!,
    ];
    expect(bodies, hasLength(100));
    expect(bodies.first, 'Skill 0\nUse clear words 0.');
    expect(bodies.last, 'Skill 99\nUse clear words 99.');

    expect(importButton(tester).onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    for (
      var i = 0;
      i < 1200 && find.byType(AlertDialog).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(AlertDialog), findsNothing);
    final lib = c.read(agentLibraryProvider);
    expect(lib.agents.single.skillIds, hasLength(250));
    expect(lib.skills.map((s) => s.name).toSet(), {
      for (var i = 0; i < 250; i++) 'Skill $i',
    });
    await tester.pumpWidget(const SizedBox());
  });

  for (final (locale, skillsLine, problemsLine, problemsLabel, importLabel)
      in const [
        (
          Locale('en'),
          '50 more skills not shown.',
          '50 more problems not shown.',
          'Problems',
          'Import',
        ),
        (Locale('zh'), '还有 50 个技能未显示。', '还有 50 个问题未显示。', '问题', '导入'),
      ]) {
    testWidgets('150 problems in ${locale.languageCode}: 100 are drawn under '
        'the count of the rest', (tester) async {
      final c = container();
      await openPreview(
        tester,
        c,
        agentFile([
          for (var i = 0; i < 150; i++) {'ref': 'missing-$i'},
        ]),
        locale: locale,
      );

      expect(find.text(skillsLine), findsOneWidget);
      final more = find.text(problemsLine);
      expect(more, findsOneWidget);
      final problems = heading(problemsLabel);
      expect(top(tester, problems), lessThan(top(tester, more)));
      final error = Theme.of(
        tester.element(find.byType(AlertDialog)),
      ).colorScheme.error;
      final errors = dialogTexts(
        tester,
      ).where((t) => t.style?.color == error).toList();
      expect(errors, hasLength(100));
      expect(
        top(tester, more),
        lessThan(top(tester, find.byWidget(errors.first))),
      );
      expect(importButton(tester, label: importLabel).onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a conflict past the first 100 skills still asks, and blocks '
      'Import until it is answered', (tester) async {
    final c = container();
    await tester.runAsync(() async {
      await c
          .read(agentLoaderProvider)
          .saveSkill(
            const Skill(id: 'mine', name: 'Skill 120', instructions: 'Mine.'),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    await openPreview(tester, c, agentFile(inlineSkills(150)));

    expect(find.text('50 more skills not shown.'), findsOneWidget);
    expect(find.text('"Skill 120" is already in your library'), findsOneWidget);
    expect(importButton(tester).onPressed, isNull);
    await tester.ensureVisible(find.text('Use imported'));
    await tester.tap(find.text('Use imported'));
    await tester.pumpAndSettle();
    expect(importButton(tester).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
