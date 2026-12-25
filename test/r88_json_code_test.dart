import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A JSON code block is coloured as other languages' are (owner,
/// 2026-11-20, TOOL-1 B: a tool call's JSON output coloured). Each line is
/// highlighted on its own, and the JSON grammar coloured nothing on a line
/// outside a whole object, so JSON takes JavaScript's highlighting.
void main() {
  Finder code(String line) => find.textContaining(line, findRichText: true);

  testWidgets("a JSON code block's strings and numbers are coloured, as other "
      "languages' are", (tester) async {
    await tester.pumpWidget(
      l10nHost(
        const AppMarkdown(
          data: '```json\n{\n  "a": "b",\n  "n": 1\n}\n```',
          fontSize: 14,
        ),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final line = tester.widget<RichText>(code('"a": "b",')).text;
    final colours = <Color?>{};
    line.visitChildren((span) {
      if (span is TextSpan && (span.text ?? '').trim().isNotEmpty) {
        colours.add(span.style?.color);
      }
      return true;
    });
    // The quoted words take the string colour, the colon the plain one.
    expect(colours.length, greaterThan(1));
  });
}
