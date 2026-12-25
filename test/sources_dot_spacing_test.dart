import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The Sources line's dot between two items stands 8 px after the item
/// before it and 8 px before the next, so it no longer reads as part of the
/// licence before it (owner, 2026-11-28, TOOLS-51.1 A); it stays with the
/// item before it, so a wrapped line never starts with it.

/// Each character's glyph box in [paragraph], in global coordinates.
List<Rect> _glyphs(RenderParagraph paragraph) {
  final text = paragraph.text.toPlainText();
  final origin = paragraph.localToGlobal(Offset.zero);
  return [
    for (var i = 0; i < text.length; i++)
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      ))
        box.toRect().shift(origin),
  ];
}

const _weather = [
  SourceAttribution(
    title: 'Open-Meteo',
    url: 'https://open-meteo.com',
    contribution: SourceContribution.forecast,
    licence: 'CC BY 4.0',
    licenceUrl: 'https://creativecommons.org/licenses/by/4.0/',
  ),
  SourceAttribution(
    title: 'Open-Meteo Air Quality',
    url: 'https://open-meteo.com/en/docs/air-quality-api',
    contribution: SourceContribution.modeledAirQuality,
  ),
];

/// Lookup's two citations of an AI answer.
const _citations = [
  SourceAttribution(
    title: 'example.org',
    url: 'https://example.org/a',
    contribution: SourceContribution.citation,
  ),
  SourceAttribution(
    title: 'example.com',
    url: 'https://example.com/b',
    contribution: SourceContribution.citation,
  ),
];

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final width in [390.0, 1280.0]) {
    for (final locale in ['en', 'zh']) {
      for (final (name, sources, before, after) in [
        ('Weather', _weather, '(CC BY 4.0)', 'Open-Meteo Air Quality'),
        ('Lookup', _citations, 'example.org', 'example.com'),
      ]) {
        testWidgets('$name: the dot 8 px from both items at $width px, '
            '$locale', (tester) async {
          tester.view.physicalSize = Size(width, 400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            l10nHost(
              Padding(
                padding: const EdgeInsets.all(16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SourcesSection(sources: sources),
                ),
              ),
              locale: Locale(locale),
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
              scaffold: true,
            ),
          );
          final paragraphs = [
            for (final element
                in find
                    .descendant(
                      of: find.byType(SourcesSection),
                      matching: find.byType(RichText),
                    )
                    .evaluate())
              element.renderObject! as RenderParagraph,
          ];
          String text(RenderParagraph p) => p.text.toPlainText();
          final dot = paragraphs.indexWhere((p) => text(p).trim() == '·');
          expect(dot, greaterThan(0), reason: 'one dot between the items');
          expect(paragraphs.where((p) => text(p).contains('·')), hasLength(1));
          expect(text(paragraphs[dot - 1]), before);
          expect(text(paragraphs[dot + 1]), after);
          final last = _glyphs(paragraphs[dot - 1]).last;
          final mark = _glyphs(paragraphs[dot]).last;
          final next = _glyphs(paragraphs[dot + 1]).first;
          // On one line, with the item before it.
          expect(mark.center.dy, closeTo(last.center.dy, 0.5));
          expect(next.center.dy, closeTo(mark.center.dy, 0.5));
          final gapBefore = mark.left - last.right;
          final gapAfter = next.left - mark.right;
          expect(gapAfter, closeTo(8, 0.5));
          expect(
            gapBefore,
            closeTo(gapAfter, 0.5),
            reason:
                'the dot ${gapBefore.toStringAsFixed(1)} px after "$before" '
                'and ${gapAfter.toStringAsFixed(1)} px before "$after"',
          );
        });
      }
    }
  }

  testWidgets('a wrapped line never starts with the dot', (tester) async {
    tester.view.physicalSize = const Size(200, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        const SourcesSection(sources: _weather),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        scaffold: true,
      ),
    );
    final dot = tester.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is Text && w.data?.trim() == '·'),
    );
    final licence = tester.renderObject<RenderParagraph>(
      find.text('(CC BY 4.0)'),
    );
    final next = tester.renderObject<RenderParagraph>(
      find.text('Open-Meteo Air Quality'),
    );
    final dotBox = _glyphs(dot).last;
    // Too narrow for both items on a line: the second wraps, the dot stays.
    expect(_glyphs(next).first.top, greaterThan(dotBox.bottom));
    expect(dotBox.center.dy, closeTo(_glyphs(licence).last.center.dy, 0.5));
  });
}
