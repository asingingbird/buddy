import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:buddy/core/text_cut.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_bar_button.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/check_issue_text.dart';
import 'package:buddy/features/agents/mcp_server_picker.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart'
    show AgentLoadException;
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// One letter carrying 100 combining marks: a character too complex to
/// display safely (over 64 UTF-16 units), small enough to draw in a test.
final _giant = 'a${'\u0301' * 100}';

/// The checker's words, which the Workshop's helper reads.
const _nameInvisible =
    'A name cannot contain line breaks, tabs or invisible control characters.';
const _tooComplex = 'Contains a character too complex to display safely.';

/// The owner's words for the agent editor's saved name (AGT-48 A), en | zh.
const _unsafeName = {
  'en':
      'This saved name is too complex to display safely. The original stays '
      'saved until you save a replacement.',
  'zh': '已保存的名称过于复杂，无法安全显示。原名称会保留，直到你保存替换后的名称。',
};
const _replaceName = {'en': 'Replace name', 'zh': '替换名称'};

/// The owner's answers to the nineteenth review's agent cards (round 83):
/// AGT-50 A, AGT-51.1 A, AGT-51.2 A, AGT-51.4 A and AGT-48 A. Each group's
/// tests fail at the commit before this build (main `22098a24`).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  final theme = AppTheme.light(font: const AppFont(family: 'Roboto'));

  group('AGT-50 A: a list of changes stops after 1,000 rows', () {
    Future<List<Widget>> rows(WidgetTester tester, int lines) async {
      await tester.pumpWidget(
        l10nHost(
          SingleChildScrollView(
            child: DiffView(
              before: '',
              after: [for (var i = 1; i <= lines; i++) 'line $i'].join('\n'),
            ),
          ),
          scaffold: true,
          theme: theme,
        ),
      );
      return tester
          .widget<Column>(
            find
                .descendant(
                  of: find.byType(DiffView),
                  matching: find.byType(Column),
                )
                .first,
          )
          .children;
    }

    bool isMore(Widget row) => row is Text && row.data == '…';

    testWidgets('3,000 short lines: 1,000 rows, then "…"', (tester) async {
      final shown = await rows(tester, 3000);
      expect(shown, hasLength(1001));
      expect(shown.take(1000).where(isMore), isEmpty);
      expect(isMore(shown.last), isTrue);
    });

    testWidgets('1,000 lines or fewer are all listed, with no "…"', (
      tester,
    ) async {
      for (final lines in [999, 1000]) {
        final shown = await rows(tester, lines);
        expect(shown, hasLength(lines), reason: '$lines lines');
        expect(shown.where(isMore), isEmpty, reason: '$lines lines');
      }
    });

    testWidgets('the import preview of a skill with 3,000 short lines', (
      tester,
    ) async {
      final c = _container();
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 'notes',
                name: 'Notes',
                instructions: 'Keep notes short.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      await _openPreview(
        tester,
        c,
        [
          '---',
          'name: Notes',
          '---',
          for (var i = 1; i <= 3000; i++) 'line $i',
        ].join('\n'),
        'Notes.md',
      );
      final shown = tester
          .widget<Column>(
            find
                .descendant(
                  of: find.byType(DiffView),
                  matching: find.byType(Column),
                )
                .first,
          )
          .children;
      expect(shown.length, lessThanOrEqualTo(1001));
      expect(isMore(shown.last), isTrue);
    });
  });

  // AGT-54 line 2: one line beside millions passed the product cap, and
  // every line was split and diffed before the rows were cut, on every
  // rebuild of an import preview.
  group('AGT-54 line 2: a diff costs what it shows', () {
    final millions = List.filled(6000000, 'a').join('\n');

    test('one line beside 6,000,000 is listed up to the rows shown, at '
        'once', () {
      // The same rows beside 200,000 lines, also past the caps, measured in
      // this run: what listing them costs on this machine now, loaded or not
      // (IMP-24). Splitting and diffing all 6,000,000 takes about a second.
      final few = Stopwatch()..start();
      lineDiff('mine', List.filled(200000, 'a').join('\n'), limit: 1001);
      few.stop();
      final sw = Stopwatch()..start();
      final lines = lineDiff('mine', millions, limit: 1001);
      sw.stop();
      expect(lines, hasLength(1001));
      expect(
        [for (final l in lines.take(3)) (l.kind, l.text)],
        [
          (DiffKind.removed, 'mine'),
          (DiffKind.added, 'a'),
          (DiffKind.added, 'a'),
        ],
      );
      expect(lines.skip(1).every((l) => l.kind == DiffKind.added), isTrue);
      expect(
        sw.elapsedMilliseconds,
        lessThan(100 + 2 * few.elapsedMilliseconds),
        reason: 'beside 200,000 lines: ${few.elapsedMilliseconds} ms',
      );
    });

    test('within the caps the diff is computed as before', () {
      expect(
        [for (final l in lineDiff('b', 'a\nb\nc')) (l.kind, l.text)],
        [(DiffKind.added, 'a'), (DiffKind.same, 'b'), (DiffKind.added, 'c')],
      );
      // Over the product cap, every line removed, then added, as before.
      final a = [for (var i = 0; i < 2001; i++) 'x$i'].join('\n');
      final b = [for (var i = 0; i < 2000; i++) 'x$i'].join('\n');
      final lines = lineDiff(a, b);
      expect(lines, hasLength(4001));
      expect(lines.take(2001).every((l) => l.kind == DiffKind.removed), isTrue);
      expect(lines.skip(2001).every((l) => l.kind == DiffKind.added), isTrue);
    });

    testWidgets('the view of it shows what it shows beside 3,000 lines', (
      tester,
    ) async {
      Future<List<String?>> rows(String after) async {
        await tester.pumpWidget(
          l10nHost(
            SingleChildScrollView(
              child: DiffView(before: 'mine', after: after),
            ),
            scaffold: true,
            theme: theme,
          ),
        );
        return [
          for (final t in tester.widgetList<Text>(
            find.descendant(
              of: find.byType(DiffView),
              matching: find.byType(Text),
            ),
          ))
            t.data,
        ];
      }

      final shown = await rows(millions);
      expect(shown, hasLength(1001));
      expect(shown.first, '- mine');
      expect(shown.last, '…');
      expect(shown, await rows(List.filled(3000, 'a').join('\n')));
    });

    testWidgets('a rebuild around the view diffs nothing again', (
      tester,
    ) async {
      // A diff that costs a full table and shows a few rows: one line of
      // 2,000 changed.
      final before = [for (var i = 0; i < 2000; i++) 'line $i'].join('\n');
      final after = before.replaceFirst('line 1000\n', 'line one thousand\n');
      final sw = Stopwatch()..start();
      lineDiff(before, after);
      final once = sw.elapsedMicroseconds;
      var tick = 0;
      late StateSetter rebuild;
      await tester.pumpWidget(
        l10nHost(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Column(
                children: [
                  Text('$tick'),
                  DiffView(before: before, after: after),
                ],
              );
            },
          ),
          scaffold: true,
          theme: theme,
        ),
      );
      expect(find.text('+ line one thousand'), findsOneWidget);
      final times = <int>[];
      for (var k = 0; k < 3; k++) {
        rebuild(() => tick++);
        sw.reset();
        await tester.pump();
        times.add(sw.elapsedMicroseconds);
      }
      expect(find.text('3'), findsOneWidget);
      expect(
        times.reduce(max),
        lessThan(once ~/ 3),
        reason: 'one diff took $once µs; the rebuilds took $times µs',
      );
    });
  });

  group('AGT-51.2 A: the servers\' Add from library while the list loads or '
      'fails', () {
    for (final lang in ['en', 'zh']) {
      for (final state in ['loading', 'error', 'empty', 'listed']) {
        testWidgets('$lang, $state', (tester) async {
          final servers = StreamController<List<McpServerConfig>>();
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              mcpServersProvider.overrideWith((ref) => servers.stream),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await servers.close();
            await db.close();
          });
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showMcpServerPicker(context),
                    child: const Text('Open'),
                  ),
                ),
              ),
              locale: Locale(lang),
              theme: theme,
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          final l10n = lookupAppLocalizations(Locale(lang));
          switch (state) {
            case 'error':
              servers.addError(StateError('unavailable'));
            case 'empty':
              servers.add(const []);
            case 'listed':
              servers.add([
                McpServerConfig(
                  id: 'n',
                  title: 'Notes server',
                  url: 'https://notes.invalid/mcp',
                  createdAt: DateTime(2026),
                ),
              ]);
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final spinner = find.byType(CircularProgressIndicator);
          expect(spinner, state == 'loading' ? findsOneWidget : findsNothing);
          if (state == 'loading') {
            // Round, centred in the sheet, as the skill picker's.
            expect(tester.getSize(spinner), const Size(36, 36));
            expect(
              tester.getCenter(spinner).dx,
              closeTo(tester.getCenter(find.byType(BottomSheet)).dx, 0.5),
            );
          }
          expect(
            find.text(l10n.errorGeneral),
            state == 'error' ? findsOneWidget : findsNothing,
          );
          expect(
            find.text(l10n.mcpChatToolsEmpty),
            state == 'empty' ? findsOneWidget : findsNothing,
          );
          expect(
            find.text('Notes server'),
            state == 'listed' ? findsOneWidget : findsNothing,
          );
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  });

  group('AGT-51.4 A: the Skills sheet while the library loads or fails', () {
    for (final lang in ['en', 'zh']) {
      for (final state in ['loading', 'error', 'empty', 'listed']) {
        testWidgets('$lang, $state', (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final library = Completer<AgentLibrary>();
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              agentRegistryProvider.overrideWith(
                () => _Registry(library.future),
              ),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          final l10n = lookupAppLocalizations(Locale(lang));
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showSkillsSheet(
                      context,
                      SkillsSheetConfig(
                        choice: SkillChoice.none,
                        onChanged: (_, _) {},
                        onReset: () {},
                        hint: l10n.chatSkillsHint,
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
              locale: Locale(lang),
              theme: theme,
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          switch (state) {
            case 'error':
              library.completeError(StateError('unavailable'));
            case 'empty':
              library.complete(const AgentLibrary());
            case 'listed':
              library.complete(
                const AgentLibrary(
                  skills: [
                    Skill(id: 's', name: 'Tone', instructions: 'Be kind.'),
                  ],
                ),
              );
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final spinner = find.byType(CircularProgressIndicator);
          expect(spinner, state == 'loading' ? findsOneWidget : findsNothing);
          expect(
            find.text(l10n.errorGeneral),
            state == 'error' ? findsOneWidget : findsNothing,
          );
          // The empty library's invitation only for a library read empty.
          expect(
            find.textContaining(l10n.chatSkillsEmpty.substring(0, 8)),
            state == 'empty' ? findsOneWidget : findsNothing,
          );
          expect(
            find.text('Tone'),
            state == 'listed' ? findsOneWidget : findsNothing,
          );
          if (state == 'loading' || state == 'error') {
            // Under the sheet's explanation, centred in the sheet.
            final hint = tester.getRect(find.text(l10n.chatSkillsHint));
            final shown = state == 'loading'
                ? spinner
                : find.text(l10n.errorGeneral);
            expect(tester.getRect(shown).top, greaterThan(hint.bottom));
            expect(
              tester.getCenter(shown).dx,
              closeTo(tester.getCenter(find.byType(BottomSheet)).dx, 0.5),
            );
          }
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  });

  group('AGT-51.1 A: names refuse the marks that change text direction', () {
    const checker = AgentChecker();
    const ctx = CheckContext(skills: {}, agents: {});
    Map<String, Object?> agentNamed(String name) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': name},
        'instructions': 'Help.',
        'skills': <Object>[],
      },
    };
    Map<String, Object?> skillNamed(String name) => {
      'format': AgentSchema.skillFormat,
      'name': name,
      'instructions': 'Help.',
    };
    final marks = [
      for (var c = 0x202A; c <= 0x202E; c++) c,
      for (var c = 0x2066; c <= 0x2069; c++) c,
    ];

    test('each embedding, override and isolate mark is refused, everywhere '
        'a name is checked', () {
      for (final mark in marks) {
        final name = 'Tutor${String.fromCharCode(mark)}';
        for (final mode in CheckMode.values) {
          for (final (doc, path) in [
            (agentNamed(name), 'agent.identity.name'),
            (skillNamed(name), 'name'),
          ]) {
            final issues = checker.check(doc, ctx, mode).errors;
            expect(
              issues.map((i) => '${i.path}: ${i.message}'),
              contains('$path: $_nameInvisible'),
              reason: 'U+${mark.toRadixString(16)} in $mode',
            );
          }
        }
      }
    });

    test('the marks around them, and right-to-left letters, still pass', () {
      for (final name in [
        'Tutor\u200E', // left-to-right mark
        'Tutor\u200F', // right-to-left mark
        'Tutor\u202F', // narrow no-break space
        'Tutor\u206A',
        '\u05DE\u05D5\u05E8\u05D4',
        '\u0645\u062F\u0631\u0633',
      ]) {
        for (final doc in [agentNamed(name), skillNamed(name)]) {
          expect(
            checker.check(doc, ctx, CheckMode.import).errors,
            isEmpty,
            reason: name.runes.map((r) => r.toRadixString(16)).join(' '),
          );
        }
      }
    });

    for (final lang in ['en', 'zh']) {
      test('one message for a tab, a line break and a mark ($lang)', () {
        final l10n = lookupAppLocalizations(Locale(lang));
        final expected = lang == 'en'
            ? 'Name: A name cannot contain line breaks, tabs or invisible '
                  'control characters.'
            : '名称：名称不能包含换行、制表符或不可见的控制字符。';
        for (final name in ['My\tnotes', 'My\nnotes', 'Tutor\u202E']) {
          final issue = checker
              .check(agentNamed(name), ctx, CheckMode.import)
              .errors
              .single;
          expect(checkIssueText(l10n, issue), expected, reason: name);
        }
      });
    }

    test('a name taken from a file name turns the marks into spaces', () {
      for (final mark in marks) {
        final doc = AgentImportDocument.parse(
          'Use short sentences.',
          fileName: 'My${String.fromCharCode(mark)}notes.md',
        ).document;
        expect(doc['name'], 'My notes');
      }
      // At the end, trimmed with the rest.
      expect(
        AgentImportDocument.parse(
          'Body',
          fileName: 'Tutor\u202E.md',
        ).document['name'],
        'Tutor',
      );
    });

    for (final lang in ['en', 'zh']) {
      testWidgets('a file naming a skill "Tutor<RLO>" is refused ($lang)', (
        tester,
      ) async {
        final c = _container();
        await _openPreview(
          tester,
          c,
          '---\nname: "Tutor\u202E"\n---\nUse short sentences.',
          'notes.md',
          locale: Locale(lang),
        );
        final l10n = lookupAppLocalizations(Locale(lang));
        expect(find.text(l10n.agtCheckLines(l10n.agentName)), findsOneWidget);
        expect(_importButton(tester).onPressed, isNull);
      });
    }

    testWidgets('a typed name is refused on Save, and a saved one keeps its '
        'characters', (tester) async {
      final c = _container();
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        final loader = c.read(agentLoaderProvider);
        for (final save in [
          () => loader.saveAgent(
            const Agent(
              id: 'a',
              name: 'Tutor\u202E',
              surface: AgentSurface.chat,
            ),
          ),
          () => loader.saveSkill(
            const Skill(id: 's', name: 'Notes\u2067', instructions: 'Body'),
          ),
        ]) {
          await expectLater(
            save(),
            throwsA(
              isA<AgentLoadException>().having(
                (e) => e.issues.map((i) => i.message),
                'issues',
                contains(_nameInvisible),
              ),
            ),
          );
        }
        // Names saved before keep their characters.
        await c
            .read(agentRepoProvider)
            .upsert(
              const Agent(
                id: 'old',
                name: 'Tutor\u202E',
                surface: AgentSurface.chat,
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      expect(c.read(agentLibraryProvider).agent('old')!.name, 'Tutor\u202E');
    });
  });

  group('AGT-48 A: characters too complex to display safely', () {
    const checker = AgentChecker();
    const ctx = CheckContext(skills: {}, agents: {});
    Map<String, Object?> agent({
      String instructions = 'Help me study.',
      String? surface,
      String? promptPrefix,
    }) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'surface': ?surface,
        'promptPrefix': ?promptPrefix,
        'identity': {'name': 'Study helper'},
        'instructions': instructions,
        'skills': <Object>[],
      },
    };
    List<String> refusals(Map<String, Object?> doc, CheckMode mode) => [
      for (final i in checker.check(doc, ctx, mode).errors)
        if (i.message == _tooComplex) i.path,
    ];

    // The editors refuse one too (owner, 2026-11-19, too-complex
    // characters: reject at every way in; they kept it before).
    test('import, the Workshop and the editors refuse one in '
        'instructions', () {
      final doc = agent(instructions: 'Help me study. $_giant');
      expect(refusals(doc, CheckMode.import), ['agent.instructions']);
      expect(refusals(doc, CheckMode.workshop), ['agent.instructions']);
      expect(refusals(doc, CheckMode.editor), ['agent.instructions']);
      final skill = {
        'format': AgentSchema.skillFormat,
        'name': 'Notes',
        'instructions': 'Keep $_giant short.',
      };
      expect(refusals(skill, CheckMode.import), ['instructions']);
      expect(refusals(skill, CheckMode.workshop), ['instructions']);
      expect(refusals(skill, CheckMode.editor), ['instructions']);
      final inline = agent()
        ..['agent'] = {
          ...(agent()['agent']! as Map<String, Object?>),
          'skills': [
            {
              'new': {'name': 'Notes', 'instructions': _giant},
            },
          ],
        };
      expect(refusals(inline, CheckMode.import), [
        'agent.skills[0].new.instructions',
      ]);
      // Ordinary text, accents and emoji sequences pass.
      expect(
        refusals(
          agent(
            instructions: 'Café 🧑\u200D🏫 👨\u200D👩\u200D👧\u200D👦 帮你查找 é',
          ),
          CheckMode.import,
        ),
        isEmpty,
      );
    });

    test('a Draw agent\'s prompt prefix is refused once', () {
      // A Draw agent's file carries its prefix in both fields.
      final prefix = 'watercolor $_giant';
      expect(
        refusals(
          agent(surface: 'draw', promptPrefix: prefix, instructions: prefix),
          CheckMode.import,
        ),
        ['agent.instructions'],
      );
      expect(
        refusals(
          agent(surface: 'draw', promptPrefix: prefix, instructions: 'Soft'),
          CheckMode.workshop,
        ),
        ['agent.promptPrefix'],
      );
    });

    for (final lang in ['en', 'zh']) {
      testWidgets('a Draw prompt prefix holding one is refused once, under '
          'the field that holds it ($lang)', (tester) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final prefix = 'watercolor $_giant';
        // A file Buddy writes carries a Draw agent's prefix in both fields;
        // a hand-made one can write a prompt prefix apart from them, which
        // the checker names by its generic field label.
        for (final (instructions, field) in [
          (prefix, l10n.agentSectionInstructions),
          ('Soft light.', l10n.agtCheckDocument),
        ]) {
          final c = _container();
          await _openPreview(
            tester,
            c,
            jsonEncode({
              'format': AgentSchema.agentFormat,
              'agent': {
                'surface': 'draw',
                'promptPrefix': prefix,
                'identity': {'name': 'Watercolor'},
                'instructions': instructions,
                'skills': <Object>[],
              },
            }),
            'Watercolor.bs',
            locale: Locale(lang),
          );
          expect(
            find.text(
              lang == 'en'
                  ? '$field: Contains a character too complex to display '
                        'safely.'
                  : '$field：包含过于复杂、无法安全显示的字符。',
            ),
            findsOneWidget,
            reason: field,
          );
          expect(
            find.textContaining(
              lang == 'en' ? 'Contains a character too complex' : '包含过于复杂',
            ),
            findsOneWidget,
            reason: field,
          );
          expect(_importButton(tester).onPressed, isNull);
          // A fresh tree for the next file: its own app and Navigator.
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    for (final lang in ['en', 'zh']) {
      testWidgets('an agent file whose instructions hold one is refused '
          '($lang)', (tester) async {
        final c = _container();
        await _openPreview(
          tester,
          c,
          jsonEncode({
            'format': AgentSchema.agentFormat,
            'agent': {
              'identity': {'name': 'Study helper'},
              'instructions': 'Help me study. a${'\u0301' * 50000}',
              'skills': <Object>[],
            },
          }),
          'Study helper.bs',
          locale: Locale(lang),
        );
        final l10n = lookupAppLocalizations(Locale(lang));
        expect(
          find.text(
            lang == 'en'
                ? 'Instructions: Contains a character too complex to display '
                      'safely.'
                : '${l10n.agentSectionInstructions}：包含过于复杂、无法安全显示的字符。',
          ),
          findsOneWidget,
        );
        expect(_importButton(tester).onPressed, isNull);
      });
    }

    for (final lang in ['en', 'zh']) {
      for (final field in ['name', 'description']) {
        for (final save in [false, true]) {
          testWidgets('the agent editor on a saved $field holding one, '
              '${save ? 'saving' : 'discarding'} a replacement ($lang)', (
            tester,
          ) async {
            tester.view.physicalSize = const Size(1000, 2000);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final db = AppDatabase(NativeDatabase.memory());
            final c = ProviderContainer(
              overrides: [appDatabaseProvider.overrideWithValue(db)],
            );
            final stored = Agent(
              id: 'legacy',
              name: field == 'name' ? 'Tutor$_giant' : 'Tutor',
              surface: AgentSurface.chat,
              description: field == 'description'
                  ? 'Helps $_giant'
                  : 'Helps with homework',
              systemPrompt: 'Explain step by step.',
            );
            await tester.runAsync(() async {
              await c.read(providersControllerProvider.future);
              await c.read(agentRegistryProvider.future);
              // Saved before the bounds: past the checker.
              await c.read(agentRepoProvider).upsert(stored);
              await c.read(agentRegistryProvider.notifier).refresh();
            });
            final saved = c.read(agentLibraryProvider).agent('legacy')!;
            Future<Agent> reread() async => (await tester.runAsync(
              () => c.read(agentRepoProvider).byId('legacy'),
            ))!;
            await tester.pumpWidget(
              l10nProviderHost(
                c,
                Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AgentEditorScreen(agent: saved),
                        ),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
                locale: Locale(lang),
                theme: theme,
              ),
            );
            await tester.tap(find.text('Open'));
            await _settle(tester);
            final l10n = lookupAppLocalizations(Locale(lang));
            final (notice, replace, label) = field == 'name'
                ? (_unsafeName[lang]!, _replaceName[lang]!, l10n.agentName)
                : (
                    l10n.skillUnsafeDescription,
                    l10n.skillReplaceDescription,
                    l10n.agentDescription,
                  );
            final value = field == 'name' ? stored.name : stored.description;
            expect(find.text(notice), findsOneWidget);
            expect(find.widgetWithText(TextButton, replace), findsOneWidget);
            // The saved text never reaches a field.
            for (final f in tester.widgetList<TextField>(
              find.byType(TextField),
            )) {
              expect(f.controller!.text, isNot(value));
            }
            expect(_labelled(label), findsNothing);
            // A notice and its button are centred under the fields, as the
            // skill editor's are (owner, 2026-11-19, AGT-52.4 B; they
            // started at the fields' edge before).
            final centre = tester
                .getRect(
                  _labelled(
                    field == 'name' ? l10n.agentDescription : l10n.agentName,
                  ),
                )
                .center
                .dx;
            expect(
              tester.getRect(find.text(notice)).center.dx,
              closeTo(centre, 0.5),
            );
            expect(
              tester
                  .getRect(find.widgetWithText(TextButton, replace))
                  .center
                  .dx,
              closeTo(centre, 0.5),
            );
            final saveButton = find.widgetWithText(TextButton, l10n.actionSave);
            expect(tester.widget<TextButton>(saveButton).onPressed, isNull);
            final before = await reread();
            expect(field == 'name' ? before.name : before.description, value);

            await tester.tap(find.widgetWithText(TextButton, replace));
            await tester.pump();
            expect(find.text(notice), findsNothing);
            expect(
              tester.widget<TextField>(_labelled(label)).controller!.text,
              isEmpty,
            );
            // Nothing saved yet.
            final replaced = await reread();
            expect(
              field == 'name' ? replaced.name : replaced.description,
              value,
            );
            await tester.enterText(_labelled(label), 'Tutor two');
            await tester.pump();
            if (save) {
              expect(
                tester.widget<TextButton>(saveButton).onPressed,
                isNotNull,
              );
              await tester.tap(saveButton);
              await _settle(tester);
              expect(find.byType(AgentEditorScreen), findsNothing);
              final after = await reread();
              expect(
                field == 'name' ? after.name : after.description,
                'Tutor two',
              );
            } else {
              await _back(tester);
              await tester.tap(find.text(l10n.agentDiscard));
              await _settle(tester);
              expect(find.byType(AgentEditorScreen), findsNothing);
              final after = await reread();
              expect(field == 'name' ? after.name : after.description, value);
            }
            await tester.pumpWidget(const SizedBox());
            await tester.runAsync(() async {
              await pumpEventQueue();
              c.dispose();
              await db.close();
            });
          });
        }
      }
    }

    testWidgets('Save changes? offers no Save while the saved name stays', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final stored = Agent(
        id: 'legacy',
        name: 'Tutor$_giant',
        surface: AgentSurface.chat,
        systemPrompt: 'Explain step by step.',
      );
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
        await c.read(agentRepoProvider).upsert(stored);
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      final saved = c.read(agentLibraryProvider).agent('legacy')!;
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AgentEditorScreen(agent: saved),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
          theme: theme,
        ),
      );
      await tester.tap(find.text('Open'));
      await _settle(tester);
      final l10n = lookupAppLocalizations(const Locale('en'));
      // An edit elsewhere in the editor, the name left as saved.
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField && w.controller?.text == 'Explain step by step.',
        ),
        'Explain briefly.',
      );
      await tester.pump();
      await _back(tester);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      final save = tester.widget<ButtonStyleButton>(
        find.descendant(
          of: dialog,
          matching: find.widgetWithText(FilledButton, l10n.actionSave),
        ),
      );
      expect(save.onPressed, isNull);
      await tester.tap(find.text(l10n.agentDiscard));
      await _settle(tester);
      final after = await tester.runAsync(
        () => c.read(agentRepoProvider).byId('legacy'),
      );
      expect(after!.name, stored.name);
      expect(after.systemPrompt, 'Explain step by step.');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });
    });

    testWidgets('the avatar picker opens empty for such an avatar', (
      tester,
    ) async {
      String? current;
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => pickAvatar(context, current: current!),
                child: const Text('Open'),
              ),
            ),
          ),
          theme: theme,
        ),
      );
      for (final (avatar, shown) in [
        (_giant, ''),
        ('🦉$_giant', ''),
        ('🦉', '🦉'),
        ('file:av_1', ''),
      ]) {
        current = avatar;
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          shown,
          reason: avatar.length.toString(),
        );
        Navigator.of(tester.element(find.byType(TextField))).pop();
        await tester.pumpAndSettle();
      }
    });

    for (final lang in ['en', 'zh']) {
      testWidgets('Settings › Agents and Skills and Chat\'s agent row draw '
          'such a name up to that character ($lang)', (tester) async {
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final agents = [
          Agent(id: 'a', name: 'Tutor$_giant', surface: AgentSurface.chat),
          Agent(id: 'b', name: _giant, surface: AgentSurface.chat),
        ];
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentsProvider.overrideWith(() => _Agents(agents)),
            agentRegistryProvider.overrideWith(
              () => _Registry(
                Future.value(
                  AgentLibrary(
                    skills: [
                      Skill(id: 's', name: 'Notes$_giant', instructions: 'B'),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        final l10n = lookupAppLocalizations(Locale(lang));
        bool drawsGiant() => tester
            .widgetList<RichText>(find.byType(RichText))
            .any(
              (t) => t.text.toPlainText().characters.any(
                (ch) => ch.length > maxDrawableCharacterUnits,
              ),
            );
        for (final (page, names) in [
          (const AgentsScreen() as Widget, ['Tutor…', '…']),
          (const SkillsScreen() as Widget, ['Notes…']),
          (
            Scaffold(
                  body: AgentOptionRow(
                    surface: AgentSurface.chat,
                    selectedId: 'a',
                    onSelected: (_) {},
                    onPickerClosed: () {},
                  ),
                )
                as Widget,
            ['Tutor…'],
          ),
        ]) {
          await tester.pumpWidget(
            l10nProviderHost(c, page, locale: Locale(lang), theme: theme),
          );
          await tester.pumpAndSettle();
          for (final name in names) {
            expect(find.text(name), findsOneWidget, reason: '$page');
          }
          expect(drawsGiant(), isFalse, reason: '$page');
          // The row's ⋮ names it as drawn (MENU-1 A; its Delete button
          // did before).
          if (page is AgentsScreen || page is SkillsScreen) {
            expect(
              findTooltip(l10n.moreActionsNamed(names.first)),
              findsOneWidget,
            );
          }
        }
        // Nothing saved changes.
        expect(c.read(agentsProvider).value!.first.name, 'Tutor$_giant');
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('the oversized-character check skips walking ordinary text', () {
    bool walked(String text) =>
        text.length > maxDrawableCharacterUnits &&
        text.characters.any((c) => c.length > maxDrawableCharacterUnits);

    test('it agrees with walking every character', () {
      final cases = <String>[
        'a${'\u0301' * 63}', // 64 units: allowed
        'a${'\u0301' * 64}', // 65 units: too complex
        '${'\u0600' * 32}a${'\u0301' * 32}', // prepends, a base, marks
        '${'\u0600' * 31}a${'\u0301' * 31}x',
        '帮${'\u0301' * 64}',
        'カ${'\u3099' * 64}', // kana voicing marks are marks
        'Ａ${'\u20E3' * 64}',
        '${'\u1100' * 40}\uAC00${'\u11A8' * 30}', // Hangul jamo around a syllable
        [
          '👨',
        ].followedBy(List.filled(22, '\u200D👩')).join(), // emoji ZWJ chain
        '\u3030${'\u200D\u3030' * 33}',
        '${'\u0915\u094D' * 34}\u0915', // Devanagari conjunct chain
        'plain text ' * 20,
        '帮你查找并总结任何主题的论文和资料来源。' * 20,
        '\u{1F1E8}\u{1F1F3}\u{1F1FA}\u{1F1F8}' * 20,
      ];
      for (final text in cases) {
        expect(
          hasOversizedCharacter(text),
          walked(text),
          reason: text.runes.take(4).map((r) => r.toRadixString(16)).join(' '),
        );
      }
      // Random mixes of bases, marks, joiners, jamo and emoji.
      const pool = [
        'a',
        ' ',
        '\n',
        '帮',
        'カ',
        '\u3099',
        '\u0301',
        '\u0600',
        '\u200D',
        '👩',
        '\u1100',
        '\uAC00',
        '\u11A8',
        '\u0915',
        '\u094D',
        '\uFE0F',
        '\u20E3',
        'é',
        'Ａ',
        '“',
        '\u0E01',
        '\u0E31',
      ];
      final random = Random(83);
      for (var n = 0; n < 4000; n++) {
        final buffer = StringBuffer();
        final length = 20 + random.nextInt(140);
        final bias = random.nextInt(pool.length);
        for (var i = 0; i < length; i++) {
          buffer.write(
            pool[random.nextInt(3) == 0 ? random.nextInt(pool.length) : bias],
          );
        }
        final text = buffer.toString();
        expect(hasOversizedCharacter(text), walked(text), reason: text);
      }
    });
  });
}

class _Agents extends AgentsNotifier {
  _Agents(this.agents);
  final List<Agent> agents;
  @override
  Future<List<Agent>> build() async => agents;
}

class _Registry extends AgentRegistry {
  _Registry(this.result);
  final Future<AgentLibrary> result;
  @override
  Future<AgentLibrary> build() => result;
}

Finder _labelled(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

/// Back from the agent editor, as its top bar's arrow goes back.
Future<void> _back(WidgetTester tester) async {
  unawaited(
    Navigator.of(tester.element(find.byType(AgentEditorScreen))).maybePop(),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}

ProviderContainer _container() {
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

FilledButton _importButton(WidgetTester tester) => tester.widget<FilledButton>(
  find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(FilledButton),
  ),
);
