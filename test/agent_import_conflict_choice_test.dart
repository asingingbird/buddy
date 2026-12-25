import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-59 line 8: an import preview's answer to a skill clash, carried
/// through by tapping Import: Keep mine leaves the library skill and writes
/// no revision; Use imported overwrites it and keeps the old one as a
/// revision, for a skill file and for an agent file's inline skill.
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

  Future<void> realWait(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 1200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> importWith(
    WidgetTester tester,
    ProviderContainer c,
    String text,
    String fileName,
    String choice,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await c
          .read(agentLoaderProvider)
          .saveSkill(
            const Skill(
              id: 'mine',
              name: 'Cite sources',
              instructions: 'Mine.',
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                dropped: XFile.fromData(utf8.encode(text), name: fileName),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await realWait(
      tester,
      () => find.byType(AlertDialog).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    expect(
      find.text('"Cite sources" is already in your library'),
      findsOneWidget,
    );
    final import = find.widgetWithText(FilledButton, 'Import');
    expect(tester.widget<FilledButton>(import).onPressed, isNull);
    await tester.ensureVisible(find.text(choice));
    await tester.tap(find.text(choice));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(import).onPressed, isNotNull);
    await tester.tap(import);
    await realWait(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  }

  final skillFile = jsonEncode({
    'format': AgentSchema.skillFormat,
    'name': 'cite sources',
    'instructions': 'Theirs.',
  });
  final agentFile = jsonEncode({
    'format': AgentSchema.agentFormat,
    'agent': {
      'identity': {'name': 'Researcher'},
      'skills': [
        {
          'new': {'name': 'cite sources', 'instructions': 'Theirs.'},
        },
      ],
    },
  });

  for (final (kind, text, name) in [
    ('skill', skillFile, 'cite.bs'),
    ('agent', agentFile, 'researcher.bs'),
  ]) {
    testWidgets('$kind file: Keep mine leaves the library skill as it was', (
      tester,
    ) async {
      final c = container();
      await importWith(tester, c, text, name, 'Keep mine');
      final repo = c.read(agentRepoProvider);
      final skills = (await tester.runAsync(repo.allSkills))!;
      expect(skills.map((s) => (s.id, s.instructions)), [('mine', 'Mine.')]);
      expect(
        (await tester.runAsync(() => repo.revisionsFor('skill', 'mine')))!,
        isEmpty,
      );
      if (kind == 'agent') {
        final agents = (await tester.runAsync(repo.all))!;
        expect(agents.single.skillIds, ['mine']);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$kind file: Use imported overwrites it, keeping a revision', (
      tester,
    ) async {
      final c = container();
      await importWith(tester, c, text, name, 'Use imported');
      final repo = c.read(agentRepoProvider);
      final skills = (await tester.runAsync(repo.allSkills))!;
      expect(skills.map((s) => (s.id, s.instructions)), [('mine', 'Theirs.')]);
      final revs = (await tester.runAsync(
        () => repo.revisionsFor('skill', 'mine'),
      ))!;
      expect(revs.single.snapshot, contains('"Mine."'));
      if (kind == 'agent') {
        final agents = (await tester.runAsync(repo.all))!;
        expect(agents.single.skillIds, ['mine']);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
