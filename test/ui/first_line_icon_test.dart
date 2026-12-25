import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/l10n_host.dart';

void main() {
  // A status icon beside text that may wrap must sit on the first line's
  // centre, not at the row's top: the chat's web searches showed their check
  // 2.5 px high at 14 px text and 5 px high at 18 px.
  for (final (fontSize, scale) in [(14.0, 1.0), (18.0, 1.0), (14.0, 2.0)]) {
    testWidgets('web search check centres on its query, $fontSize px x$scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600,
                  child: SearchesBlock(
                    fontSize: fontSize,
                    searches: const [
                      SearchEntry(
                        query:
                            'a query long enough to wrap onto a second line '
                            'in a narrow column of chat',
                        ok: true,
                        engine: 'tavily',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      final icon = tester.getRect(find.byIcon(AppIcons.statusSuccess));
      final text = find.textContaining('a query long enough');
      final firstLine = tester
          .renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          )
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          )
          .single
          .toRect()
          .shift(tester.getTopLeft(text));
      expect(tester.getSize(text).height, greaterThan(firstLine.height * 1.5));
      expect(icon.center.dy, closeTo(firstLine.center.dy, 0.5));
    });
  }
}
