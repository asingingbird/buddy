import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The reasoning panel renders markdown, like the reply it sits above.
///
/// It used to be a plain `Text`, so a model that wrote its thinking in markdown —
/// which they all do: headings, bullets, bold — had every asterisk and hash
/// shown as literal source. The block is tinted rather than plain, so the colour
/// override has to survive too.
void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  /// Every colour actually applied to a run of text. The markdown generator
  /// styles the child spans, not the RichText root, so that is where a tint
  /// shows up.
  List<Color?> spanColors(WidgetTester tester) {
    final out = <Color?>[];
    for (final w in tester.widgetList<RichText>(find.byType(RichText))) {
      w.text.visitChildren((span) {
        if (span is TextSpan && (span.text?.isNotEmpty ?? false)) {
          out.add(span.style?.color);
        }
        return true;
      });
    }
    return out;
  }

  /// The rendered text of every Text/RichText the subtree produced.
  String renderedText(WidgetTester tester) {
    final out = StringBuffer();
    for (final w in tester.widgetList(find.byType(RichText))) {
      out.write((w as RichText).text.toPlainText());
    }
    return out.toString();
  }

  testWidgets('markdown syntax is interpreted, not shown', (tester) async {
    await tester.pumpWidget(
      host(
        const AppMarkdown(
          data: '## Heading\n\n- first\n- second\n\nSome **bold** text.',
          fontSize: 13,
        ),
      ),
    );

    final text = renderedText(tester);
    expect(text, contains('Heading'));
    expect(text, contains('bold'));
    expect(
      text,
      isNot(contains('##')),
      reason: 'a heading marker leaked into the output',
    );
    expect(
      text,
      isNot(contains('**')),
      reason: 'bold markers leaked into the output',
    );
  });

  testWidgets('the tint reaches the prose', (tester) async {
    // The reasoning block is accent-coloured; if the override were dropped the
    // panel would look like an ordinary reply.
    const tint = Color(0xFF3366CC);
    await tester.pumpWidget(
      host(
        const AppMarkdown(
          data: 'plain reasoning line',
          fontSize: 13,
          textColor: tint,
        ),
      ),
    );

    expect(spanColors(tester), contains(tint));
  });

  testWidgets('without a tint the theme colour is left alone', (tester) async {
    await tester.pumpWidget(
      host(const AppMarkdown(data: 'plain answer line', fontSize: 13)),
    );

    // A normal reply must not be forced to some hard-coded colour; it inherits
    // whatever the theme says.
    expect(spanColors(tester), everyElement(isNull));
  });

  testWidgets('CJK bold in reasoning renders bold, not asterisks', (
    tester,
  ) async {
    // The markdown patch and the reasoning panel meet here: reasoning is very
    // often the place a model writes mixed-script prose.
    await tester.pumpWidget(
      host(const AppMarkdown(data: '理解为：**“一场漫长的旅程。”**', fontSize: 13)),
    );

    expect(renderedText(tester), isNot(contains('**')));
  });
}
