import 'dart:io';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// XC-69 line 2 (owner, 2026-11-24, A): a tool call's details open at the
/// reply's Text size, as the approval card shows the same inputs: at 14 the
/// Input table's names are 12 px and its values 13 px, each name on its
/// value's baseline, and the Output's code 12 px.
void main() {
  setUpAll(loadRealFonts);

  const step = ToolStep(
    serverId: 'kb',
    server: 'Company knowledge base',
    tool: 'search_documents',
    ok: true,
    input: {'query': 'carbon policy', 'limit': 5},
    output: '{"results": []}',
  );

  List<RenderParagraph> paragraphs(WidgetTester tester, Finder finder) {
    final out = <RenderParagraph>[];
    void visit(RenderObject o) {
      if (o is RenderParagraph) out.add(o);
      o.visitChildren(visit);
    }

    for (final e in finder.evaluate()) {
      visit(e.renderObject!);
    }
    return out;
  }

  /// The size [p]'s first text is drawn at.
  double size(RenderParagraph p) {
    double? found;
    p.text.visitChildren((span) {
      if (span is TextSpan && (span.text ?? '').isNotEmpty) {
        found ??= span.style?.fontSize;
      }
      return found == null;
    });
    return found ?? p.text.style!.fontSize!;
  }

  double baseline(RenderParagraph p) => MatrixUtils.transformPoint(
    p.getTransformTo(null),
    Offset(0, p.computeDistanceToActualBaseline(TextBaseline.alphabetic)),
  ).dy;

  for (final lang in ['en', 'zh']) {
    testWidgets('$lang: the details open at the reply\'s size, as the '
        'approval card', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          const Padding(
            padding: EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // As a reply at Text size 14 shows it: the card at its meta
                // size, 12.
                McpToolStepsBlock(
                  steps: [step],
                  fontSize: 12,
                  replyFontSize: 14,
                  initiallyExpanded: true,
                ),
                SizedBox(height: 24),
                McpArguments(
                  input: {'query': 'carbon policy', 'limit': 5},
                  fontSize: 14,
                ),
              ],
            ),
          ),
          locale: Locale(lang),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      RenderParagraph named(List<RenderParagraph> ps, String text) =>
          ps.firstWhere((p) => p.text.toPlainText() == text);
      final card = paragraphs(tester, find.byType(McpArguments));
      expect(size(named(card, 'query')), 12);
      expect(size(named(card, 'carbon policy')), 13);

      await tester.tap(find.text('search_documents'));
      await tester.pumpAndSettle();
      // The Output, where the sheet opens: its JSON code 12 px, no smaller
      // than the card's names.
      final output = paragraphs(tester, find.byType(McpToolStepDetails));
      final code = output.firstWhere(
        (p) => p.text.toPlainText().contains('"results"'),
      );
      expect(size(code), 12);

      await tester.tap(find.textContaining(lang == 'en' ? 'Input' : '输入'));
      await tester.pumpAndSettle();
      final sheet = paragraphs(tester, find.byType(McpToolStepDetails));
      final name = named(sheet, 'query');
      final value = named(sheet, 'carbon policy');
      expect(size(name), 12);
      expect(size(value), 13);
      expect(baseline(name), moreOrLessEquals(baseline(value), epsilon: 0.5));
    });
  }

  test('Chat and the Workshop give the card the reply\'s size', () {
    // chat_screen.dart draws the reply at contentFontSize, the Workshop at
    // uiTextSizeProvider; the card itself at their size minus 2.
    final chat = File(
      'lib/features/chat/chat_screen.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      chat,
      contains(
        'McpToolStepsBlock( steps: message.toolSteps, fontSize: '
        'metaFontSize, replyFontSize: contentFontSize, )',
      ),
    );
    final workshop = File(
      'lib/features/agents/workshop/workshop_screen.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      workshop,
      contains(
        'McpToolStepsBlock( steps: m.toolSteps, fontSize: '
        'ref.watch(uiTextSizeProvider) - 2, replyFontSize: '
        'ref.watch(uiTextSizeProvider), )',
      ),
    );
  });
}
