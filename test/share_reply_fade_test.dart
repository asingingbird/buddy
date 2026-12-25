import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// CHAT-35 line 1 (owner, 2026-11-13, A: fade only a reply that is cut off):
/// the share screen fades a reply only when something it draws ends below
/// the 150 px cut. A reply laid out past the cut whose drawn content all
/// shows is drawn in full colour, whatever empty space lies under it inside
/// the clamp: the markdown's 8 px block gap, a list item's 4 px margin and
/// the line its items sit on, the rest of a line's box under its glyphs. One
/// whose last line's glyphs end 2 to 3 px below the cut still fades into it,
/// and so does one whose text all shows while a box drawn in it runs past
/// the cut (a code block's panel, a table's last row and border, an image
/// chip's outline, a heading's rule, a `---` rule, a formula's radical,
/// brace or rule). English and Chinese text, en and zh locales, light and
/// dark; Roboto and Noto Sans CJK SC (support/real_fonts.dart) and the KaTeX
/// fonts, a phone's status and gesture bars as view padding, at 390×844.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
    await _loadMathFonts();
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  ThemeData theme({required bool dark}) {
    final t = dark ? AppTheme.dark() : AppTheme.light();
    return t.copyWith(
      textTheme: t.textTheme.apply(
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Sans CJK SC'],
      ),
    );
  }

  final cutFade = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_CutFade',
  );

  /// Replies whose text all shows, with the text on their last line and
  /// where its glyphs end at 390×844, each laid out past the cut and drawn
  /// faded at `75a34cae` or `7aee1b66`. [reference], when given, is a reply
  /// with the same last text high above the cut, for text not drawn in the
  /// prompt's colour.
  const shown = <(String, String, String?)>[
    // 141.5
    ('Sure.\n\n- one\n- two\n- three\n- four', 'four', null),
    // 138.5
    (
      'Paragraph 0 here.\n\nParagraph 1 here.\n\nParagraph 2 here.\n\n'
          '- item 0',
      'item 0',
      null,
    ),
    // 146.2
    (
      'Line 0  \nLine 1  \nLine 2  \nLine 3  \nLine 4  \nLine 5  \nLine 6',
      'Line 6',
      null,
    ),
    // 146.5, faded at 7aee1b66: its list item's margin under its text.
    (
      'Line 0  \nLine 1  \nLine 2  \nLine 3  \nLine 4\n\n- item 0',
      'item 0',
      null,
    ),
    // 144.5, its box 146.3 and its checkbox 146.4: a task list.
    (
      'Line 0\n\n- [ ] item 0\n- [ ] item 1\n- [ ] item 2\n- [ ] item 3',
      'item 3',
      null,
    ),
    // 147.1, its box 148.3: Chinese list text, its line taller than
    // English.
    ('第0段在这里。\n\n- 项目0\n- 项目1\n- 项目2\n- 项目3', '项目3', null),
    // 149.2: its line's box ends at 151, past the cut, its glyphs above it.
    ('## Heading\n\nText 0.  \nLine 1  \nLine 2  \nLine 3', 'Line 3', null),
    // 128.2: a code block, its panel ending at 144.1, above the cut.
    ('Paragraph 0 here.\n\n```\nx = 0\n```', 'x = 0', '```\nx = 0\n```'),
  ];

  /// Replies whose last line of text is cut by a few pixels (its glyphs end
  /// 2 to 3 px below the cut), with the text on that line.
  const cut = [
    // 152.5
    (
      'Paragraph 0 here.\n\nParagraph 1 here.\n\n- item 0\n- item 1\n'
          '- item 2',
      'item 2',
    ),
    // 152.5: a task list.
    (
      'Line 0  \nLine 1  \nLine 2  \nLine 3\n\n- [ ] item 0\n- [ ] item 1',
      'item 1',
    ),
    // 153.1: Chinese list text.
    ('第0行  \n第1行  \n第2行  \n第3行  \n第4行\n\n- 项目0', '项目0'),
    // 152.3: a quote.
    (
      'Paragraph 0 here.\n\n> Paragraph 0 here.  \n> Paragraph 1 here.  \n'
          '> Paragraph 2 here.  \n> Paragraph 3 here.  \n> Paragraph 4 here.',
      'Paragraph 4',
    ),
  ];

  /// Replies whose text all shows while a box drawn in them runs past the
  /// cut, with text on their last line and the OS text size: a code block's
  /// panel and bottom border, a table's last row and border, an image chip's
  /// outline, a heading's rule, a `---` rule, and formulas drawn outside
  /// text (a radical's tail, a brace, an array's rule).
  const boxes = [
    ('Paragraph 0 here.\n\n```\nx = 0\nx = 1\n```', 'x = 1', 1.0),
    ('| a | b |\n|---|---|\n| 1 | item 1 |', 'item 1', 2.0),
    (
      '第0行  \n第1行  \n第2行  \n第3行\n\n![pic](https://example.com/p.png)',
      'example.com',
      1.0,
    ),
    ('第0行  \n第1行  \n第2行  \n第3行\n\n## 标题', '标题', 1.0),
    // The rule at 182 to 184, hidden under the cut, the text above it shown.
    (
      'Line 0  \nLine 1  \nLine 2  \nLine 3  \nLine 4  \nLine 5  \nLine 6'
          '\n\n---',
      'Line 6',
      1.0,
    ),
    // Formulas whose boxes end at 153 to 155: a brace, a radical's tail, an
    // array's \hline. (One ending at 150, its \hline drawn above the cut,
    // shows whole and is drawn in full colour.)
    (
      'Line 0  \nLine 1  \nLine 2  \nLine 3  \nLine 4\n\n'
          r'$$\underbrace{a+b+c}$$',
      'Line 4',
      1.0,
    ),
    (
      '## Line H\n\nLine 0  \nLine 1\n\n'
          r'$$\sqrt{x}$$',
      'Line 1',
      1.0,
    ),
    (
      '## Line H\n\nLine 0\n\n'
          r'$$\begin{array}{|c|} a \\ b \\ \hline \end{array}$$',
      'Line 0',
      1.0,
    ),
  ];

  /// Long single paragraphs that run far past the cut, with text on their
  /// first line: 3,000 broken lines, 5,000 words, 20,000 Chinese characters.
  final long = [
    ([for (var i = 0; i < 3000; i++) 'Line $i'].join('  \n'), 'Line 0'),
    ([for (var i = 0; i < 5000; i++) 'word$i'].join(' '), 'word0'),
    (List.filled(10000, '字词').join(), '字词'),
  ];

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final dark in [false, true]) {
      final tag = '${locale.languageCode}, ${dark ? 'dark' : 'light'}';

      /// The share screen with one turn of [reply], drawn: the clamp's top,
      /// the pixels, their row width, and the prompt's ink.
      Future<(double, ByteData, int, double)> share(
        WidgetTester tester,
        String reply,
      ) async {
        const key = ValueKey('share');
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            RepaintBoundary(
              key: key,
              child: SharePage(
                turns: [
                  ShareTurn(
                    messageIds: const {'u1', 'a1'},
                    prompt: 'Remember the milk',
                    reply: reply,
                    model: 'gpt-4o',
                  ),
                ],
                initial: 0,
              ),
            ),
            theme: theme(dark: dark),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final pixels = (await tester.runAsync(() async {
          final shot = await boundary.toImage();
          final bytes = await shot.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          shot.dispose();
          return bytes;
        }))!;
        final width = boundary.size.width.toInt();
        final prompt = ink(
          pixels,
          width,
          line(tester, 'Remember the milk'),
          dark,
        );
        expect(prompt, dark ? greaterThan(235) : lessThan(35));
        return (tester.getRect(cutFade).top, pixels, width, prompt);
      }

      testWidgets('CHAT-35.1: a reply whose text ends just above the 150 px '
          'cut is drawn in full colour ($tag)', (tester) async {
        window(tester);
        for (final (reply, last, reference) in shown) {
          var expected = 0.0;
          if (reference != null) {
            final (_, pixels, width, _) = await share(tester, reference);
            expected = ink(pixels, width, lastLine(tester, last), dark);
          }
          final (top, pixels, width, prompt) = await share(tester, reply);
          expect(
            glyphsEnd(tester, last) - top,
            allOf(greaterThan(125), lessThanOrEqualTo(150)),
            reason: '$last ends inside the clamp',
          );
          expect(
            tester.getSize(cutFade).height,
            greaterThan(150),
            reason: 'the reply is laid out past the cut, empty space below',
          );
          // Before: 'four' no darker than 135 against the prompt's 30 (dark:
          // no brighter than 138 against 246) at 75a34cae; at 7aee1b66
          // 'item 0' under five lines 162 against 30 (dark 110 against 246).
          expect(
            ink(pixels, width, lastLine(tester, last), dark),
            moreOrLessEquals(reference == null ? prompt : expected, epsilon: 6),
            reason: '$last is drawn in full colour',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('CHAT-35.1: a reply whose last line of text is cut by a few '
          'pixels still fades into the cut ($tag)', (tester) async {
        window(tester);
        for (final (reply, last) in cut) {
          final (top, pixels, width, prompt) = await share(tester, reply);
          final block = line(tester, last);
          expect(
            glyphsEnd(tester, last) - top,
            allOf(greaterThanOrEqualTo(151), lessThanOrEqualTo(160)),
            reason: '$last is cut by 1 to 10 px',
          );
          // The last 20 px shown over that paragraph are at least half the
          // background, as a longer cut reply's are.
          final band = Rect.fromLTRB(
            block.left,
            top + 130,
            block.right,
            top + 150,
          );
          final drawn = ink(pixels, width, band, dark);
          expect(
            drawn,
            dark ? lessThan(160) : greaterThan(130),
            reason: '$last fades',
          );
          expect((drawn - prompt).abs(), greaterThan(40), reason: last);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('CHAT-35.1: a reply whose text all shows while a box drawn '
          'in it runs past the cut fades as one cut through its text ($tag)', (
        tester,
      ) async {
        window(tester);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final (reply, last, scale) in boxes) {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          final (top, pixels, width, _) = await share(tester, reply);
          final clamp = tester.getRect(cutFade);
          expect(
            glyphsEnd(tester, last) - top,
            lessThanOrEqualTo(150),
            reason: '$last shows',
          );
          expect(
            clamp.height,
            greaterThan(150),
            reason: '$last: laid out past',
          );
          // The same reply with a paragraph after it, below the cut, so its
          // text is cut: the same 150 px, faded at every build.
          final (_, cutPixels, _, _) = await share(
            tester,
            '$reply\n\nMore text, all of it below the cut.',
          );
          // Before (b2337f22): the band drawn in full colour, the box's edge
          // cut hard.
          expect(
            difference(
              pixels,
              cutPixels,
              width,
              Rect.fromLTRB(clamp.left, top + 110, clamp.right, top + 150),
            ),
            lessThanOrEqualTo(2),
            reason: '$last: the last 40 px shown fade as a cut reply\'s',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('CHAT-35.1: a long paragraph across the cut fades into it '
          '($tag)', (tester) async {
        window(tester);
        for (final (reply, first) in long) {
          final (top, pixels, width, prompt) = await share(tester, reply);
          final block = line(tester, first);
          expect(block.top - top, lessThan(110), reason: 'it starts above');
          expect(block.bottom - top, greaterThan(1000), reason: 'it runs on');
          // The last 20 px shown over it are at least half the background.
          final drawn = ink(
            pixels,
            width,
            Rect.fromLTRB(block.left, top + 130, block.right, top + 150),
            dark,
          );
          expect(
            drawn,
            dark ? lessThan(160) : greaterThan(130),
            reason: '$first… fades',
          );
          expect((drawn - prompt).abs(), greaterThan(40), reason: first);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}

/// Loads flutter_math_fork's KaTeX fonts from the test's asset bundle, so a
/// formula is drawn and sized as on a phone rather than in the test font.
Future<void> _loadMathFonts() async {
  final manifest =
      (jsonDecode(await rootBundle.loadString('FontManifest.json')) as List)
          .cast<Map<String, dynamic>>();
  final families = [
    for (final family in manifest)
      if ((family['family'] as String).startsWith(
        'packages/flutter_math_fork/',
      ))
        family,
  ];
  expect(families, isNotEmpty, reason: 'the KaTeX fonts are bundled');
  for (final family in families) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

/// A phone's 390×844 window under 24 px status and gesture bars.
void window(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(tester.view.reset);
}

/// The box of the text holding [text].
Rect line(WidgetTester tester, String text) =>
    tester.getRect(find.textContaining(text, findRichText: true).last);

/// Where the glyphs of the text holding [text] end: its last line's text
/// boxes, without the space under them.
double glyphsEnd(WidgetTester tester, String text) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.textContaining(text, findRichText: true).last,
  );
  final length = paragraph.text.toPlainText().length;
  return paragraph
      .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: length))
      .map((box) => paragraph.localToGlobal(Offset(0, box.bottom)).dy)
      .reduce((a, b) => a > b ? a : b);
}

/// The 16 px above where the glyphs of the text holding [text] end, on its
/// last line.
Rect lastLine(WidgetTester tester, String text) {
  final box = line(tester, text);
  final end = glyphsEnd(tester, text);
  return Rect.fromLTRB(box.left, end - 16, box.right, end);
}

/// The inkiest grey in [rect]: the darkest pixel on a light page, the
/// brightest on a dark one.
double ink(ByteData pixels, int width, Rect rect, bool dark) {
  var best = dark ? 0.0 : 255.0;
  for (var y = rect.top.floor(); y < rect.bottom.ceil(); y++) {
    for (var x = rect.left.floor(); x < rect.right.ceil(); x++) {
      final o = (y * width + x) * 4;
      final grey =
          (pixels.getUint8(o) +
              pixels.getUint8(o + 1) +
              pixels.getUint8(o + 2)) /
          3;
      best = dark ? (grey > best ? grey : best) : (grey < best ? grey : best);
    }
  }
  return best;
}

/// The largest difference of one colour channel between [a] and [b] in
/// [rect].
int difference(ByteData a, ByteData b, int width, Rect rect) {
  var most = 0;
  for (var y = rect.top.floor(); y < rect.bottom.ceil(); y++) {
    for (var x = rect.left.floor(); x < rect.right.ceil(); x++) {
      for (var c = 0; c < 3; c++) {
        final o = (y * width + x) * 4 + c;
        final d = (a.getUint8(o) - b.getUint8(o)).abs();
        if (d > most) most = d;
      }
    }
  }
  return most;
}
