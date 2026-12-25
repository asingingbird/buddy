import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/agents/skill_markdown.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Owner, 2026-11-15: a skill's description allows 65,536 characters and is
/// one line. Share → Import gives back the same skill at any length it can
/// have, and a description the Workshop helper writes with a line break is
/// saved as one line, so its own Share file re-imports without a conflict.
void main() {
  Future<ProviderContainer> library() async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
    await ProviderRepo(db).upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    return c;
  }

  for (final (lang, word) in const [('en', 'word '), ('zh', '中文描述')]) {
    testWidgets('a 20,000-character description ($lang) comes back unchanged '
        'through Share and Settings → Skills → Import', (tester) async {
      final description = (word * (20000 ~/ word.length + 1))
          .substring(0, 20000)
          .trim();
      late ProviderContainer source;
      late ProviderContainer target;
      late Directory dir;
      late String shared;
      await tester.runAsync(() async {
        source = await library();
        target = await library();
        final saved = await source
            .read(agentLoaderProvider)
            .saveSkill(
              Skill(
                id: 's',
                name: 'Long',
                description: description,
                instructions: '# Body\n',
              ),
            );
        expect(saved.description, description);
        // What Share writes.
        shared = SkillMarkdown.encode(saved);
        dir = await Directory.systemTemp.createTemp('long-skill');
        await File('${dir.path}/Long.md').writeAsString(shared);
      });
      addTearDown(() => dir.delete(recursive: true));
      await tester.pumpWidget(
        l10nProviderHost(
          target,
          Consumer(
            builder: (context, ref, _) => ElevatedButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                incomingPath: '${dir.path}/Long.md',
              ),
              child: const Text('Import'),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('Import'));
      for (var i = 0; i < 200 && find.byType(Dialog).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final l10n = lookupAppLocalizations(const Locale('en'));
      final action = find.widgetWithText(FilledButton, l10n.importAction);
      expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
      await tester.tap(action);
      for (
        var i = 0;
        i < 200 && find.byType(Dialog).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final skills = (await tester.runAsync(
        () => target.read(agentRepoProvider).allSkills(),
      ))!;
      expect(
        [for (final s in skills) (s.name, s.description, s.instructions)],
        [('Long', description, '# Body\n')],
      );
    });
  }

  group("the Workshop helper's tools save a description as one line", () {
    /// Proposes [document] through `buddy.agents`' document_propose, as the
    /// helper does, and applies it in the Workshop.
    Future<void> proposeAndApply(
      ProviderContainer c,
      Map<String, Object?> document,
    ) async {
      final drafts = <ProposalDraft>[];
      final tools = BuddyAgentsServer(
        library: () => c.read(agentLibraryProvider),
        onPropose: (d) {
          drafts.add(d);
          return d.id;
        },
      );
      final result = await tools.tools
          .singleWhere((t) => t.name == 'document_propose')
          .handler({'document': document, 'summary': 'A skill'});
      expect(result.isError, isFalse, reason: '${result.structured}');
      final d = drafts.single;
      final part = ProposalPart(
        id: d.id,
        document: d.document,
        summary: d.summary,
        baseVersion: d.baseVersion,
        baseSnapshot: d.baseSnapshot,
      );
      c.listen(workshopControllerProvider, (_, _) {});
      final ctl = c.read(workshopControllerProvider.notifier);
      expect(await ctl.apply(part, ctl.sectionsOf(part).toSet()), isTrue);
      await c.read(agentRegistryProvider.notifier).refresh();
    }

    /// The saved skill [name] is one line, and its own Share file imports
    /// with no conflict.
    Future<void> expectOneLine(ProviderContainer c, String name) async {
      final skill = (await c.read(agentRepoProvider).allSkills()).singleWhere(
        (s) => s.name == name,
      );
      expect(skill.description, 'First line, second line and a third.');
      final shared = AgentImportDocument.parse(
        SkillMarkdown.encode(skill),
        fileName: '$name.md',
      );
      expect(
        importConflicts(shared.document, c.read(agentLibraryProvider)),
        isEmpty,
      );
    }

    const multi = 'First line,\nsecond line\n\n  and a third.';

    test('a skill document (buddy.skill/2)', () async {
      final c = await library();
      await proposeAndApply(c, {
        'format': AgentSchema.skillFormat,
        'name': 'Two lines',
        'description': multi,
        'instructions': 'Body',
      });
      await expectOneLine(c, 'Two lines');
    });

    test("an agent document's new skill", () async {
      final c = await library();
      await proposeAndApply(c, {
        'format': AgentSchema.agentFormat,
        'agent': {
          'surface': 'chat',
          'identity': {'name': 'Writer'},
          'instructions': 'Write.',
          'skills': [
            {
              'new': {
                'name': 'Inline',
                'description': multi,
                'instructions': 'Body',
              },
            },
          ],
        },
      });
      await expectOneLine(c, 'Inline');
    });
  });

  // A skill saved before descriptions were one line (an imported `|` block
  // kept its line break) still matches its own Share file and backup.
  group('a description saved with a line break before this build', () {
    const legacy = Skill(
      id: 'old',
      name: 'Old',
      description: 'Rewrite AI-sounding text.\nUse when editing prose.\n',
      instructions: 'Body',
    );

    test('its own Share file re-imports with no conflict', () async {
      final c = await library();
      await c.read(agentRepoProvider).upsertSkill(legacy);
      await c.read(agentRegistryProvider.notifier).refresh();
      final shared = AgentImportDocument.parse(
        SkillMarkdown.encode(legacy),
        fileName: 'Old.md',
      );
      expect(
        importConflicts(shared.document, c.read(agentLibraryProvider)),
        isEmpty,
      );
    });

    test('a merge restore of its backup asks nothing', () {
      final backup = AgentBackup.parse({
        'skills': [
          {
            'format': AgentSchema.skillFormat,
            'id': 'old',
            'name': legacy.name,
            'description': legacy.description,
            'instructions': legacy.instructions,
          },
        ],
      })!;
      expect(backup.conflictsWith([legacy]), isEmpty);
      // A changed description still asks.
      expect(
        backup.conflictsWith([legacy.copyWith(description: 'Something else')]),
        hasLength(1),
      );
    });
  });

  // A description allows 65,536 characters (owner, 2026-11-15), through the
  // Workshop helper's tools too.
  test('buddy.agents takes a 65,536-character description and refuses '
      '65,537', () async {
    final c = await library();
    final drafts = <ProposalDraft>[];
    final tools = BuddyAgentsServer(
      library: () => c.read(agentLibraryProvider),
      onPropose: (d) {
        drafts.add(d);
        return d.id;
      },
    );
    Future<Map<String, Object?>> call(String name, int length) async {
      final result = await tools.tools
          .singleWhere((t) => t.name == name)
          .handler({
            'document': {
              'format': AgentSchema.skillFormat,
              'name': 'Long $length',
              'description': 'd' * length,
              'instructions': 'Body',
            },
            'summary': 'A long skill',
          });
      return (result.structured! as Map).cast<String, Object?>();
    }

    expect(
      jsonEncode(await call('document_check', 65536)),
      isNot(contains('At most')),
    );
    expect(
      jsonEncode(await call('document_check', 65537)),
      contains('At most 65536 characters'),
    );
    await call('document_propose', 65537);
    expect(drafts, isEmpty);
    await call('document_propose', 65536);
    final d = drafts.single;
    final part = ProposalPart(
      id: d.id,
      document: d.document,
      summary: d.summary,
      baseVersion: d.baseVersion,
      baseSnapshot: d.baseSnapshot,
    );
    c.listen(workshopControllerProvider, (_, _) {});
    final ctl = c.read(workshopControllerProvider.notifier);
    expect(await ctl.apply(part, ctl.sectionsOf(part).toSet()), isTrue);
    final saved = (await c.read(agentRepoProvider).allSkills()).single;
    expect(saved.description.length, 65536);
    // Applying a 65,537-character one (a proposal from before) is refused.
    final over = ProposalPart(
      id: 'over',
      document: {
        'format': AgentSchema.skillFormat,
        'name': 'Over',
        'description': 'd' * 65537,
        'instructions': 'Body',
      },
      summary: 'Too long',
    );
    expect(await ctl.apply(over, ctl.sectionsOf(over).toSet()), isFalse);
    expect(await c.read(agentRepoProvider).allSkills(), hasLength(1));
  });

  test('folding skips text already one line and folds the rest as before', () {
    String regexFold(String t) => t.replaceAll(RegExp(r'\s+'), ' ').trim();
    const spaces = [
      '\t',
      '\n',
      '\v',
      '\f',
      '\r',
      ' ',
      '\u00A0',
      '\u1680',
      '\u2000',
      '\u200A',
      '\u2028',
      '\u2029',
      '\u202F',
      '\u205F',
      '\u3000',
      '\uFEFF',
    ];
    for (final text in [
      '',
      'one',
      'one two',
      'Rewrite AI-sounding text. 中文 👩‍💻',
      ' lead',
      'trail ',
      'two  spaces',
      for (final s in spaces) 'a${s}b',
      for (final s in spaces) '${s}a',
      '\u0085 next line',
    ]) {
      expect(Skill.foldDescription(text), regexFold(text), reason: text);
    }
    // One line already: the same string back, not a copy.
    final folded = 'word ' * 1000;
    final once = Skill.foldDescription(folded.trim());
    expect(identical(Skill.foldDescription(once), once), isTrue);
  });
}
