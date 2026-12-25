import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// TailKeptText never leaves a sliver of the description (owner,
/// 2026-11-15): in Chinese a single character ("把…") is one, so it keeps at
/// least two, or draws the count alone. The test font draws every glyph 10 px
/// wide here, so the widths below leave room for a known number of them.
void main() {
  Future<String> drawn(WidgetTester tester, String lead, double width) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: width,
            child: TailKeptText(
              lead: lead,
              tail: '1 skill',
              maxLines: 1,
              style: const TextStyle(fontSize: 10),
            ),
          ),
        ),
      ),
    );
    return tester
        .widget<Text>(find.byType(Text))
        .data!
        .replaceAll('\u2060', '');
  }

  // "… · 1 skill" takes 11 glyphs: 125 px leaves one more, 145 px three.
  testWidgets('one Chinese character is a sliver: the count alone', (
    tester,
  ) async {
    expect(await drawn(tester, '把草稿改得清楚', 125), '1\u00a0skill');
    expect(await drawn(tester, '把草稿改得清楚', 145), '把草稿…\u00a0· 1\u00a0skill');
  });

  testWidgets('a Latin lead keeps at least its first word', (tester) async {
    expect(await drawn(tester, 'Rewrite the draft', 145), '1\u00a0skill');
    expect(
      await drawn(tester, 'Fix the draft', 155),
      'Fix…\u00a0· 1\u00a0skill',
    );
  });
}
