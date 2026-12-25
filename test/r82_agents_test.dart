import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/shell.dart' show BottomNavBarScope;
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart' show CheckMode;
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The nineteenth review's agents and skills findings that need no owner
/// choice (round 82): each test fails at `24ce017c`.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('AGT-44 line 4: the skill editor imports a current skill document', () {
    for (final format in ['buddy.skill/1', AgentSchema.skillFormat]) {
      testWidgets('a $format file fills Name, Description and Instructions', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.runAsync(() => c.read(agentRegistryProvider.future));
        final picker = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _OneFile(
          XFile.fromData(
            utf8.encode(
              jsonEncode({
                'format': format,
                'name': 'Meeting notes',
                'description': 'Notes from meetings.',
                'instructions': 'Keep notes short.',
              }),
            ),
            name: 'notes.json',
            path: '/picked/notes.json',
          ),
        );
        addTearDown(() => FileSelectorPlatform.instance = picker);
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(l10nProviderHost(c, const SkillEditorScreen()));
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(const Locale('en'));
        final import = find.widgetWithText(TextButton, l10n.skillImportFile);
        await tester.ensureVisible(import);
        await tester.pumpAndSettle();
        // The picker and the file are read outside the test's clock.
        await tester.runAsync(
          tester.widget<TextButton>(import).onPressed!
              as Future<void> Function(),
        );
        await tester.pumpAndSettle();
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        final instructions = tester.widget<TextField>(
          find.byKey(const ValueKey('skill-markdown-source')),
        );
        expect(fields[0].controller!.text, 'Meeting notes');
        expect(fields[1].controller!.text, 'Notes from meetings.');
        expect(instructions.controller!.text, 'Keep notes short.');
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }
  });

  group('AGT-50: one conflict per library skill an import clashes with', () {
    Map<String, Object?> agentWith(List<String> names) => {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'Study helper'},
        'instructions': 'Help me study.',
        'skills': [
          for (final (i, name) in names.indexed)
            {
              'new': {'name': name, 'instructions': 'Copy $i'},
            },
        ],
      },
    };
    const library = AgentLibrary(
      skills: [Skill(id: 'notes', name: 'Notes', instructions: 'Mine')],
    );

    test('copies sharing one name (in any case) give one conflict, the '
        'first copy\'s', () {
      final conflicts = importConflicts(
        agentWith([
          for (var i = 0; i < 1000; i++) i.isEven ? 'Notes' : 'notes',
        ]),
        library,
      );
      expect(conflicts, hasLength(1));
      expect(conflicts.single.key, 'notes');
      expect(conflicts.single.theirs.instructions, 'Copy 0');
    });

    test('distinct names each keep their own conflict', () {
      const two = AgentLibrary(
        skills: [
          Skill(id: 'notes', name: 'Notes', instructions: 'Mine'),
          Skill(id: 'tone', name: 'Tone', instructions: 'Mine too'),
        ],
      );
      final conflicts = importConflicts(
        agentWith(['Notes', 'Other', 'Tone']),
        two,
      );
      expect([for (final c in conflicts) c.mine.id], ['notes', 'tone']);
    });

    testWidgets('the preview of 50 same-name copies draws one change list', (
      tester,
    ) async {
      final c = _container();
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(id: 'notes', name: 'Notes', instructions: 'Mine'),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      await _openPreview(
        tester,
        c,
        jsonEncode(agentWith([for (var i = 0; i < 50; i++) 'Notes'])),
        'helper.bs',
      );
      expect(find.byType(DiffView), findsOneWidget);
      expect(find.byType(SegmentedButton<SkillConflictChoice>), findsOneWidget);
      // With the conflict answered, still refused, for the copies' shared
      // name (AGT-59 line 9: unanswered, it greyed Import by itself).
      await tester.ensureVisible(find.text('Keep mine'));
      await tester.tap(find.text('Keep mine'));
      await tester.pumpAndSettle();
      expect(_importButton(tester).onPressed, isNull);
    });

    // AGT-59 line 9: two new skills of one name, with no library clash.
    final twoNotes = {
      'format': AgentSchema.agentFormat,
      'agent': {
        'identity': {'name': 'Helper'},
        'skills': [
          {
            'new': {'name': 'Notes', 'instructions': 'One.'},
          },
          {
            'new': {'name': 'notes', 'instructions': 'Two.'},
          },
        ],
      },
    };

    test(
      'the loader refuses two new skills of one name, writing nothing',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = AgentRepo(db);
        for (final mode in [CheckMode.import, CheckMode.workshop]) {
          await expectLater(
            AgentLoader(repo).applyAgentDocument(
              twoNotes,
              source: RevisionSource.import,
              mode: mode,
            ),
            throwsA(isA<AgentLoadException>()),
            reason: '$mode',
          );
          expect(await repo.allSkills(), isEmpty, reason: '$mode');
          expect(await repo.all(), isEmpty, reason: '$mode');
        }
      },
    );

    testWidgets('the preview greys Import for two new skills of one name, '
        'with no library clash', (tester) async {
      final c = _container();
      await tester.runAsync(() => c.read(agentRegistryProvider.future));
      await _openPreview(tester, c, jsonEncode(twoNotes), 'helper.bs');
      expect(find.byType(SegmentedButton<SkillConflictChoice>), findsNothing);
      expect(_importButton(tester).onPressed, isNull);
      expect(
        (await tester.runAsync(() => c.read(agentRepoProvider).allSkills()))!,
        isEmpty,
      );
    });
  });

  group('REG-303 line 1: a tail part wider than the row breaks between '
      'words, as before round 80', () {
    for (final lang in ['en', 'zh']) {
      for (final described in [true, false]) {
        testWidgets('$lang, ${described ? 'with' : 'without'} a description', (
          tester,
        ) async {
          // The row's text as narrow as at 360 px beside Duplicate, Share
          // and Delete: one ⋮ gives it 96 px more (owner, 2026-11-19,
          // MENU-1 A), so the window is 96 px narrower.
          tester.view.physicalSize = const Size(264, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              providersControllerProvider.overrideWith(_Providers.new),
              agentsProvider.overrideWith(
                () => _Agents([
                  for (final (i, model) in ['gemini', 'qwen'].indexed)
                    Agent(
                      id: 'a$i',
                      name: 'Agent $i',
                      surface: AgentSurface.chat,
                      description: described
                          ? (lang == 'en'
                                ? 'Finds and summarizes papers on any topic'
                                : '帮你查找并总结任何主题的论文')
                          : '',
                      modelRef: 'p/$model',
                      skillIds: const ['s'],
                    ),
                ]),
              ),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          await tester.runAsync(
            () => c.read(providersControllerProvider.future),
          );
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              const AgentsScreen(),
              locale: Locale(lang),
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          );
          await tester.pumpAndSettle();
          final count = lookupAppLocalizations(Locale(lang)).agentSkillCount(1);
          final tails = tester.renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.byType(TailKeptText),
              matching: find.byType(RichText),
            ),
          );
          expect(tails, hasLength(2));
          for (final (i, model) in [
            'Gemini 2.5 Flash',
            'Qwen3 235B A22B',
          ].indexed) {
            final lines = _lines(tails.elementAt(i));
            if (described) {
              // The model and count would leave the description no room:
              // its first words keep the first line, and the model, drawn
              // smaller, takes a line of its own, whole (owner, 2026-11-18,
              // REG-303.30 C).
              expect(lines, hasLength(3), reason: '$model: $lines');
              expect(lines.first, endsWith('… ·'), reason: '$model: $lines');
              expect(lines.sublist(1), ['$model ·', count]);
              continue;
            }
            // Too wide for the row's text column, so it wraps.
            expect(lines.length, greaterThan(1), reason: model);
            // Every line but the last ends at a space: between two words.
            for (final line in lines.take(lines.length - 1)) {
              expect(line, endsWith(' '), reason: '$model: $lines');
            }
            // The words of the model, and the count, are each on one line.
            for (final word in [...model.split(' '), count]) {
              expect(
                lines.where((l) => l.contains(word)),
                isNotEmpty,
                reason: '$word in $lines',
              );
            }
          }
        });
      }
    }

    testWidgets('a part that fits the row stays whole, and screen readers '
        'hear plain words', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          l10nHost(
            const Center(
              child: SizedBox(
                width: 180,
                child: TailKeptText(
                  lead: 'Keeps answers concise and clear',
                  tail: 'Any model · 2 skills',
                ),
              ),
            ),
            scaffold: true,
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byType(RichText),
        );
        final drawn = paragraph.text.toPlainText();
        expect(drawn, contains('A\u2060n\u2060y\u2060\u00a0\u2060m'));
        expect(drawn, contains('2\u2060\u00a0\u2060s\u2060k'));
        expect(
          tester.getSemantics(find.byType(Text)).label,
          'Keeps answers concise and clear · Any model · 2 skills',
        );
      } finally {
        handle.dispose();
      }
    });
  });

  group('REG-303 line 2: a name taken from a file name holds no control '
      'character', () {
    for (final (label, fileName) in [
      ('a tab', 'My\tnotes.md'),
      ('U+2028', 'My\u2028notes.md'),
      ('a C1 control', 'My\u0085notes.md'),
      ('NUL', 'My\u0000notes.md'),
    ]) {
      test('$label becomes a space', () {
        final doc = AgentImportDocument.parse(
          'Use short sentences.',
          fileName: fileName,
        ).document;
        expect(doc['name'], 'My notes');
      });
    }

    test('a line break is still one space, CR LF included', () {
      for (final fileName in [
        'My\nnotes.md',
        'My\r\nnotes.md',
        'My\rnotes.md',
      ]) {
        expect(
          AgentImportDocument.parse(
            'Body',
            fileName: fileName,
          ).document['name'],
          'My notes',
        );
      }
    });

    test('a name written in the front matter is still checked as written', () {
      final doc = AgentImportDocument.parse(
        '---\nname: "My\tnotes"\n---\nBody',
        fileName: 'notes.md',
      ).document;
      expect(doc['name'], 'My\tnotes');
    });

    for (final lang in ['en', 'zh']) {
      testWidgets('the preview of "My<tab>notes.md" can import ($lang)', (
        tester,
      ) async {
        final c = _container();
        await _openPreview(
          tester,
          c,
          'Use short sentences.',
          'My\tnotes.md',
          locale: Locale(lang),
        );
        final l10n = lookupAppLocalizations(Locale(lang));
        expect(find.text('My notes'), findsOneWidget);
        expect(find.textContaining(l10n.agtCheckLines('')), findsNothing);
        expect(_importButton(tester).onPressed, isNotNull);
      });
    }
  });

  group('REG-303 line 29: the skill picker\'s loading spinner stays round', () {
    for (final (label, size, padding, shell) in [
      // A small phone on its side, inside Chat's tab: the page scrolls.
      ('568×320 under the bottom bar', const Size(568, 320), 24.0, true),
      // A phone upright: the list has the room.
      ('390×844', const Size(390, 844), 0.0, false),
    ]) {
      testWidgets(label, (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = FakeViewPadding(top: padding, bottom: padding);
        addTearDown(tester.view.reset);
        final library = Completer<AgentLibrary>();
        final c = ProviderContainer(
          overrides: [
            agentRegistryProvider.overrideWith(() => _Registry(library.future)),
          ],
        );
        addTearDown(c.dispose);
        Widget page() => Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showSkillPicker(context),
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            shell
                // The tab's Navigator ends at the shell's bottom bar.
                ? Column(
                    children: [
                      Expanded(
                        child: BottomNavBarScope(
                          height: 76,
                          child: Navigator(
                            onGenerateRoute: (_) =>
                                MaterialPageRoute<void>(builder: (_) => page()),
                          ),
                        ),
                      ),
                      const SizedBox(height: 100),
                    ],
                  )
                : page(),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final spinner = find.byType(
          CircularProgressIndicator,
          skipOffstage: false,
        );
        expect(tester.getSize(spinner), const Size(36, 36));
        final sheet = tester.getRect(find.byType(BottomSheet));
        expect(tester.getCenter(spinner).dx, closeTo(sheet.center.dx, 0.5));
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}

class _OneFile extends FileSelectorPlatform {
  _OneFile(this.file);
  final XFile file;
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => file;
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'gemini',
        providerId: 'p',
        apiName: 'gemini-2.5-flash',
        displayName: 'Gemini 2.5 Flash',
      ),
      ent.Model(
        id: 'qwen',
        providerId: 'p',
        apiName: 'qwen3-235b-a22b',
        displayName: 'Qwen3 235B A22B',
      ),
    ],
  );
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

/// [p]'s lines as drawn, past its line breaks, with the drawing-only
/// joiners taken out.
List<String> _lines(RenderParagraph p) {
  final text = p.text.toPlainText();
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    maxLines: p.maxLines,
    ellipsis: p.overflow == TextOverflow.ellipsis ? '…' : null,
    textScaler: p.textScaler,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
    textHeightBehavior: p.textHeightBehavior,
  )..layout(maxWidth: p.constraints.maxWidth);
  final lines = <String>[];
  var offset = 0;
  final count = painter.computeLineMetrics().length;
  while (offset < text.length && lines.length < count) {
    if (text[offset] == '\n') {
      offset++;
      continue;
    }
    final line = painter.getLineBoundary(TextPosition(offset: offset));
    if (line.end <= offset) break;
    lines.add(
      text
          .substring(line.start, line.end)
          .replaceAll('\u2060', '')
          .replaceAll('\u00A0', ' '),
    );
    offset = line.end;
  }
  painter.dispose();
  return lines;
}
