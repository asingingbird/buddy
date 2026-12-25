import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/check_issue_text.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/row_menu.dart';
import 'support/tooltip_finder.dart';

/// One letter carrying 100 combining marks: a character too complex to
/// display safely (over 64 UTF-16 units), small enough to draw in a test.
final _giant = 'a${'\u0301' * 100}';

/// The owner's answers for agents and skills after the round-85 page
/// (round 86): AGT-52.4 B, and too-complex characters rejected at every way
/// in (owner, 2026-11-19). Each test fails at the commit before this build
/// (`1d3d727c`).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('too-complex characters: the checks refuse them in every field, '
      'from every source', () {
    const checker = AgentChecker();
    const ctx = CheckContext(skills: {}, agents: {});
    Map<String, Object?> agent({
      String name = 'Tutor',
      String? description,
      String? avatar,
      String instructions = 'Help.',
      String? promptPrefix,
      Map<String, Object?>? inline,
    }) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {
          'name': name,
          'description': ?description,
          'avatar': ?avatar,
        },
        'instructions': instructions,
        'promptPrefix': ?promptPrefix,
        'skills': [
          if (inline != null) {'new': inline},
        ],
      },
    };
    Map<String, Object?> skill(Map<String, Object?> fields) => {
      'format': AgentSchema.skillFormat,
      'name': 'Notes',
      'instructions': 'Keep notes.',
      ...fields,
    };
    final cases = <(String, Map<String, Object?>, String)>[
      ('agent name', agent(name: 'Tutor$_giant'), 'agent.identity.name'),
      (
        'agent description',
        agent(description: 'Helps $_giant'),
        'agent.identity.description',
      ),
      ('agent avatar', agent(avatar: _giant), 'agent.identity.avatar'),
      (
        'agent instructions',
        agent(instructions: 'Help $_giant.'),
        'agent.instructions',
      ),
      (
        'Draw prompt prefix',
        agent(promptPrefix: 'watercolor $_giant'),
        'agent.promptPrefix',
      ),
      (
        'inline skill name',
        agent(inline: {'name': 'Notes$_giant', 'instructions': 'Keep.'}),
        'agent.skills[0].new.name',
      ),
      (
        'inline skill instructions',
        agent(inline: {'name': 'Notes', 'instructions': 'Keep $_giant.'}),
        'agent.skills[0].new.instructions',
      ),
      ('skill name', skill({'name': 'Notes$_giant'}), 'name'),
      (
        'skill description',
        skill({'description': 'Short $_giant'}),
        'description',
      ),
      ('skill avatar', skill({'avatar': _giant}), 'avatar'),
      (
        'skill instructions',
        skill({'instructions': 'Keep $_giant.'}),
        'instructions',
      ),
    ];
    for (final (what, doc, path) in cases) {
      for (final mode in CheckMode.values) {
        test('$what, ${mode.name}', () {
          final errors = checker.check(doc, ctx, mode).errors;
          expect(
            errors.map((e) => (e.path, e.message)),
            contains((path, AgentChecker.tooComplex)),
          );
        });
      }
    }

    // Whitespace past the scanned head doesn't hide one: it is trimmed
    // before the scan, as before the length checks.
    for (final (what, doc, path) in [
      (
        'agent name',
        agent(name: '${' ' * 4000}$_giant'),
        'agent.identity.name',
      ),
      (
        'agent description',
        agent(description: '${' ' * 11000}$_giant'),
        'agent.identity.description',
      ),
      (
        'inline skill name',
        agent(inline: {'name': '${' ' * 5000}$_giant', 'instructions': 'K.'}),
        'agent.skills[0].new.name',
      ),
      (
        'inline skill description',
        agent(
          inline: {
            'name': 'Notes',
            'description': '${' ' * 4300000}$_giant',
            'instructions': 'K.',
          },
        ),
        'agent.skills[0].new.description',
      ),
      ('skill name', skill({'name': '${' ' * 5000}$_giant'}), 'name'),
      (
        'skill description',
        skill({'description': '${' ' * 4300000}$_giant'}),
        'description',
      ),
    ]) {
      test('$what: whitespace before it doesn\'t hide it', () {
        for (final mode in CheckMode.values) {
          expect(
            checker
                .check(doc, ctx, mode)
                .errors
                .map((e) => (e.path, e.message)),
            contains((path, AgentChecker.tooComplex)),
            reason: mode.name,
          );
        }
      });
    }

    test('a name too long for its limit is still called too long', () {
      for (final name in ['T' * 61, '${'T' * 4000}$_giant']) {
        final errors = checker
            .check(agent(name: name), ctx, CheckMode.editor)
            .errors;
        expect(errors.single.message, 'At most 60 characters, please.');
      }
    });

    for (final lang in ['en', 'zh']) {
      test('$lang: said with the field\'s name', () {
        final l10n = lookupAppLocalizations(Locale(lang));
        final issue = checker
            .check(agent(name: 'Tutor$_giant'), ctx, CheckMode.import)
            .errors
            .single;
        expect(
          checkIssueText(l10n, issue),
          lang == 'en'
              ? 'Name: Contains a character too complex to display safely.'
              : '名称：包含过于复杂、无法安全显示的字符。',
        );
      });
    }
  });

  group('too-complex characters: only their reason is added', () {
    for (final lang in ['en', 'zh']) {
      test('$lang: another issue adds nothing to the message', () {
        final l10n = lookupAppLocalizations(Locale(lang));
        const tooLong = CheckIssue(
          'agent.identity.description',
          'At most 160 characters, please.',
        );
        const complex = CheckIssue(
          'agent.identity.name',
          AgentChecker.tooComplex,
        );
        expect(
          withTooComplexReason(l10n, l10n.agentDuplicateFailed, [tooLong]),
          l10n.agentDuplicateFailed,
        );
        expect(
          withTooComplexReason(l10n, l10n.agentDuplicateFailed, [
            complex,
            tooLong,
          ]),
          [
            l10n.agentDuplicateFailed,
            checkIssueText(l10n, complex),
          ].join(l10n.sentenceSeparator),
        );
      });
    }
  });

  group('too-complex characters: the editors refuse them at Save', () {
    for (final lang in ['en', 'zh']) {
      testWidgets('$lang: instructions typed in the agent editor', (
        tester,
      ) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final c = await _library(tester);
        final e = _Editor(tester, c, lang, agent: 'b');
        await e.open();
        await tester.enterText(
          _labelled(l10n.agentSystemPrompt),
          'Ask $_giant one question at a time.',
        );
        await e.save();
        expect(find.byType(AgentEditorScreen), findsOneWidget);
        expect(
          e.notices(),
          contains(
            l10n.agentSaveFailed(
              lang == 'en'
                  ? 'Instructions: Contains a character too complex to '
                        'display safely.'
                  : '指令：包含过于复杂、无法安全显示的字符。',
            ),
          ),
        );
        final saved = await tester.runAsync(
          () => c.read(agentRepoProvider).byId('b'),
        );
        expect(saved!.systemPrompt, 'Ask one question at a time.');
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('$lang: a prompt prefix typed in a Draw agent\'s editor', (
        tester,
      ) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final c = await _library(tester);
        final e = _Editor(tester, c, lang, agent: 'd');
        await e.open();
        await tester.enterText(
          _labelled(l10n.agentPromptPrefix),
          'watercolor $_giant',
        );
        await e.save();
        expect(find.byType(AgentEditorScreen), findsOneWidget);
        expect(
          e.notices().single,
          l10n.agentSaveFailed(
            l10n.agtCheckTooComplex(l10n.agentSectionInstructions),
          ),
        );
        final saved = await tester.runAsync(
          () => c.read(agentRepoProvider).byId('d'),
        );
        expect(saved!.promptPrefix, 'watercolor');
        await tester.pumpWidget(const SizedBox());
      });

      for (final field in ['name', 'instructions']) {
        testWidgets('$lang: the skill editor\'s $field, typed', (tester) async {
          final l10n = lookupAppLocalizations(Locale(lang));
          final c = await _library(tester);
          final e = _Editor(tester, c, lang, skill: 's');
          await e.open();
          if (field == 'name') {
            await tester.enterText(_labelled(l10n.skillName), 'Notes$_giant');
          } else {
            await tester.enterText(
              find.byKey(const ValueKey('skill-markdown-source')),
              'Keep $_giant short.',
            );
          }
          await e.save();
          expect(find.byType(SkillEditorScreen), findsOneWidget);
          expect(
            e.notices().single,
            l10n.agentSaveFailed(
              l10n.agtCheckTooComplex(
                field == 'name'
                    ? l10n.agentName
                    : l10n.agentSectionInstructions,
              ),
            ),
          );
          final saved = await tester.runAsync(
            () => c.read(agentRepoProvider).skillById('s'),
          );
          expect(saved!.name, 'Notes');
          expect(saved.instructions, 'Keep notes short.');
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  });

  group('too-complex characters: other ways in are refused', () {
    for (final lang in ['en', 'zh']) {
      testWidgets('$lang: Duplicate says why it refused', (tester) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final c = await _library(tester);
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const AgentsScreen(),
            locale: Locale(lang),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        await _settle(tester);
        await chooseRowAction(tester, l10n, 'Planner', l10n.actionDuplicate);
        await _settle(tester);
        expect(
          c.read(notificationServiceProvider).map((n) => n.message),
          contains(
            lang == 'en'
                ? 'Could not duplicate this agent. Instructions: Contains a '
                      'character too complex to display safely.'
                : '无法复制此智能体。指令：包含过于复杂、无法安全显示的字符。',
          ),
        );
        await tester.pumpWidget(const SizedBox());
      });

      // Buddy's own revert, which refused the character and said why, went
      // with the owner's UNDO-AI A2 (2026-11-20): Undo asks the helper,
      // whose proposal of that version the check refuses as any other.
      testWidgets('$lang: Undo asks the helper and reverts nothing', (
        tester,
      ) async {
        final w = await _Undo.open(tester, lang);
        await w.undo();
        expect(tester.takeException(), isNull);
        final l10n = lookupAppLocalizations(Locale(lang));
        expect(find.text(l10n.workshopUndoTitle), findsNothing);
        expect(
          find.text(l10n.workshopUndoRequested(l10n.workshopUndoItem('Coach'))),
          findsOneWidget,
        );
        final coach = await tester.runAsync(() => AgentRepo(w.db).byId('a1'));
        expect(coach!.systemPrompt, 'Be kinder.');
        expect(w.notices(), isEmpty);
        await w.close();
      });
    }

    for (final lang in ['en', 'zh']) {
      testWidgets('$lang: a Markdown skill file whose name holds one', (
        tester,
      ) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final c = await _library(tester);
        await _openPreview(
          tester,
          c,
          '---\nname: Notes$_giant\n---\nKeep notes short.\n',
          'notes.md',
          locale: Locale(lang),
        );
        expect(
          find.textContaining(l10n.agtCheckTooComplex(l10n.agentName)),
          findsOneWidget,
        );
        expect(_importButton(tester).onPressed, isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('a version from History, or a duplicate, holding one isn\'t '
        'saved', (tester) async {
      final c = await _library(tester);
      final loader = c.read(agentLoaderProvider);
      // A version saved before the bounds, as History keeps it.
      await tester.runAsync(() async {
        await c
            .read(agentRepoProvider)
            .addRevision(
              AgentRevision(
                id: 'rv1',
                targetType: 'agent',
                targetId: 'b',
                snapshot: jsonEncode(
                  AgentLoader.revisionSnapshot(
                    const Agent(
                      id: 'b',
                      name: 'Coach',
                      surface: AgentSurface.chat,
                    ).copyWith(systemPrompt: 'Ask $_giant.'),
                  ),
                ),
                source: 'manual',
                createdAt: DateTime(2026, 11),
              ),
            );
      });
      final revisions = (await tester.runAsync(
        () => c.read(agentRepoProvider).revisionsFor('agent', 'b'),
      ))!;
      Object? restoreError;
      await tester.runAsync(() async {
        try {
          await loader.restoreRevision(revisions.single);
        } on Object catch (e) {
          restoreError = e;
        }
      });
      expect(restoreError, isA<AgentLoadException>());
      // Planner's saved instructions hold one: its copy isn't saved.
      final planner = c.read(agentLibraryProvider).agent('c')!;
      Object? copyError;
      await tester.runAsync(() async {
        try {
          await c
              .read(agentsProvider.notifier)
              .duplicate(planner, (n) => '$n (copy)');
        } on Object catch (e) {
          copyError = e;
        }
      });
      expect(copyError, isA<AgentLoadException>());
      final agents = (await tester.runAsync(
        () => c.read(agentRepoProvider).all(),
      ))!;
      expect(agents.map((a) => a.name), isNot(contains('Planner (copy)')));
      expect(
        agents.singleWhere((a) => a.id == 'b').systemPrompt,
        'Ask one question at a time.',
      );
    });
  });

  group('AGT-52.4 B: the agent editor\'s notice is centred, as the skill '
      'editor\'s is', () {
    for (final lang in ['en', 'zh']) {
      testWidgets('$lang, 1000 px: the notice and Replace are centred under '
          'the fields in both editors', (tester) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final c = await _library(tester);
        for (final (kind, notice, replace, field) in [
          (
            'agent',
            l10n.agentUnsafeName,
            l10n.agentReplaceName,
            l10n.agentDescription,
          ),
          (
            'skill',
            l10n.skillUnsafeDescription,
            l10n.skillReplaceDescription,
            l10n.skillName,
          ),
        ]) {
          final e = kind == 'agent'
              ? _Editor(tester, c, lang, agent: 'a', width: 1000)
              : _Editor(tester, c, lang, skill: 'u', width: 1000);
          await e.open();
          final box = tester.getRect(_labelled(field));
          final text = tester.getRect(find.text(notice));
          expect(text.center.dx, closeTo(box.center.dx, 0.5), reason: kind);
          expect(text.left, greaterThan(box.left), reason: kind);
          expect(
            tester.getRect(e.button(replace)).center.dx,
            closeTo(box.center.dx, 0.5),
            reason: kind,
          );
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  });
}

/// A library on a real database. Tutor's name and Glossary's description
/// hold such a character and Planner's instructions do, saved past the
/// checks as an older Buddy or a backup restore would have; Coach, Notes
/// and the Draw agent Painter are ordinary.
Future<ProviderContainer> _library(WidgetTester tester) async {
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  await tester.runAsync(() async {
    final repo = c.read(agentRepoProvider);
    await repo.upsertSkill(
      const Skill(id: 's', name: 'Notes', instructions: 'Keep notes short.'),
    );
    await repo.upsertSkill(
      Skill(
        id: 'u',
        name: 'Glossary',
        description: 'Terms $_giant',
        instructions: 'Define each term.',
      ),
    );
    await repo.upsert(
      Agent(
        id: 'a',
        name: 'Tutor$_giant',
        surface: AgentSurface.chat,
        description: 'Helps with homework',
        systemPrompt: 'Explain step by step.',
      ),
    );
    await repo.upsert(
      const Agent(
        id: 'b',
        name: 'Coach',
        surface: AgentSurface.chat,
        description: 'Practice talks',
        systemPrompt: 'Ask one question at a time.',
      ),
    );
    await repo.upsert(
      Agent(
        id: 'c',
        name: 'Planner',
        surface: AgentSurface.chat,
        systemPrompt: 'Plan $_giant the week.',
      ),
    );
    await repo.upsert(
      const Agent(
        id: 'd',
        name: 'Painter',
        surface: AgentSurface.draw,
        promptPrefix: 'watercolor',
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    await c.read(agentRegistryProvider.notifier).refresh();
  });
  return c;
}

/// The agent or skill editor on a saved item of [_library].
class _Editor {
  _Editor(
    this.tester,
    this.c,
    this.lang, {
    this.agent,
    this.skill,
    this.width = 390,
  });

  final WidgetTester tester;
  final ProviderContainer c;
  final String lang;
  final String? agent;
  final String? skill;
  final double width;

  AppLocalizations get l10n => lookupAppLocalizations(Locale(lang));

  Future<void> open() async {
    tester.view.physicalSize = Size(width, width > 500 ? 1400 : 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final lib = c.read(agentLibraryProvider);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => agent != null
                      ? AgentEditorScreen(agent: lib.agent(agent!)!)
                      : SkillEditorScreen(skill: lib.skill(skill!)!),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
        locale: Locale(lang),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.tap(find.text('Open'));
    await _settle(tester);
  }

  Finder button(String label) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );

  Future<void> save() async {
    await tester.tap(button(l10n.actionSave).first);
    await _settle(tester);
  }

  /// The messages shown, as the app's notices.
  List<String> notices() => [
    for (final n in c.read(notificationServiceProvider)) n.message,
  ];
}

/// Opens the import preview of [text] read from a file named [fileName].
Future<void> _openPreview(
  WidgetTester tester,
  ProviderContainer c,
  String text,
  String fileName, {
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
              dropped: XFile.fromData(
                utf8.encode(text),
                name: fileName,
                path: '/dropped/$fileName',
              ),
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
  for (var i = 0; i < 1200 && dialog.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(dialog, findsOneWidget);
  await tester.pumpAndSettle();
}

FilledButton _importButton(WidgetTester tester) => tester.widget<FilledButton>(
  find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(FilledButton),
  ),
);

Finder _labelled(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}

/// Session w1 in the Workshop on agent Coach, whose last round applied
/// "Be kinder." over a version whose instructions hold such a character:
/// Undo can't restore it. The app's language is [lang].
class _Undo {
  _Undo._(this.tester, this.db, this.c, this.lang);

  final WidgetTester tester;
  final AppDatabase db;
  final ProviderContainer c;
  final String lang;

  static Future<_Undo> open(WidgetTester tester, String lang) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await markWorkshopIntroSeen(db);
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await AgentLoader(AgentRepo(db)).saveAgent(
        const Agent(
          id: 'a1',
          name: 'Coach',
          surface: AgentSurface.chat,
          systemPrompt: 'Be kinder.',
        ),
      );
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
          target: '{"type":"agent","id":"a1"}',
        ),
      );
      await sessions.insertMessage(
        const StoredMessage(
          id: 'w1_u1',
          sessionId: 'w1',
          createdAt: 1,
          message: Message(role: Role.user, parts: [TextPart('Kinder')]),
        ),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'w1_a1',
          sessionId: 'w1',
          createdAt: 2,
          message: Message(
            role: Role.assistant,
            modelRef: 'p1/m1',
            parts: [
              const TextPart('Kinder.'),
              ProposalPart(
                id: 'w1_p1',
                summary: 'Kinder',
                state: ProposalState.applied,
                document: const {
                  'format': AgentSchema.agentFormat,
                  'agent': {
                    'id': 'a1',
                    'identity': {'name': 'Coach'},
                    'instructions': 'Be kinder.',
                  },
                },
                applied: AppliedChange(
                  targetType: 'agent',
                  targetId: 'a1',
                  // The version before, saved before the bounds.
                  before: AgentLoader.revisionSnapshot(
                    Agent(
                      id: 'a1',
                      name: 'Coach',
                      surface: AgentSurface.chat,
                      systemPrompt: 'Be $_giant kind.',
                    ),
                  ),
                  at: DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            ],
          ),
        ),
      );
    });
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(Locale(lang)),
        ),
      ],
    );
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w1'),
        locale: Locale(lang),
      ),
    );
    final w = _Undo._(tester, db, c, lang);
    await _settle(tester);
    return w;
  }

  /// Undo of the last round, which applied something: it asks the helper.
  Future<void> undo() async {
    final l10n = lookupAppLocalizations(Locale(lang));
    await tester.tap(findTooltip(l10n.actionUndo));
    await _settle(tester);
  }

  List<String> notices() => [
    for (final n in ProviderScope.containerOf(
      tester.element(find.byType(ChangesPane)),
    ).read(notificationServiceProvider))
      n.message,
  ];

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
    ActivityRegistry.instance.reset();
  }
}

/// No helper turn is asked for here.
/// The helper: answers every turn in a line; titles likewise.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('OK.');
    yield const StreamDone(FinishReason.stop);
  }
}
