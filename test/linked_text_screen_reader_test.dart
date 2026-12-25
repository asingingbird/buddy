import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/semantics_stops.dart';

// Device check 466 (2026-11-28): with TalkBack, activating the notification
// centre's underlined phrase opened nothing while Copy beside it worked. The
// phrase wrapped over two lines, and the paragraph gave its stop one box
// around both, whose centre, where Android touches a node it activates by a
// touch, was on the plain words between them. LinkedText now gives a screen
// reader its stops itself, the phrase's box one line of it. Since
// REMEDY-ONE-LINE B (owner, 2026-11-29) a phrase that fits a line moves
// whole to the next line rather than wrap, so only a phrase longer than a
// line (at a very large text size) still wraps.

// The test font draws every glyph 1 em square: at 10 px, 10 to a 105 px line.
const _style = TextStyle(fontSize: 10, height: 1);
const _label = 'bbbbbbb cccc, opens Somewhere';

/// "aa bbbbbbb" / "cccc dd." at 105 px: the phrase "bbbbbbb cccc", longer
/// than a line, ends the first line and starts the second, so the box
/// around both has its centre on "d", not on the phrase.
const _text = 'aa bbbbbbb cccc dd.';
const _link = TextRange(start: 3, end: 15);

/// "aaaaaaa bb cc dddddd.": the phrase "bb cc" would end the first line at
/// 105 px and start the second, but fits a line.
const _shortText = 'aaaaaaa bb cc dddddd.';
const _shortLink = TextRange(start: 8, end: 13);
const _shortLabel = 'bb cc, opens Somewhere';

Future<void> _pump(
  WidgetTester tester, {
  double width = 105,
  VoidCallback? onTap,
  String text = _text,
  TextRange link = _link,
  String label = _label,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: LinkedText(
            text,
            link: link,
            onLinkTap: onTap,
            linkSemanticsLabel: label,
            style: _style,
          ),
        ),
      ),
    ),
  ),
);

/// The stops a screen reader has for the text, in reading order.
List<SemanticsNode> _stops(WidgetTester tester) {
  final paragraph = tester.renderObject(find.byType(RichText));
  SemanticsNode? own;
  for (RenderObject? at = paragraph; at != null; at = at.parent) {
    if (at.debugSemantics case final node?) {
      own = node;
      break;
    }
  }
  return own!.debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
}

/// [node]'s box in the view's logical pixels.
Rect _globalRect(WidgetTester tester, SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? at = node; at != null; at = at.parent) {
    if (at.transform case final transform?) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
  }
  final dpr = tester.view.devicePixelRatio;
  return Rect.fromLTRB(
    rect.left / dpr,
    rect.top / dpr,
    rect.right / dpr,
    rect.bottom / dpr,
  );
}

/// The phrase's glyph boxes, in the view's logical pixels: [phrase] as
/// drawn, joined (a no-break space, word joiners) where it moved whole.
List<Rect> _phraseBoxes(WidgetTester tester, {String phrase = 'bbbbbbb cccc'}) {
  final paragraph = tester.renderObject<RenderParagraph>(find.byType(RichText));
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final joined = phrase.runes
      .map((c) => c == 0x20 ? '\u00a0' : String.fromCharCode(c))
      .join('\u2060');
  final shown = drawn.contains(joined) ? joined : phrase;
  final start = drawn.indexOf(shown);
  expect(start, greaterThanOrEqualTo(0), reason: drawn);
  return [
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + shown.length),
    ))
      if (box.toRect().width > 0)
        Rect.fromPoints(
          paragraph.localToGlobal(box.toRect().topLeft),
          paragraph.localToGlobal(box.toRect().bottomRight),
        ),
  ];
}

void main() {
  testWidgets('a phrase over two lines: one link stop, between the words '
      'before and after, its box on one line of the phrase', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, onTap: () {});
    final stops = _stops(tester);
    expect(stops.map((n) => n.label), ['aa ', _label, ' dd.']);
    // The paragraph's own nodes are not read as well.
    expect(
      semanticsStops(tester).where((n) => n.label == _label),
      hasLength(1),
    );
    for (final (i, stop) in stops.indexed) {
      final data = stop.getSemanticsData();
      expect(data.flagsCollection.isLink, i == 1, reason: stop.label);
      expect(data.hasAction(SemanticsAction.tap), i == 1, reason: stop.label);
    }
    final phrase = _phraseBoxes(tester);
    expect(
      phrase.map((box) => box.top).toSet(),
      hasLength(2),
      reason: 'the phrase, longer than a line, wraps',
    );
    final centre = _globalRect(tester, stops[1]).center;
    expect(
      phrase.any((box) => box.contains(centre)),
      isTrue,
      reason: 'the centre of $centre is on the phrase ($phrase)',
    );
    semantics.dispose();
  });

  // REMEDY-ONE-LINE B (owner, 2026-11-29): a phrase that fits a line moves
  // whole to the next line where it would otherwise wrap, as a Settings
  // path does, so its stop holds all of it, for a double-tap and for
  // exploring by touch. Before: "aaaaaaa bb" / "cc dddddd.", its stop "bb".
  testWidgets('REMEDY-ONE-LINE B: a phrase that fits a line moves whole to '
      'the next one, its stop holding all of it', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await _pump(
      tester,
      text: _shortText,
      link: _shortLink,
      label: _shortLabel,
      onTap: () => taps++,
    );
    final stops = _stops(tester);
    expect(stops.map((n) => n.label), ['aaaaaaa ', _shortLabel, ' dddddd.']);
    final phrase = _phraseBoxes(tester, phrase: 'bb cc');
    expect(
      phrase.map((box) => box.top).toSet(),
      hasLength(1),
      reason: 'the phrase on one line: $phrase',
    );
    final box = _globalRect(tester, stops[1]);
    for (final glyphs in phrase) {
      expect(box.contains(glyphs.topLeft), isTrue, reason: '$box $glyphs');
      expect(
        box.contains(glyphs.bottomRight - const Offset(0.5, 0.5)),
        isTrue,
        reason: '$box $glyphs',
      );
    }
    // A touch at its box's centre and at either end of it opens it.
    final whole = phrase.reduce((a, b) => a.expandToInclude(b));
    for (final at in [
      box.center,
      whole.centerLeft + const Offset(1, 0),
      whole.centerRight - const Offset(1, 0),
    ]) {
      await tester.tapAt(at);
      await tester.pump(kDoubleTapTimeout * 2);
    }
    expect(taps, 3);
    // Words joined so it doesn't break: a screen reader reads it as written.
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byType(RichText),
    );
    expect(
      paragraph.text.toPlainText(includeSemanticsLabels: false),
      isNot(_shortText),
    );
    semantics.dispose();
  });

  testWidgets('a reader opens the phrase by its tap action and by a touch at '
      'its box\'s centre', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await _pump(tester, onTap: () => taps++);
    final link = _stops(tester)[1];
    semanticsOwner(tester).performAction(link.id, SemanticsAction.tap);
    await tester.pump();
    expect(taps, 1, reason: 'by its action');
    await tester.tapAt(_globalRect(tester, link).center);
    await tester.pump(kDoubleTapTimeout * 2);
    expect(taps, 2, reason: 'by a touch at its centre');
    semantics.dispose();
  });

  testWidgets('a reader\'s tap runs the latest callback after a rebuild', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final tapped = <String>[];
    await _pump(tester, onTap: () => tapped.add('first'));
    await _pump(tester, onTap: () => tapped.add('second'));
    semanticsOwner(
      tester,
    ).performAction(_stops(tester)[1].id, SemanticsAction.tap);
    await tester.pump();
    expect(tapped, ['second']);
    semantics.dispose();
  });

  testWidgets('a phrase on one line: its box holds all of it', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, width: 400, onTap: () {});
    final box = _globalRect(tester, _stops(tester)[1]);
    final phrase = _phraseBoxes(tester);
    expect(phrase.map((r) => r.top).toSet(), hasLength(1));
    for (final glyphs in phrase) {
      expect(box.contains(glyphs.topLeft), isTrue, reason: '$box $glyphs');
      expect(
        box.contains(glyphs.bottomRight - const Offset(0.5, 0.5)),
        isTrue,
        reason: '$box $glyphs',
      );
    }
    semantics.dispose();
  });

  testWidgets('without onLinkTap the phrase is read as plain text', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    final stops = _stops(tester);
    expect(stops.map((n) => n.label), ['aa ', _label, ' dd.']);
    for (final stop in stops) {
      final data = stop.getSemanticsData();
      expect(data.flagsCollection.isLink, isFalse, reason: stop.label);
      expect(data.hasAction(SemanticsAction.tap), isFalse, reason: stop.label);
    }
    semantics.dispose();
  });
}
