import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// AGT-59.3 A (owner, 2026-11-30): importing an agent whose model this
/// device lacks said "…so the agent will use the chat's model" for a Draw
/// agent too, which never uses a chat model: it keeps the image model Draw
/// has. A Draw agent's preview says so in Draw's words; a Chat agent's
/// sentence stays; the checker's own English warning follows the split.
void main() {
  // Drawn as a phone draws it, for the lines a model's name falls on.
  setUpAll(loadRealFonts);
  const missing = 'vision-x9';

  Map<String, Object?> agentDoc(String surface) => {
    'format': AgentSchema.agentFormat,
    'agent': {
      'identity': {'name': 'Poster maker'},
      'instructions': 'Bold posters.',
      'surface': surface,
      'model': {'name': missing},
    },
  };

  group("the checker's own warning", () {
    const checker = AgentChecker();
    const ctx = CheckContext(agents: {}, skills: {}, modelNames: {'gpt-4o'});
    for (final (surface, message) in [
      (
        'draw',
        'You have no model named "$missing". Draw keeps the image model it '
            'has.',
      ),
      (
        'chat',
        'You have no model named "$missing". The agent will use the chat\'s '
            'model.',
      ),
    ]) {
      test('a $surface agent', () {
        final result = checker.check(agentDoc(surface), ctx, CheckMode.import);
        expect(result.errors, isEmpty);
        expect(result.warnings.single.path, 'agent.model');
        expect(result.warnings.single.message, message);
      });
    }
  });

  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));
    for (final (surface, expected, other) in [
      (
        'draw',
        l10n.importModelMissingDraw(missing),
        l10n.importModelMissing(missing),
      ),
      (
        'chat',
        l10n.importModelMissing(missing),
        l10n.importModelMissingDraw(missing),
      ),
    ]) {
      testWidgets('$lang: the import preview of a $surface agent whose model '
          'is missing says what happens instead', (tester) async {
        await openPreview(
          tester,
          lang: lang,
          surface: surface,
          model: missing,
          line: expected,
        );
        expect(find.text(other), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  // A model's name never breaks inside itself: a page writer saw
  // "gpt-image-2" broken at its hyphen ("gpt-" / "image-2") in a Draw
  // agent's preview, 2026-12-01. It is kept whole wherever it fits a line
  // with its quotes and the stop after it, as a Settings path is: at every
  // width and text size, in English and Chinese, a Draw or a Chat agent's
  // sentence.
  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));
    for (final surface in ['draw', 'chat']) {
      testWidgets('$lang: a $surface agent\'s model name is never broken at '
          'its hyphen', (tester) async {
        const name = 'gpt-image-2';
        final line = surface == 'draw'
            ? l10n.importModelMissingDraw(name)
            : l10n.importModelMissing(name);
        await openPreview(
          tester,
          lang: lang,
          surface: surface,
          model: name,
          line: line,
        );
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final scale in const [1.0, 1.5, 2.0]) {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          var checked = 0;
          // Every 2 px up to where the dialog stops growing (520 px).
          for (var width = 300.0; width <= 620; width += 2) {
            tester.view.physicalSize = Size(width, 1600);
            await tester.pump();
            if (!quotedFits(paragraphOf(tester, line), line, name)) continue;
            checked++;
            expect(
              drawnOnOneLine(tester, line, name),
              isTrue,
              reason: '$width px at ×$scale',
            );
          }
          expect(checked, greaterThan(0), reason: '×$scale');
        }
        await tester.pumpWidget(const SizedBox());
      });
    }

    // Wider than a line: drawn as written, breaking between its parts,
    // never inside one, as before.
    testWidgets('$lang: a name wider than a line is drawn as written', (
      tester,
    ) async {
      const name =
          'accounts/fireworks/models/black-forest-labs-flux-1-1-pro-ultra-'
          'raw-preview';
      final line = l10n.importModelMissingDraw(name);
      await openPreview(
        tester,
        lang: lang,
        surface: 'draw',
        model: name,
        line: line,
      );
      for (final width in const <double>[320, 390]) {
        tester.view.physicalSize = Size(width, 1600);
        await tester.pump();
        expect(
          paragraphOf(
            tester,
            line,
          ).text.toPlainText(includeSemanticsLabels: false),
          line,
        );
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}

/// Opens Import on a [surface] agent pinning [model], in [lang], and waits
/// for the preview's line [line].
Future<void> openPreview(
  WidgetTester tester, {
  required String lang,
  required String surface,
  required String model,
  required String line,
}) async {
  late AppDatabase db;
  late ProviderContainer c;
  late Directory temp;
  late String path;
  await tester.runAsync(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    temp = await Directory.systemTemp.createTemp('agent-draw-model-');
    path = '${temp.path}/poster.bs';
    await File(path).writeAsString(
      '{"format":"buddy.agent/1","agent":{'
      '"identity":{"name":"Poster maker"},'
      '"instructions":"Bold posters.",'
      '"surface":"$surface",'
      '"model":{"name":"$model"}}}',
    );
  });
  addTearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    await temp.delete(recursive: true);
  });
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nProviderHost(
      c,
      locale: Locale(lang),
      Consumer(
        builder: (context, ref, _) => Scaffold(
          body: TextButton(
            onPressed: () =>
                importAgentOrSkill(context, ref, incomingPath: path),
            child: const Text('Open import'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open import'));
  final shown = find.text(line);
  for (var i = 0; i < 600 && shown.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(shown, findsOneWidget);
}

/// The paragraph that draws [line] (a screen reader and a finder read it as
/// written, whatever joiners it is drawn with).
RenderParagraph paragraphOf(WidgetTester tester, String line) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(line), matching: find.byType(RichText)),
    );

/// Whether [name] in [line], with the quote before it and the quote and
/// stop after it, fits one line of [paragraph].
bool quotedFits(RenderParagraph paragraph, String line, String name) {
  var start = line.indexOf(name);
  var end = start + name.length;
  if (start > 0 && '"“'.contains(line[start - 1])) start--;
  while (end < line.length && '"”,，'.contains(line[end])) {
    end++;
  }
  final painter = TextPainter(
    text: TextSpan(
      text: line.substring(start, end),
      style: paragraph.text.style,
    ),
    textDirection: TextDirection.ltr,
    textScaler: paragraph.textScaler,
  )..layout();
  final fits = painter.width <= paragraph.constraints.maxWidth;
  painter.dispose();
  return fits;
}

/// Whether [name]'s characters share a line where [line] is drawn.
bool drawnOnOneLine(WidgetTester tester, String line, String name) {
  final paragraph = paragraphOf(tester, line);
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  // Where each written character is drawn: a joiner adds none.
  final at = [
    for (var i = 0; i < drawn.length; i++)
      if (drawn[i] != '\u2060' && drawn[i] != '\u200b') i,
  ];
  final written = String.fromCharCodes([
    for (final i in at) drawn.codeUnitAt(i),
  ]).replaceAll('\u00a0', ' ');
  expect(written, line, reason: 'only joiners are added');
  final start = line.indexOf(name);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: at[start],
      extentOffset: at[start + name.length - 1] + 1,
    ),
  );
  return {for (final box in boxes) box.top.round()}.length == 1;
}
