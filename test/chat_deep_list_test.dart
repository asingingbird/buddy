import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// CHAT-51 line 9: a list nested deep enough to leave its text too little
/// room stops indenting, its marker hanging in the column of the item it is
/// nested in, so no row runs past the reply up to the nesting limit; the
/// levels with room are drawn where they were.
void main() {
  String numbered(int depth, {String number = '1'}) => [
    for (var i = 0; i < depth; i++)
      '${' ' * ((number.length + 2) * i)}$number. item $i',
  ].join('\n');
  String bullets(int depth) =>
      [for (var i = 0; i < depth; i++) '${'  ' * i}- item $i'].join('\n');
  String tasks(int depth) =>
      [for (var i = 0; i < depth; i++) '${'  ' * i}- [ ] item $i'].join('\n');

  /// Lists and quotes nested in turn [depth] levels deep, a list first or,
  /// when [quoteFirst], a quote; each level says `item N` before the next
  /// opens.
  String turns(int depth, {bool quoteFirst = false, int at = 0}) {
    if (at == depth) return '';
    final inner = turns(depth, quoteFirst: quoteFirst, at: at + 1).split('\n');
    final quote = at.isEven == quoteFirst;
    if (at == depth - 1) return quote ? '> item $at' : '- item $at';
    if (quote) {
      return '> item $at\n>\n'
          '${inner.map((l) => l.isEmpty ? '>' : '> $l').join('\n')}';
    }
    return '- item $at\n${inner.map((l) => l.isEmpty ? '' : '  $l').join('\n')}';
  }

  /// The errors drawing [data] at [width] raised.
  Future<List<String>> draw(
    WidgetTester tester,
    String data, {
    required double width,
    double fontSize = 16,
  }) async {
    tester.view.physicalSize = Size(width, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final errors = <String>[];
    final reported = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details.exceptionAsString());
    try {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: data, fontSize: fontSize),
            ),
          ),
        ),
      );
      await tester.pump();
    } finally {
      FlutterError.onError = reported;
    }
    return errors;
  }

  /// The text of the item that says `item [depth]`.
  Finder item(int depth) => find.byWidgetPredicate(
    (w) =>
        w is RichText &&
        RegExp(
          r'^\s*item '
          '$depth'
          r'(?![0-9])',
        ).hasMatch(w.text.toPlainText()),
  );

  /// Where the text of the item that says `item [depth]` starts.
  double start(WidgetTester tester, int depth) =>
      tester.getTopLeft(item(depth)).dx;

  /// How wide the text of the item that says `item [depth]` may run.
  double room(WidgetTester tester, int depth) =>
      tester.renderObject<RenderParagraph>(item(depth)).constraints.maxWidth;

  testWidgets('a numbered list nested 10 deep at 390 px and 20 deep at '
      '800 px draw with no overflow', (tester) async {
    expect(await draw(tester, numbered(10), width: 390), isEmpty);
    expect(await draw(tester, numbered(20), width: 800), isEmpty);
  });

  for (final width in [320.0, 390.0, 800.0]) {
    for (final (name, data) in [
      ('numbered', numbered(maxReplyNesting)),
      ('numbered from 10', numbered(maxReplyNesting, number: '10')),
      ('bullet', bullets(maxReplyNesting)),
      ('task', tasks(maxReplyNesting)),
      ('one-line', '${'- ' * maxReplyNesting}deep'),
    ]) {
      testWidgets('a $name list $maxReplyNesting deep at $width px, text '
          '16 and 24, draws with no overflow, every text 6 em wide or '
          'more', (tester) async {
        for (final fontSize in [16.0, 24.0]) {
          expect(
            await draw(tester, data, width: width, fontSize: fontSize),
            isEmpty,
          );
          final texts = find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                RegExp(r'^\s*(item \d+|deep)').hasMatch(w.text.toPlainText()),
          );
          expect(
            texts,
            findsNWidgets(name == 'one-line' ? 1 : maxReplyNesting),
          );
          for (final text in tester.renderObjectList<RenderParagraph>(texts)) {
            expect(
              text.constraints.maxWidth,
              greaterThanOrEqualTo(6 * fontSize),
            );
          }
        }
      });
    }
  }

  testWidgets('the levels with room are drawn where they were; deeper ones '
      'start their text where the level above does, their bullet hanging '
      'before it, and every text keeps 6 em', (tester) async {
    expect(await draw(tester, bullets(maxReplyNesting), width: 390), isEmpty);
    const column = 32.0;
    var hung = 0;
    for (var depth = 0; depth < maxReplyNesting; depth++) {
      expect(
        room(tester, depth),
        greaterThanOrEqualTo(6 * 16),
        reason: 'item $depth',
      );
      if (390 - column * depth >= column + 6 * 16) {
        // As before: one bullet column in for each level.
        expect(start(tester, depth), column * (depth + 1), reason: '$depth');
        continue;
      }
      hung++;
      expect(start(tester, depth), start(tester, depth - 1), reason: '$depth');
    }
    // 9 levels keep their columns at 390 px; the 10th's text would have had
    // 70 px.
    expect(hung, maxReplyNesting - 9);
    // Each item's bullet sits in the column before its text, the hanging
    // ones' too.
    final dots = tester
        .renderObjectList<RenderBox>(
          find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.constraints?.maxWidth == 6 &&
                w.constraints?.maxHeight == 6,
          ),
        )
        .toList();
    expect(dots, hasLength(maxReplyNesting));
    for (var depth = 0; depth < maxReplyNesting; depth++) {
      final dot = MatrixUtils.transformRect(
        dots[depth].getTransformTo(null),
        Offset.zero & dots[depth].size,
      );
      expect(
        dot.center.dx,
        moreOrLessEquals(start(tester, depth) - column / 2),
        reason: 'bullet $depth',
      );
    }
  });

  testWidgets('a numbered list keeps its number columns while its text has '
      'room, then starts its text where the level above does', (tester) async {
    expect(await draw(tester, numbered(maxReplyNesting), width: 390), isEmpty);
    // The number's column: "1." and a bullet's gap after it.
    final column = start(tester, 0);
    var depth = 1;
    for (; 390 - column * depth >= column + 6 * 16; depth++) {
      expect(start(tester, depth), column * (depth + 1), reason: '$depth');
    }
    expect(depth, greaterThan(3));
    for (; depth < maxReplyNesting; depth++) {
      expect(start(tester, depth), start(tester, depth - 1), reason: '$depth');
      expect(room(tester, depth), room(tester, depth - 1), reason: '$depth');
    }
  });

  testWidgets('a list that is not nested in an item never hangs out of the '
      'reply, however narrow', (tester) async {
    await draw(tester, bullets(2), width: 120);
    expect(start(tester, 0), 32);
    expect(start(tester, 1), 32);
    await draw(tester, numbered(2), width: 120);
    expect(start(tester, 0), greaterThan(32));
    expect(start(tester, 1), start(tester, 0));
    await draw(tester, '> ${bullets(2).replaceAll('\n', '\n> ')}', width: 140);
    expect(start(tester, 1), start(tester, 0));
    await draw(tester, '- item 0\n\n  > - item 1', width: 160);
    expect(start(tester, 1), greaterThan(start(tester, 0)));
  });

  // At 390 px lists and quotes nested in turn keep 6 ems for their text 11
  // levels deep (rd5-chat, 2026-11-26), each level drawn a column in: a
  // list's 32 px, a quote's bar and padding, 20 px.
  for (final quoteFirst in [false, true]) {
    testWidgets('lists and quotes nested in turn 11 deep at 390 px draw each '
        'level a column in, every text 6 em wide or more, '
        '${quoteFirst ? 'a quote' : 'a list'} first', (tester) async {
      expect(
        await draw(tester, turns(11, quoteFirst: quoteFirst), width: 390),
        isEmpty,
      );
      var column = 0.0;
      for (var depth = 0; depth < 11; depth++) {
        column += depth.isEven == quoteFirst ? 20 : 32;
        expect(start(tester, depth), column, reason: '$depth');
        expect(room(tester, depth), 390 - column, reason: '$depth');
        expect(room(tester, depth), greaterThanOrEqualTo(6 * 16));
      }
    });
  }

  testWidgets('a list whose deep levels stop indenting copies as it does '
      'where they have room, each level two spaces in', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    // Six levels, the last three of which stop indenting at 250 px.
    Future<String?> copyAll(double width) async {
      copied = null;
      expect(await draw(tester, numbered(6), width: width), isEmpty);
      final gesture = await tester.startGesture(
        tester.getTopLeft(item(0)) + const Offset(1, 6),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }
      return copied;
    }

    final narrow = await copyAll(250);
    // At 250 px the levels from the fourth stop indenting.
    expect(start(tester, 5), start(tester, 2));
    expect(
      narrow,
      [for (var i = 0; i < 6; i++) '${'  ' * i}1. item $i'].join('\n'),
    );
    expect(await copyAll(2400), narrow);
    expect(start(tester, 5), greaterThan(start(tester, 4)));
  });

  /// The reply's list markers in reading order, each bullet's dot, task box
  /// and number: where it is laid out, and whether painting the reply draws
  /// it there.
  List<({Rect rect, bool drawn})> markers(WidgetTester tester) {
    final reply = tester.renderObject<RenderBox>(find.byType(AppMarkdown));
    final canvas = TestRecordingCanvas();
    reply.paint(
      TestRecordingPaintingContext(canvas),
      reply.localToGlobal(Offset.zero),
    );
    // Where each dot, square and text was drawn.
    final drawnAt = [
      for (final call in canvas.invocations)
        switch (call.invocation.memberName) {
          #drawCircle => call.invocation.positionalArguments[0] as Offset,
          #drawRect => (call.invocation.positionalArguments[0] as Rect).center,
          #drawParagraph => call.invocation.positionalArguments[1] as Offset,
          _ => null,
        },
    ].nonNulls.toList();
    bool drawn(Offset at) => drawnAt.any((d) => (d - at).distance < 0.01);
    // A task item's box, an icon's text.
    final boxes = tester
        .renderObjectList<RenderObject>(
          find.descendant(
            of: find.descendant(
              of: find.byType(AppMarkdown),
              matching: find.byType(Icon),
            ),
            matching: find.byType(RichText),
          ),
        )
        .toSet();
    final found = <({Rect rect, bool drawn})>[];
    void visit(RenderObject o) {
      if (o is RenderBox && o.hasSize) {
        final rect = MatrixUtils.transformRect(
          o.getTransformTo(null),
          Offset.zero & o.size,
        );
        if (o is RenderDecoratedBox && o.size == const Size(6, 6)) {
          // A bullet's dot, drawn as a circle or a square about its centre.
          found.add((rect: rect, drawn: drawn(rect.center)));
          return;
        }
        if (o is RenderParagraph &&
            (boxes.contains(o) ||
                RegExp(r'^\d+\.$').hasMatch(o.text.toPlainText()))) {
          found.add((rect: rect, drawn: drawn(rect.topLeft)));
          return;
        }
      }
      o.visitChildren(visit);
    }

    reply.visitChildren(visit);
    return found;
  }

  /// Whether painting the reply draws the [text].
  bool textDrawn(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final reply = tester.renderObject<RenderBox>(find.byType(AppMarkdown));
    final canvas = TestRecordingCanvas();
    reply.paint(
      TestRecordingPaintingContext(canvas),
      reply.localToGlobal(Offset.zero),
    );
    final at = paragraph.localToGlobal(Offset.zero);
    return canvas.invocations.any(
      (call) =>
          call.invocation.memberName == #drawParagraph &&
          (call.invocation.positionalArguments[1] as Offset) == at,
    );
  }

  // CHAT-51.9 markers (owner, 2026-11-26, A): a line that opens with many
  // lists (`- - - text`) draws each level's marker beside the one before
  // while it has room; a level that stops indenting would draw its marker
  // on the marker of the item it opens, and draws none, so the line shows
  // the outermost markers, then the text.
  group('a line that opens with lists', () {
    for (final (name, data, depth) in [
      ('bullets', '${'- ' * 12}the text', 12),
      ('numbers', '${'1. ' * 12}the text', 12),
      ('numbers and bullets', '${'1. - ' * 6}the text', 12),
      ('tasks', '${'- [ ] ' * 12}the text', 12),
      ('bullets 20 deep', '${'- ' * maxReplyNesting}the text', 20),
    ]) {
      for (final width in [320.0, 390.0, 800.0]) {
        testWidgets('of $name at $width px draws no marker on another, the '
            'outermost of those that would meet, then the text', (
          tester,
        ) async {
          for (final fontSize in [16.0, 24.0]) {
            expect(
              await draw(tester, data, width: width, fontSize: fontSize),
              isEmpty,
            );
            final all = markers(tester);
            expect(all, hasLength(depth), reason: '$fontSize');
            final drawn = [
              for (final m in all)
                if (m.drawn) m.rect,
            ];
            for (final (i, a) in drawn.indexed) {
              for (final b in drawn.skip(i + 1)) {
                expect(a.overlaps(b), isFalse, reason: '$fontSize: $a, $b');
              }
            }
            // A marker is left out only where it would be drawn on the
            // marker of the item it opens, so the outermost of those that
            // would meet is drawn, each drawn one beside the one before.
            expect(all.first.drawn, isTrue);
            for (var i = 1; i < depth; i++) {
              expect(
                all[i].drawn,
                !all[i].rect.overlaps(all[i - 1].rect),
                reason: '$fontSize: $i',
              );
            }
            for (var i = 1; i < drawn.length; i++) {
              expect(drawn[i].left, greaterThan(drawn[i - 1].right));
            }
            if (width < 800) {
              expect(drawn.length, lessThan(depth), reason: '$fontSize');
            } else if (depth == 12 && fontSize == 16) {
              // With room for every level.
              expect(drawn, hasLength(depth));
            }
            expect(
              textDrawn(
                tester,
                find.byWidgetPredicate(
                  (w) => w is RichText && w.text.toPlainText() == 'the text',
                ),
              ),
              isTrue,
            );
          }
        });
      }
    }

    for (final width in [320.0, 390.0]) {
      testWidgets('draws at $width px the bullet of each later item of those '
          'lists, on a line of its own', (tester) async {
        // `- - - deep`, then a second item on each level, `item 11` the
        // deepest.
        final data = [
          '${'- ' * 12}deep',
          for (var i = 11; i >= 0; i--) '${'  ' * i}- item $i',
        ].join('\n');
        expect(await draw(tester, data, width: width), isEmpty);
        final all = markers(tester);
        expect(all, hasLength(24));
        expect(all.take(12).where((m) => !m.drawn), isNotEmpty);
        // The later items' bullets, the deepest first.
        for (var i = 11; i >= 0; i--) {
          final bullet = all[12 + 11 - i];
          expect(bullet.drawn, isTrue, reason: '$i');
          expect(bullet.rect.center.dx, start(tester, i) - 16, reason: '$i');
        }
        final drawn = [
          for (final m in all)
            if (m.drawn) m.rect,
        ];
        for (final (i, a) in drawn.indexed) {
          for (final b in drawn.skip(i + 1)) {
            expect(a.overlaps(b), isFalse, reason: '$a, $b');
          }
        }
      });
    }

    for (final (name, data) in [
      ('numbered', numbered(12)),
      ('bulleted', bullets(12)),
      ('task', tasks(12)),
      ('numbered', numbered(maxReplyNesting)),
      ('bulleted', bullets(maxReplyNesting)),
    ]) {
      final depth = '\n'.allMatches(data).length + 1;
      for (final width in [320.0, 390.0, 800.0]) {
        testWidgets('leaves a $name list $depth deep at $width px as it was: '
            'every marker drawn where it is laid out, in the column before '
            'its text', (tester) async {
          expect(await draw(tester, data, width: width), isEmpty);
          final all = markers(tester);
          expect(all, hasLength(depth));
          for (var level = 0; level < depth; level++) {
            final marker = all[level].rect;
            final text = start(tester, level);
            expect(all[level].drawn, isTrue, reason: '$level');
            expect(textDrawn(tester, item(level)), isTrue, reason: '$level');
            switch (name) {
              case 'numbered':
                // The number ends a bullet's 13 px gap before the text.
                expect(marker.right, moreOrLessEquals(text - 13));
              case 'bulleted':
                expect(marker.center.dx, moreOrLessEquals(text - 16));
              default:
                expect(marker.right, lessThanOrEqualTo(text));
                expect(marker.left, greaterThanOrEqualTo(text - 32));
            }
          }
        });
      }
    }

    testWidgets('copies each level\'s marker where some are not drawn', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      expect(
        await draw(
          tester,
          'Intro.\n\n${'- ' * 12}far\n\n${'1. ' * 12}far\n\nEnd.',
          width: 390,
        ),
        isEmpty,
      );
      final gesture = await tester.startGesture(
        tester.getTopLeft(find.text('Intro.')) + const Offset(1, 6),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }
      expect(copied, 'Intro.\n${'• ' * 12}far\n${'1. ' * 12}far\nEnd.');
      // At 390 px the deepest levels stop indenting, their markers laid out
      // on the one before.
      final all = markers(tester);
      expect(
        all.where((m) => all.any((o) => o != m && o.rect.overlaps(m.rect))),
        isNotEmpty,
      );
    });
  });

  // CHAT-51.9 mixed depths (owner, 2026-11-26, A): past the 6-em point a
  // quote nested in a quote or a list item stops indenting too, its bar in
  // the room left of the level above's text, and a list in a quote hangs its
  // markers into the room left of the quote's text. Lists and quotes nested
  // in turn ran out of room from the 12th level and drew nothing past the
  // 15th; quotes alone, from the 17th.
  group('lists and quotes nested deep', () {
    /// [depth] quotes, each in the one before, each saying `item N` before
    /// the next opens.
    String quotes(int depth) => [
      for (var i = 0; i < depth; i++) ...[
        if (i > 0) '${'> ' * i}>',
        '${'> ' * (i + 1)}item $i',
      ],
    ].join('\n');

    /// The quotes' bars as painting the reply draws them, in reading order.
    List<Rect> bars(WidgetTester tester) {
      final reply = tester.renderObject<RenderBox>(find.byType(AppMarkdown));
      final canvas = TestRecordingCanvas();
      reply.paint(
        TestRecordingPaintingContext(canvas),
        reply.localToGlobal(Offset.zero),
      );
      return [
        for (final call in canvas.invocations)
          if (call.invocation.memberName == #drawPath)
            (call.invocation.positionalArguments[0] as Path).getBounds(),
      ];
    }

    for (final quoteFirst in [false, true]) {
      for (final width in [320.0, 390.0]) {
        testWidgets('in turn $maxReplyNesting deep at $width px draw with no '
            'overflow, every text 6 em wide or more, '
            '${quoteFirst ? 'a quote' : 'a list'} first', (tester) async {
          expect(
            await draw(
              tester,
              turns(maxReplyNesting, quoteFirst: quoteFirst),
              width: width,
            ),
            isEmpty,
          );
          for (var depth = 0; depth < maxReplyNesting; depth++) {
            expect(
              room(tester, depth),
              greaterThanOrEqualTo(6 * 16),
              reason: '$depth',
            );
          }
        });
      }
    }

    testWidgets('quotes nested $maxReplyNesting deep at 390 px keep 6 em for '
        'their text', (tester) async {
      expect(await draw(tester, quotes(maxReplyNesting), width: 390), isEmpty);
      for (var depth = 0; depth < maxReplyNesting; depth++) {
        expect(
          room(tester, depth),
          greaterThanOrEqualTo(6 * 16),
          reason: '$depth',
        );
      }
    });

    testWidgets('quotes keep their places while their text has room, then '
        'start it where the quote above does, the bar drawn over that '
        'quote\'s', (tester) async {
      expect(await draw(tester, quotes(maxReplyNesting), width: 390), isEmpty);
      final drawn = bars(tester);
      expect(drawn, hasLength(maxReplyNesting));
      var depth = 0;
      // As before: each quote 20 px in, its bar at its start.
      for (; 390 - 20.0 * depth >= 20 + 6 * 16; depth++) {
        expect(start(tester, depth), 20.0 * (depth + 1), reason: '$depth');
        expect(drawn[depth].left, 20.0 * depth, reason: '$depth');
        expect(drawn[depth].width, 4);
      }
      expect(depth, 14);
      for (; depth < maxReplyNesting; depth++) {
        expect(start(tester, depth), start(tester, depth - 1));
        expect(room(tester, depth), room(tester, depth - 1));
        expect(drawn[depth].left, drawn[depth - 1].left, reason: '$depth');
      }
    });

    testWidgets('a quote in a list item stops indenting with its bar at the '
        'start of the item\'s bullet column, and a list in a quote hangs its '
        'bullet clear of the bar', (tester) async {
      // A reply on a 390 px phone.
      expect(await draw(tester, turns(maxReplyNesting), width: 358), isEmpty);
      final drawn = bars(tester);
      final dots = markers(tester).map((m) => m.rect).toList();
      expect(drawn, hasLength(maxReplyNesting ~/ 2));
      expect(dots, hasLength(maxReplyNesting ~/ 2));
      // Levels 0 to 9 as before: a list's 32 px, a quote's 20 px.
      var column = 0.0;
      for (var depth = 0; depth < 10; depth++) {
        column += depth.isEven ? 32 : 20;
        expect(start(tester, depth), column, reason: '$depth');
      }
      // Level 10, a list in a quote that still indents, hangs 20 px into it,
      // its bullet clear of the quote's bar.
      expect(start(tester, 10), start(tester, 9) - 20 + 32);
      expect(dots[5].left, greaterThan(drawn[4].right));
      // Level 11, a quote in that item, stops indenting, its bar at the
      // start of the item's bullet column; every level under it starts its
      // text there too, the bullets in that column and the bars at its
      // start.
      for (var depth = 11; depth < maxReplyNesting; depth++) {
        expect(start(tester, depth), start(tester, 10), reason: '$depth');
      }
      for (var level = 5; level < maxReplyNesting ~/ 2; level++) {
        expect(drawn[level].left, start(tester, 10) - 32, reason: '$level');
        expect(dots[level].center.dx, start(tester, 10) - 16);
        expect(dots[level].left, greaterThan(drawn[level].right));
      }
    });

    testWidgets('bulleted lists and quotes in turn draw no bullet on a '
        'quote\'s bar', (tester) async {
      for (final width in [320.0, 358.0, 390.0]) {
        expect(
          await draw(tester, turns(maxReplyNesting), width: width),
          isEmpty,
        );
        final drawn = bars(tester);
        final all = markers(tester);
        expect(drawn, hasLength(maxReplyNesting ~/ 2));
        expect(all, hasLength(maxReplyNesting ~/ 2));
        for (final m in all) {
          expect(m.drawn, isTrue);
          for (final bar in drawn) {
            expect(m.rect.overlaps(bar), isFalse, reason: '$width: $m');
          }
        }
        expect(textDrawn(tester, item(maxReplyNesting - 1)), isTrue);
      }
    });

    testWidgets('a line that opens with lists and quotes in turn draws '
        'every bullet, each a line below the one before, then the text', (
      tester,
    ) async {
      // `- > - > - > text`, 20 levels: each quote starts its own line, a
      // margin and padding below the bullet of the item it opens.
      final data = '${'- > ' * (maxReplyNesting ~/ 2 - 1)}- > text';
      for (final width in [320.0, 390.0, 800.0]) {
        expect(await draw(tester, data, width: width), isEmpty);
        final all = markers(tester);
        expect(all, hasLength(maxReplyNesting ~/ 2));
        for (var i = 1; i < all.length; i++) {
          expect(all[i].drawn, isTrue, reason: '$width: $i');
          expect(all[i].rect.top, greaterThan(all[i - 1].rect.bottom));
        }
        final text = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'text',
        );
        expect(
          tester.renderObject<RenderParagraph>(text).constraints.maxWidth,
          greaterThanOrEqualTo(5 * 16),
        );
        expect(textDrawn(tester, text), isTrue);
      }
    });

    testWidgets('a quote not nested in a quote or a list item keeps its '
        'indent, however narrow', (tester) async {
      expect(await draw(tester, quotes(2), width: 100), isEmpty);
      expect(start(tester, 0), 20);
      expect(bars(tester).first.left, 0);
      // The quote in it has no room to stop indenting into but its bar's.
      expect(start(tester, 1), 20);
      expect(bars(tester).last.left, 0);
    });

    testWidgets('a reply that nests a little is laid out as before', (
      tester,
    ) async {
      const reply =
          '1. item 0\n'
          '   > item 1\n'
          '   >\n'
          '   > - item 2\n'
          '   > - item 3\n'
          '2. item 4\n\n'
          '> item 5\n'
          '>\n'
          '> - item 6\n'
          '>   > item 7\n'
          '> - item 8\n';
      for (final width in [320.0, 390.0]) {
        expect(await draw(tester, reply, width: width), isEmpty);
        // The number's column: "1." and a bullet's gap after it.
        final number = start(tester, 0);
        for (final (depth, at) in [
          (1, number + 20),
          (2, number + 20 + 32),
          (3, number + 20 + 32),
          (4, number),
          (5, 20.0),
          (6, 20.0 + 32),
          (7, 20.0 + 32 + 20),
          (8, 20.0 + 32),
        ]) {
          expect(start(tester, depth), at, reason: '$width: $depth');
          expect(room(tester, depth), width - at, reason: '$width: $depth');
        }
        expect(bars(tester).map((b) => b.left), [number, 0, 52]);
      }
    });
  });

  testWidgets('a list nested a few levels deep at 390 px is laid out as '
      'before', (tester) async {
    expect(await draw(tester, numbered(5), width: 390), isEmpty);
    // The number's column: "1." and a bullet's gap after it.
    final column = start(tester, 0);
    expect(column, greaterThan(32));
    for (var depth = 0; depth < 5; depth++) {
      expect(start(tester, depth), column * (depth + 1));
      expect(room(tester, depth), 390 - column * (depth + 1));
    }
  });
}
