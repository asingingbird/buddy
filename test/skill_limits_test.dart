import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Owner, 2026-11-15: a skill's description allows 65,536 characters and an
/// imported one is folded to one line; a skill's name allows 64 characters
/// (the skill standard's). An agent keeps 60 and 160.

/// The front matter of https://github.com/blader/humanizer's SKILL.md, as
/// published, with the start of its body.
const humanizer = '''
---
name: humanizer
description: |
  Rewrite AI-sounding text so it reads like the writer without changing what it says.
  Use when editing or reviewing prose for AI tells: not-X-but-Y contrasts, one-line
  closers, staged openers, forced triads, dashes everywhere, inflated claims, sales
  language, stock AI words, bold labels, or filler.
license: MIT
metadata:
  version: "4.0.0"
---

# Humanizer: remove AI writing patterns

Rewrite AI-sounding text so it reads like the writer, not a chatbot. Keep what it says.
''';

const humanizerDescription =
    'Rewrite AI-sounding text so it reads like the writer without changing '
    'what it says. Use when editing or reviewing prose for AI tells: '
    'not-X-but-Y contrasts, one-line closers, staged openers, forced triads, '
    'dashes everywhere, inflated claims, sales language, stock AI words, bold '
    'labels, or filler.';

const humanizerBody =
    '# Humanizer: remove AI writing patterns\n\n'
    'Rewrite AI-sounding text so it reads like the writer, not a chatbot. '
    'Keep what it says.\n';

const _ctx = CheckContext(agents: {}, skills: {});

List<String> _errors(Map<String, Object?> doc) => [
  for (final e
      in const AgentChecker().check(doc, _ctx, CheckMode.import).errors)
    '${e.path}: ${e.message}',
];

Map<String, Object?> _agent({
  String name = 'Editor',
  String description = 'Edits prose.',
  required Map<String, Object?> skill,
}) => {
  'format': AgentSchema.agentFormat,
  'agent': {
    'identity': {'name': name, 'description': description},
    'instructions': 'Edit.',
    'skills': [
      {'new': skill},
    ],
  },
};

void main() {
  test('the humanizer SKILL.md imports as one skill, its description one '
      'line', () {
    expect(humanizerDescription.length, 297);
    final imported = AgentImportDocument.parse(humanizer, fileName: 'SKILL.md');
    final skill = AgentSchema.parseSkill(imported.document).toSkill(id: '');
    expect(skill.name, 'humanizer');
    expect(skill.description, humanizerDescription);
    expect(skill.instructions, humanizerBody);
    expect(imported.unknownKeys, ['license', 'metadata']);
    expect(_errors(imported.document), isEmpty);
  });

  test('a description folds runs of whitespace and trims; a plain one is '
      'kept', () {
    String descriptionOf(String yaml) => AgentSchema.parseSkill(
      AgentImportDocument.parse(
        '---\nname: A\n$yaml\n---\nBody',
        fileName: 'a.md',
      ).document,
    ).toSkill(id: '').description;
    expect(
      descriptionOf('description: "  one\\n\\ttwo   three \\r\\n"'),
      'one two three',
    );
    expect(descriptionOf('description: >\n  folded\n  text\n'), 'folded text');
    expect(descriptionOf('description: Plain words'), 'Plain words');
  });

  test("a skill's description allows 65,536 characters; its name 64", () {
    final long = List.filled(400, 'word').join(' ');
    expect(long.length, greaterThanOrEqualTo(1999));
    Map<String, Object?> skill(String name, [String description = '']) => {
      'format': AgentSchema.skillFormat,
      'name': name,
      'description': description,
      'instructions': 'Body',
    };
    expect(_errors(skill('Long', '${long}x')), isEmpty);
    expect(_errors(skill('Max', 'd' * 65536)), isEmpty);
    expect(_errors(skill('Over', 'd' * 65537)), [
      'description: At most 65536 characters, please.',
    ]);
    // Counted in characters as saved: one line, combined emoji as one.
    expect(_errors(skill('Emoji', '👩‍💻' * 65536)), isEmpty);
    expect(
      _errors(skill('Folded', '${'d' * 32768}\n\n\n${'d' * 32767}')),
      isEmpty,
    );
    expect(_errors(skill('n' * 64)), isEmpty);
    expect(_errors(skill('n' * 65)), ['name: At most 64 characters, please.']);
    // A 64-character front-matter name imports as written.
    final named = AgentImportDocument.parse(
      '---\nname: ${'n' * 64}\n---\nBody',
      fileName: 'short.md',
    );
    expect(AgentSchema.parseSkill(named.document).nameText, 'n' * 64);
    expect(_errors(named.document), isEmpty);
  });

  test('an agent keeps a 60-character name and a 160-character description; '
      'its inline skills follow the skill limits', () {
    final inline = <String, Object?>{
      'name': 's' * 64,
      'description': humanizerDescription,
      'instructions': 'Body',
    };
    final file = AgentImportDocument.parse(
      jsonEncode(_agent(skill: inline)),
      fileName: 'editor.bs',
    );
    expect(_errors(file.document), isEmpty);
    expect(
      _errors(_agent(name: 'a' * 60, description: 'd' * 160, skill: inline)),
      isEmpty,
    );
    expect(_errors(_agent(name: 'a' * 61, skill: inline)), [
      'agent.identity.name: At most 60 characters, please.',
    ]);
    expect(_errors(_agent(description: 'd' * 161, skill: inline)), [
      'agent.identity.description: At most 160 characters, please.',
    ]);
    expect(_errors(_agent(skill: {...inline, 'name': 's' * 65})), [
      'agent.skills[0].new.name: At most 64 characters, please.',
    ]);
  });

  test('a .bs and an agent file fold a skill description as a '
      'Markdown file does', () {
    const multi =
        'Rewrite AI-sounding text\n  so it reads\r\nlike the writer. ';
    const folded = 'Rewrite AI-sounding text so it reads like the writer.';
    String skillOf(Map<String, Object?> doc) => AgentSchema.parseSkill(
      AgentImportDocument.parse(jsonEncode(doc), fileName: 'x.bs').document,
    ).toSkill(id: '').description;
    expect(
      skillOf({
        'format': AgentSchema.skillFormat,
        'name': 'A',
        'description': multi,
        'instructions': 'B',
      }),
      folded,
    );
    // An old-format file is upgraded, then folded the same way.
    expect(
      skillOf({
        'format': 'buddy.skill/1',
        'name': 'A',
        'description': multi,
        'instructions': 'B',
      }),
      folded,
    );
    final agent = AgentImportDocument.parse(
      jsonEncode(
        _agent(skill: {'name': 'S', 'description': multi, 'instructions': 'B'}),
      ),
      fileName: 'editor.bs',
    );
    expect(
      AgentSchema.parseAgent(
        agent.document,
      ).skills.single.inline!.toSkill(id: '').description,
      folded,
    );
    expect(_errors(agent.document), isEmpty);
  });

  group('screens', () {
    late AppDatabase db;
    late ProviderContainer container;
    setUp(() async {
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

    Future<List<TextField>> editor(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const SkillEditorScreen()),
      );
      await tester.pumpAndSettle();
      return tester.widgetList<TextField>(find.byType(TextField)).toList();
    }

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    Future<List<({String name, String description})>> library(
      WidgetTester tester,
    ) async => [
      for (final s in (await tester.runAsync(
        () => container.read(agentRepoProvider).allSkills(),
      ))!)
        (name: s.name, description: s.description),
    ];

    testWidgets('pasting the humanizer SKILL.md fills one line and saves', (
      tester,
    ) async {
      await editor(tester);
      final source = find.byKey(const ValueKey('skill-markdown-source'));
      await tester.enterText(source, humanizer);
      await tester.pump();
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(fields[0].controller!.text, 'humanizer');
      expect(fields[1].controller!.text, humanizerDescription);
      expect(tester.widget<TextField>(source).controller!.text, humanizerBody);
      await save(tester);
      expect(await library(tester), [
        (name: 'humanizer', description: humanizerDescription),
      ]);
    });

    testWidgets('a 2,000-character description is typed whole and saves', (
      tester,
    ) async {
      final long = List.filled(400, 'word').join(' ');
      final fields = await editor(tester);
      await tester.enterText(find.byWidget(fields[0]), 'Long');
      await tester.enterText(find.byWidget(fields[1]), long);
      expect(fields[1].controller!.text, long);
      await save(tester);
      expect(await library(tester), [(name: 'Long', description: long)]);
    });

    testWidgets('the Description field takes 65,536 characters, and that '
        'description saves', (tester) async {
      final fields = await editor(tester);
      await tester.enterText(find.byWidget(fields[0]), 'Max');
      await tester.enterText(find.byWidget(fields[1]), 'd' * 65537);
      expect(fields[1].controller!.text, 'd' * 65536);
      await save(tester);
      expect(await library(tester), [(name: 'Max', description: 'd' * 65536)]);
    });

    testWidgets('a pasted 65,537-character description is refused on Save '
        'with the length message', (tester) async {
      await editor(tester);
      await tester.enterText(
        find.byKey(const ValueKey('skill-markdown-source')),
        '---\nname: Over\ndescription: ${'d' * 65537}\n---\n# Body',
      );
      await tester.pump();
      await save(tester);
      expect(await library(tester), isEmpty);
      expect(
        container.read(notificationServiceProvider).last.message,
        contains('Description: At most 65,536 characters.'),
      );
    });

    // AGT-59 line 10: a refused Save gives the button back.
    testWidgets('after a refused Save, the corrected skill saves', (
      tester,
    ) async {
      await editor(tester);
      await tester.enterText(
        find.byKey(const ValueKey('skill-markdown-source')),
        '---\nname: Over\ndescription: ${'d' * 65537}\n---\n# Body',
      );
      await tester.pump();
      await save(tester);
      expect(await library(tester), isEmpty);
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      await tester.enterText(find.byWidget(fields.elementAt(1)), 'Short now.');
      await tester.pump();
      await save(tester);
      expect(await library(tester), [
        (name: 'Over', description: 'Short now.'),
      ]);
    });

    for (final (length, imports) in const [(65536, true), (65537, false)]) {
      testWidgets('Import ${imports ? 'takes' : 'refuses'} a $length-character '
          'description', (tester) async {
        late Directory directory;
        await tester.runAsync(() async {
          directory = await Directory.systemTemp.createTemp('long-skill');
          await container.read(providersControllerProvider.future);
          await File('${directory.path}/Long.md').writeAsString(
            '---\nname: Long\ndescription: ${'d' * length}\n---\nB',
          );
        });
        addTearDown(() => directory.delete(recursive: true));
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => importAgentOrSkill(
                  context,
                  ref,
                  incomingPath: '${directory.path}/Long.md',
                ),
                child: const Text('Import long'),
              ),
            ),
            scaffold: true,
          ),
        );
        await tester.tap(find.text('Import long'));
        for (
          var i = 0;
          i < 200 && find.byType(Dialog).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        final l10n = lookupAppLocalizations(const Locale('en'));
        final action = find.widgetWithText(FilledButton, l10n.importAction);
        if (!imports) {
          expect(tester.widget<FilledButton>(action).onPressed, isNull);
          expect(
            find.text('Description: At most 65,536 characters.'),
            findsOneWidget,
          );
          return;
        }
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
        expect(await library(tester), [
          (name: 'Long', description: 'd' * length),
        ]);
      });
    }

    testWidgets('the name field takes 64 characters, and that name saves', (
      tester,
    ) async {
      final fields = await editor(tester);
      await tester.enterText(find.byWidget(fields[0]), 'n' * 65);
      expect(fields[0].controller!.text, 'n' * 64);
      await save(tester);
      expect(await library(tester), [(name: 'n' * 64, description: '')]);
    });

    testWidgets('Agents → Import takes the humanizer SKILL.md', (tester) async {
      late Directory directory;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp('humanizer');
        await container.read(providersControllerProvider.future);
        await File('${directory.path}/SKILL.md').writeAsString(humanizer);
      });
      addTearDown(() => directory.delete(recursive: true));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Consumer(
            builder: (context, ref, _) => ElevatedButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                incomingPath: '${directory.path}/SKILL.md',
              ),
              child: const Text('Import humanizer'),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('Import humanizer'));
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (find.byType(Dialog).evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final action = find.widgetWithText(FilledButton, l10n.importAction);
      expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
      await tester.tap(action);
      for (
        var i = 0;
        i < 50 && find.byType(Dialog).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(await library(tester), [
        (name: 'humanizer', description: humanizerDescription),
      ]);
    });
  });

  // The count after a description is never cut away (owner, 2026-11-15): a
  // long description is cut to "…" before it, within the row's two lines.
  group('rows keep their count', () {
    setUpAll(() => loadRealFonts(materialIcons: true));
    const agentDescription =
        'Edits drafts for clarity and tone: shorter sentences, plain words, '
        'active verbs and no filler, keeping every fact, quote and number '
        'exactly as given.';

    /// The subtitle of the row titled [title], the text holding [tail]: its
    /// whole text, how many lines that takes at the paragraph's width (it
    /// must be drawn whole), and how many any other text would take there.
    (String, int, int Function(String)) subtitle(
      WidgetTester tester,
      String title,
      Pattern tail,
    ) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.widgetWithText(ListTile, title),
          matching: find.byWidgetPredicate((w) {
            if (w is! RichText || w.text.toPlainText() == title) {
              return false;
            }
            final text = w.text
                .toPlainText()
                .replaceAll('\u2060', '')
                .replaceAll('\u00a0· ', ' · ');
            // A part's spaces are drawn as no-break spaces (AGT-47 line
            // 13).
            return text.contains(tail) ||
                text.replaceAll('\u00a0', ' ').contains(tail);
          }),
        ),
      );
      int linesOf(String text) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: paragraph.text.style),
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
          locale: paragraph.locale,
        )..layout(maxWidth: paragraph.size.width);
        final lines = painter.computeLineMetrics().length;
        painter.dispose();
        return lines;
      }

      final painter = TextPainter(
        text: paragraph.text,
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        locale: paragraph.locale,
      )..layout(maxWidth: paragraph.size.width);
      final lines = painter.computeLineMetrics().length;
      final height = painter.height;
      painter.dispose();
      expect(
        paragraph.size.height,
        closeTo(height, 0.01),
        reason: '$title: drawn whole',
      );
      return (
        paragraph.text.toPlainText().replaceAll('\u2060', ''),
        lines,
        linesOf,
      );
    }

    /// [tail] is drawn whole: after [description] (whole, or cut to "…") in
    /// at most two lines, or alone when no part of [description] fits. When
    /// the whole text fits in two lines it is drawn as it is. With
    /// [leadFirst] (Settings › Agents' rows), a row whose tail would leave its
    /// description no room keeps the description's first words on a line of
    /// their own instead, the tail under them (owner, 2026-11-18, REG-303.30
    /// C); every other row still draws its tail alone there.
    void expectKept(
      (String, int, int Function(String)) drawn,
      String description,
      String tail, {
      bool leadFirst = false,
    }) {
      // A part is drawn with no-break spaces where it fits a line, and
      // with spaces where it is wider (AGT-47 line 13): each part's own
      // no-break spaces compared as spaces, the description and the dots
      // exactly.
      String spaced(String s) {
        for (final part in tail.split(' · ')) {
          s = s.replaceAll(part.replaceAll(' ', '\u00a0'), part);
        }
        return s;
      }

      final (drawnText, lines, linesOf) = drawn;
      final text = spaced(drawnText);
      final protectedTail = tail
          .split(' · ')
          .map(
            (part) => part.characters
                .map((c) => c == ' ' ? '\u00a0' : c)
                .join('\u2060'),
          )
          .join('\u00a0· ');
      tail = tail.replaceAll(' · ', '\u00a0· ');
      final whole = '$description\u00a0· $tail';
      if (linesOf('$description\u00a0· $protectedTail') <= 2) {
        expect(text, whole);
        return;
      }
      if (text == tail) return;
      final stacked = text.indexOf('\n');
      if (leadFirst && stacked >= 0) {
        expect(lines, lessThanOrEqualTo(3), reason: text);
        final first = text.substring(0, stacked);
        final lead = first.endsWith('…\u00a0·')
            ? first.substring(0, first.length - '…\u00a0·'.length)
            : first.substring(0, first.length - '\u00a0·'.length);
        expect(description.startsWith(lead), isTrue, reason: text);
        expect(lead.length, greaterThanOrEqualTo(description.indexOf(' ')));
        // The model beside the count, or on the line above it.
        expect(
          text.substring(stacked + 1).replaceAll('\u00a0·\n', '\u00a0· '),
          tail,
          reason: text,
        );
        return;
      }
      expect(lines, lessThanOrEqualTo(2), reason: text);
      expect(text, endsWith('…\u00a0· $tail'), reason: text);
      final lead = text.substring(0, text.length - '…\u00a0· $tail'.length);
      expect(description.startsWith(lead), isTrue, reason: text);
      // Never a sliver: at least the first word is kept, or the tail alone.
      expect(lead.length, greaterThanOrEqualTo(description.indexOf(' ')));
    }

    for (final width in const [320.0, 390.0]) {
      for (final lang in const ['en', 'zh']) {
        for (final scale in const [1.0, 2.0]) {
          final name = '${width.toInt()} $lang ×$scale';
          late AppDatabase db;
          late ProviderContainer c;
          final l10n = lookupAppLocalizations(Locale(lang));

          Future<void> pump(WidgetTester tester, Widget home) async {
            tester.view.physicalSize = Size(width, 844) * 2;
            tester.view.devicePixelRatio = 2;
            addTearDown(tester.view.reset);
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            db = AppDatabase(NativeDatabase.memory());
            c = ProviderContainer(
              overrides: [appDatabaseProvider.overrideWithValue(db)],
            );
            addTearDown(() async {
              c.dispose();
              await db.close();
            });
            await tester.runAsync(() async {
              await c.read(agentRegistryProvider.future);
              final loader = c.read(agentLoaderProvider);
              // Stored as is, so the before-copy (which refuses a long
              // description) draws the same rows.
              await c
                  .read(agentRepoProvider)
                  .upsertSkill(
                    const Skill(
                      id: 'humanizer',
                      name: 'humanizer',
                      description: humanizerDescription,
                      instructions: humanizerBody,
                    ),
                  );
              await c
                  .read(agentRepoProvider)
                  .upsertSkill(
                    const Skill(
                      id: 'cite',
                      name: 'Cite sources',
                      description: 'Back every claim.',
                      instructions: 'Cite.',
                    ),
                  );
              await loader.saveAgent(
                const Agent(
                  id: 'editor',
                  name: 'Editor',
                  surface: AgentSurface.chat,
                  description: agentDescription,
                  skillIds: ['humanizer'],
                ),
              );
              await c.read(providersControllerProvider.future);
              await c.read(agentRegistryProvider.notifier).refresh();
            });
            await tester.pumpWidget(
              l10nProviderHost(
                c,
                home,
                locale: Locale(lang),
                // A null family is the platform's (Roboto on Android).
                theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
              ),
            );
            await tester.pumpAndSettle();
          }

          testWidgets('Skills sheet $name', (tester) async {
            await pump(
              tester,
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showSkillsSheet(
                      context,
                      SkillsSheetConfig(
                        choice: const SkillChoice(on: {'humanizer'}),
                        hint: '',
                        onChanged: (_, _) {},
                        onReset: () {},
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();
            final tokens = RegExp(
              l10n
                  .chatSkillsTokens('#')
                  .split('#')
                  .map(RegExp.escape)
                  .join(r'[\d,]+'),
            );
            String tokensOf(String text) => tokens.firstMatch(text)![0]!;
            final long = subtitle(tester, 'humanizer', tokens);
            expectKept(long, humanizerDescription, tokensOf(long.$1));
            // A short description's row keeps its whole text while it fits.
            await tester.scrollUntilVisible(
              find.text('Cite sources'),
              100,
              scrollable: find
                  .descendant(
                    of: find.byType(BottomSheet),
                    matching: find.byWidgetPredicate(
                      (w) =>
                          w is Scrollable &&
                          w.axisDirection == AxisDirection.down,
                    ),
                  )
                  .first,
            );
            final short = subtitle(tester, 'Cite sources', tokens);
            expectKept(short, 'Back every claim.', tokensOf(short.$1));
            if (scale == 1) {
              expect(
                short.$1,
                'Back every claim.\u00a0· ${tokensOf(short.$1)}',
              );
            }
          });

          testWidgets('Skills library $name', (tester) async {
            await pump(tester, const SkillsScreen());
            final used = l10n.skillUsedBy(1);
            expectKept(
              subtitle(tester, 'humanizer', used),
              humanizerDescription,
              used,
            );
            final unused = l10n.skillUsedBy(0);
            final short = subtitle(tester, 'Cite sources', unused);
            expectKept(short, 'Back every claim.', unused);
            if (scale == 1) {
              expect(
                short.$1,
                'Back every claim.\u00a0· ${unused.replaceAll(' ', '\u00a0')}',
              );
            }
          });

          testWidgets('Agents list $name', (tester) async {
            expect(agentDescription.length, lessThanOrEqualTo(160));
            await pump(tester, const AgentsScreen());
            final tail = '${l10n.agentModelAny} · ${l10n.agentSkillCount(1)}';
            expectKept(
              subtitle(tester, 'Editor', tail),
              agentDescription,
              tail,
              leadFirst: true,
            );
          });
        }
      }
    }
  });
}
