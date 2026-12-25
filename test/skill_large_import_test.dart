import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/agents/skill_markdown.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A large skill file must not stop Buddy: its front matter is parsed off
/// the UI isolate, the import preview walks its text once, and a row lays
/// out only the head of a long description. A description itself is capped
/// at 65,536 characters (owner, 2026-11-15); a file stays large through
/// other front-matter keys and its instructions.
void main() {
  String words(int length) =>
      ('word ' * (length ~/ 5 + 1)).substring(0, length).trim();

  /// A hand-written SKILL.md with [frontMatter] code units of front matter,
  /// most of it an unknown `notes:` key as one plain line (YAML's slowest
  /// common form, ≈ 0.45 s/MB in debug), and [body] characters of Markdown.
  String skillFile({required int frontMatter, int body = 10}) {
    const head = 'name: Huge\ndescription: A large skill.\nnotes: ';
    return '---\n$head${words(frontMatter - head.length - 1)}\n---\n'
        '# Body\n${words(body)}\n';
  }

  /// How often a 1 ms timer on this isolate fires while [work] runs: none
  /// when [work] holds the isolate.
  Future<(T, int)> ticksDuring<T>(Future<T> Function() work) async {
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => ticks++,
    );
    try {
      final result = await work();
      return (result, ticks);
    } finally {
      timer.cancel();
    }
  }

  test('a 20 MB front matter is parsed off the UI isolate', () async {
    final text = skillFile(frontMatter: 20 * 1024 * 1024);
    final watch = Stopwatch()..start();
    final (imported, ticks) = await ticksDuring(
      () => AgentImportDocument.parseInBackground(text, fileName: 'SKILL.md'),
    );
    final skill = AgentSchema.parseSkill(imported.document).toSkill(id: '');
    expect(skill.name, 'Huge');
    expect(imported.unknownKeys, ['notes']);
    // The parse took seconds; the UI isolate's timer kept firing through it.
    expect(
      ticks,
      greaterThan(watch.elapsedMilliseconds ~/ 10),
      reason: '$ticks',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  test("the skill editor's import reads a large file off the UI isolate too, "
      'and refuses a bad header as before', () async {
    final (parsed, ticks) = await ticksDuring(
      () => SkillMarkdown.parseInBackground(
        skillFile(frontMatter: 4 * 1024 * 1024),
      ),
    );
    expect(parsed.name, 'Huge');
    expect(ticks, greaterThan(10));
    // An anchor in a large front matter: the same FormatException.
    await expectLater(
      SkillMarkdown.parseInBackground(
        '---\nname: &a x\nnotes: ${'w ' * 600000}\n---\nbody',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'a 20 MB description is refused with the length message, at once',
    () async {
      final imported = await AgentImportDocument.parseInBackground(
        '---\nname: Huge\ndescription: ${words(20 * 1024 * 1024)}\n---\nbody',
        fileName: 'SKILL.md',
      );
      final watch = Stopwatch()..start();
      final errors = const AgentChecker()
          .check(
            imported.document,
            const CheckContext(agents: {}, skills: {}),
            CheckMode.import,
          )
          .errors;
      expect(
        [for (final e in errors) '${e.path}: ${e.message}'],
        ['description: At most 65536 characters, please.'],
      );
      expect(watch.elapsedMilliseconds, lessThan(200));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets('a 20 MB skill file imports with no frame over 200 ms beyond '
      'twice an idle one', (tester) async {
    late Directory dir;
    late AppDatabase db;
    late ProviderContainer c;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('huge-skill');
      // On its own isolate, as the app's database is (drift_flutter).
      db = AppDatabase(
        NativeDatabase.createInBackground(File('${dir.path}/buddy.sqlite')),
      );
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      await File('${dir.path}/SKILL.md').writeAsString(
        skillFile(frontMatter: 10 * 1024 * 1024, body: 9 * 1024 * 1024),
      );
    });
    addTearDown(() async {
      c.dispose();
      await db.close();
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Consumer(
          builder: (context, ref, _) => ElevatedButton(
            onPressed: () => importAgentOrSkill(
              context,
              ref,
              incomingPath: '${dir.path}/SKILL.md',
            ),
            child: const Text('Import huge'),
          ),
        ),
        scaffold: true,
      ),
    );

    // The longest stretch the UI isolate is held: every frame (a pump) and
    // every turn of the real event loop, timed by a 1 ms timer's gaps. On a
    // loaded machine every gap stretches, Buddy's or not (IMP-24: up to
    // 300 ms with the test on 2 cores beside three busy loops, 140 ms
    // without), so the import may hold it 200 ms plus twice the longest gap
    // of the same loop while nothing runs, measured before and after it
    // (10-70 ms, 20-130 ms loaded). A parse on the UI isolate holds it for
    // seconds (1.8 s here).
    var longest = 0;
    var last = DateTime.now();
    late Timer timer;
    await tester.runAsync(() async {
      timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
        final now = DateTime.now();
        final gap = now.difference(last).inMilliseconds;
        if (gap > longest) longest = gap;
        last = now;
      });
    });
    addTearDown(() => timer.cancel());
    Future<void> frame() async {
      final watch = Stopwatch()..start();
      await tester.pump();
      if (watch.elapsedMilliseconds > longest) {
        longest = watch.elapsedMilliseconds;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 3000 && !done(); i++) {
        await frame();
      }
      expect(done(), isTrue);
    }

    /// The longest gap while [work] runs.
    Future<int> longestDuring(Future<void> Function() work) async {
      longest = 0;
      last = DateTime.now();
      await work();
      return longest;
    }

    Future<void> idle() async {
      for (var i = 0; i < 200; i++) {
        await frame();
      }
    }

    final idleBefore = await longestDuring(idle);
    final importing = await longestDuring(() async {
      await tester.tap(find.text('Import huge'));
      await until(() => find.byType(Dialog).evaluate().isNotEmpty);
      for (var i = 0; i < 5; i++) {
        await frame();
      }
      final l10n = lookupAppLocalizations(const Locale('en'));
      final action = find.widgetWithText(FilledButton, l10n.importAction);
      expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
      await tester.tap(action);
      await until(() => find.byType(Dialog).evaluate().isEmpty);
    });
    final idleAfter = await longestDuring(idle);
    final skills = (await tester.runAsync(
      () => c.read(agentRepoProvider).allSkills(),
    ))!;
    expect(skills.single.name, 'Huge');
    expect(skills.single.instructions.length, greaterThan(9000000));
    final idleLongest = max(idleBefore, idleAfter);
    expect(
      importing,
      lessThan(200 + 2 * idleLongest),
      reason:
          'longest frame $importing ms; idle $idleBefore ms before, '
          '$idleAfter ms after',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  Future<(String, int)> row(WidgetTester tester, String description) async {
    final watch = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListTile(
            title: const Text('Huge'),
            subtitle: TailKeptText(lead: description, tail: 'Used by 1 agent'),
          ),
        ),
      ),
    );
    final ms = watch.elapsedMilliseconds;
    final drawn = tester
        .widget<Text>(
          find.descendant(
            of: find.byType(TailKeptText),
            matching: find.byType(Text),
          ),
        )
        .data!;
    return (drawn.replaceAll('\u2060', ''), ms);
  }

  testWidgets('a row with the longest description builds in under 50 ms (or '
      'five short rows on a slow machine) and cuts it as it cuts its first '
      '1,000 characters', (tester) async {
    final head = List.filled(200, 'Rewrite AI-sounding text.').join(' ');
    final longest = '$head ${words(AgentChecker.maxSkillDescriptionLength)}'
        .substring(0, AgentChecker.maxSkillDescriptionLength);
    // Warm up the engine so the timing is the row's own (a first pump takes
    // ~300 ms, a third ~8 ms; a 5 MB row then took 15 ms, 6.3 s before; the
    // longest description laid out whole takes ~90 ms, cut ~13 ms).
    for (var i = 0; i < 3; i++) {
      await row(tester, 'short $i');
    }
    final (_, shortBefore) = await row(tester, 'short');
    final (drawn, ms) = await row(tester, longest);
    final (_, shortAfter) = await row(tester, 'short again');
    // A loaded machine slows every row alike (IMP-24), so the bound grows
    // with a short row's time, measured before and after.
    final short = max(shortBefore, shortAfter);
    expect(
      ms,
      lessThan(max(50, 5 * short)),
      reason: '$ms ms; a short row $shortBefore ms before, $shortAfter after',
    );
    expect(drawn, endsWith('…\u00a0· Used\u00a0by\u00a01\u00a0agent'));
    // Two lines never reach past the first 1,000 characters: the cut is the
    // same as for a description of only those.
    final (sameHead, _) = await row(tester, TailKeptText.shownHead(longest));
    expect(drawn, sameHead);
    expect(TailKeptText.shownHead(longest).length, TailKeptText.maxShown);
  });
}
