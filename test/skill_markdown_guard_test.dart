import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart' show Skill;
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/agents/skill_markdown.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

// Quotes in a plain scalar are text, not the start of a quoted YAML node.
// These wrap the alias-key fan-out in both forms of the REG-159 bypass.
String quoteBypass(String quote, {int levels = 8}) {
  final header = StringBuffer(
    quote == '"' ? '---\nname: probe\na: x "y\n' : "---\nname: probe ' text\n",
  )..writeln('l0: &l0 [x]');
  for (var i = 1; i <= levels; i++) {
    header.writeln('l$i: &l$i [${List.filled(10, '*l${i - 1}').join(', ')}]');
  }
  header.writeln('? *l$levels\n: boom');
  header.write(quote == '"' ? 'b: x "y\n' : "b: x ' text\n");
  return '$header---\n# Body';
}

const benignDescriptions = <(String, String)>[
  ('Research & writing helper', 'Research & writing helper'),
  ('Use *only* for SQL', 'Use *only* for SQL'),
  ('Pourquoi ?', 'Pourquoi ?'),
  ('"&anchor *alias ? [ ]"', '&anchor *alias ? [ ]'),
  ("'&anchor *alias ? [ ]'", '&anchor *alias ? [ ]'),
  ('x "y and \'z', 'x "y and \'z'),
];

void main() {
  for (final quote in ['"', "'"]) {
    for (final levels in [6, 8]) {
      test(
        'REG159 $quote plain-scalar bypass ($levels levels) rejects quickly',
        () {
          final raw = quoteBypass(quote, levels: levels);
          expect(raw.length, lessThan(8192));
          for (final ext in ['md', 'markdown', 'txt']) {
            final watch = Stopwatch()..start();
            expect(
              () => AgentImportDocument.parse(raw, fileName: 'probe.$ext'),
              throwsA(
                isA<FormatException>().having(
                  (error) => error.message,
                  'guard rejection (not a loaded complex key)',
                  contains('aliases and anchors are not supported'),
                ),
              ),
            );
            // The source cap is the work guarantee. Leave headroom for other
            // test isolates while still detecting a UI-isolate freeze.
            expect(watch.elapsedMilliseconds, lessThan(2000));
          }
        },
      );
    }
  }

  test(
    'REG160 prose and actual quoted nodes import without false positives',
    () {
      for (final (value, expected) in benignDescriptions) {
        final imported = AgentImportDocument.parse(
          '---\nname: Helper\ndescription: $value\n---\n# Body',
          fileName: 'helper.md',
        );
        final skill = AgentSchema.parseSkill(
          imported.document,
        ).toSkill(id: 's');
        expect(skill.name, 'Helper');
        expect(skill.description, expected);
        expect(skill.instructions, '# Body');
      }
    },
  );

  test('REG160 YAML scalar forms and ignored collections stay portable', () {
    final fixtures = <String>[
      'description: Research\n  & writing *helper* ?',
      'description: |\n  &literal *text ? ${'[' * 40}',
      'description: >-\n  Use *only*\n  for SQL & research ?',
      'description: !!str "&literal *text ? ${'[' * 40}"',
      'description: "line one\n  &line two *text* ?"',
      "description: 'it''s &plain *text* ?'",
      'description: Helper # a comment with &anchor *alias ? ${'[' * 40}',
    ];
    for (final header in fixtures) {
      final imported = AgentImportDocument.parse(
        '---\nname: Helper\n$header\n'
        'tools: [web, "&literal *text ? ${'[' * 40}"]\n'
        'extra: {notes: [plain, {text: "*literal"}]}\n'
        '---\n# Body',
        fileName: 'fixture.md',
      );
      expect(imported.unknownKeys, ['tools', 'extra']);
      expect(AgentSchema.parseSkill(imported.document).instructions, '# Body');
    }
    // Indentation width is not nesting depth.
    expect(
      SkillMarkdown.parse('---\n${' ' * 68}name: Helper\n---\nbody').name,
      'Helper',
    );
  });

  test('REG159 real indicators and implicit collection keys are rejected', () {
    for (final header in [
      'other: &a text',
      'other: *missing',
      'other: !!str &a text',
      'other: [&a text]',
      'other:\n  - &a text',
      'other:\n  nested: *missing',
      '&a other: text',
      '? text\n: value',
      'other: {? text: value}',
      '[text]: value',
      'other: {[text]: value}',
      'other: {{text: value}: value}',
      // The block scalar ends at the enclosing mapping indentation, even
      // when the mapping itself is inside a sequence.
      'other:\n  - description: |\n      safe\n    nested: &a text',
    ]) {
      expect(
        () => SkillMarkdown.parse('---\nname: Helper\n$header\n---\nbody'),
        throwsFormatException,
        reason: header,
      );
    }
  });

  test('REG159 source and collection work remain bounded', () {
    final block = StringBuffer('other:\n');
    for (var i = 1; i <= 40; i++) {
      block.writeln('${'  ' * i}key:');
    }
    for (final header in [
      'other: ${'[' * 32}x${']' * 32}',
      'other: ${'[' * 4080}x${']' * 4080}',
      'other: ${'{key: ' * 33}x${'}' * 33}',
      block.toString(),
      // Over 8,192 with a flow collection: still refused before YAML runs.
      'name: ${'x' * 8192} [x]',
    ]) {
      final watch = Stopwatch()..start();
      expect(
        () => AgentImportDocument.parse(
          '---\n$header\n---\nbody',
          fileName: 'probe.md',
        ),
        throwsFormatException,
      );
      expect(
        watch.elapsedMilliseconds,
        lessThan(2000),
        reason: header.length.toString(),
      );
    }
    expect(
      SkillMarkdown.parse(
        '---\nname: Helper\nother: ${'[' * 31}x${']' * 31}\n---\nbody',
      ).name,
      'Helper',
    );
    // What Share writes is read without YAML, at any length and whatever its
    // description holds (brackets that as YAML flow would nest 40,000 deep).
    for (final description in [
      List.filled(40000, 'word').join(' '),
      '${'[' * 40000} &a *b ? ${'{' * 40000}',
    ]) {
      final watch = Stopwatch()..start();
      final shared = SkillMarkdown.parse(
        SkillMarkdown.encode(
          Skill(id: 's', name: 'Helper', description: description),
        ),
      );
      expect((shared.name, shared.description), ('Helper', description));
      expect(watch.elapsedMilliseconds, lessThan(2000));
    }
  });

  test('a hand-written SKILL.md with no [ or { reads at any length', () {
    // A 20,000-character `|` description with a license line, as a
    // SKILL.md is written by hand (not Share's form).
    final lines = [
      for (var i = 0; i < 600; i++) 'Line $i of a long description here.',
    ];
    final imported = AgentImportDocument.parse(
      '---\nname: Long\ndescription: |\n'
      '${[for (final l in lines) '  $l'].join('\n')}\n'
      'license: MIT\n---\n# Body',
      fileName: 'SKILL.md',
    );
    final skill = AgentSchema.parseSkill(imported.document).toSkill(id: 's');
    expect(skill.description, lines.join(' '));
    expect(skill.description.length, greaterThan(20000));
    expect(imported.unknownKeys, ['license']);
    expect(
      const AgentChecker()
          .check(
            imported.document,
            const CheckContext(agents: {}, skills: {}),
            CheckMode.import,
          )
          .errors,
      isEmpty,
    );

    // 1 MB of block-indented YAML (mappings 30 deep, over and over) parses
    // in linear time: measured 0.28 s per MB in debug (0.5 s for 2 MB, 1.0 s
    // for 4 MB), so 1 MB well within 3 s.
    final nested = [
      for (var j = 0; j < 1024; j++)
        for (var i = 0; i < 30; i++) '${'  ' * i}k${j}_$i:',
    ].join('\n');
    expect(nested.length, greaterThan(1000000));
    var watch = Stopwatch()..start();
    expect(
      SkillMarkdown.parse('---\nname: Deep\n$nested\n---\nbody').name,
      'Deep',
    );
    expect(watch.elapsedMilliseconds, lessThan(3000));
    // Deeper than 32 levels is refused at once, however long.
    final stairs = [for (var i = 0; i < 40; i++) '${' ' * i}k$i:'].join('\n');
    watch = Stopwatch()..start();
    expect(
      () => SkillMarkdown.parse(
        '---\nname: A\n$stairs ${'v ' * 500000}\n---\nbody',
      ),
      throwsFormatException,
    );
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  group('skill Instructions paste boundary', () {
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

    Future<Finder> editor(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const SkillEditorScreen()),
      );
      await tester.pumpAndSettle();
      return find.byKey(const ValueKey('skill-markdown-source'));
    }

    for (final quote in ['"', "'"]) {
      testWidgets('REG159 $quote bypass paste stays raw and rejects quickly', (
        tester,
      ) async {
        final source = await editor(tester);
        final raw = quoteBypass(quote);
        final watch = Stopwatch()..start();
        await tester.enterText(source, raw);
        expect(watch.elapsedMilliseconds, lessThan(2000));
        await tester.pump();
        expect(tester.widget<TextField>(source).controller!.text, raw);
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        expect(fields[0].controller!.text, isEmpty);
        expect(fields[1].controller!.text, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    for (final (value, expected) in benignDescriptions) {
      testWidgets('REG160 $value paste normalizes ordinary metadata', (
        tester,
      ) async {
        final source = await editor(tester);
        await tester.enterText(
          source,
          '---\nname: Helper\ndescription: $value\n---\n# Body',
        );
        await tester.pump();
        expect(tester.widget<TextField>(source).controller!.text, '# Body');
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        expect(fields[0].controller!.text, 'Helper');
        expect(fields[1].controller!.text, expected);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('AGT28 edits under a rejected 8 KB header skip its re-parse', (
      tester,
    ) async {
      final source = await editor(tester);
      const prefix = 'name: probe\nother: ';
      final raw = '---\n$prefix${'[' * (8188 - prefix.length)}\n---\n# Body';
      await tester.enterText(source, raw);
      await tester.pump();
      expect(tester.widget<TextField>(source).controller!.text, raw);
      var text = raw;
      final watch = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        text += 'x';
        await tester.enterText(source, text);
      }
      // Parsing this header takes about 0.4 s; ten keystrokes in the body
      // must not pay it again each time.
      expect(watch.elapsedMilliseconds, lessThan(2000));
      expect(tester.widget<TextField>(source).controller!.text, text);
      // A corrected header is still read at once.
      await tester.enterText(source, '---\nname: Fixed\n---\n# Body');
      await tester.pump();
      expect(tester.widget<TextField>(source).controller!.text, '# Body');
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .first
            .controller!
            .text,
        'Fixed',
      );
    });
  });
}
