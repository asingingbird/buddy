import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  for (final query in ['', '丈夫']) {
    testWidgets('Japanese sentence Han keeps fallback with query "$query"', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          SearchHighlight(
            query: query,
            current: 0,
            child: const Scaffold(
              body: AppMarkdown(
                data: '骨は**丈夫**です。直角です。中文骨直、引用「かな」后的中文。',
                fontSize: 16,
              ),
            ),
          ),
        ),
      );
      final japanese = StringBuffer();
      void visit(InlineSpan span) {
        if (span is! TextSpan) return;
        if (span.style?.locale == const Locale('ja', 'JP')) {
          expect(
            span.style?.fontFamilyFallback,
            AppTypography.japaneseFallback,
          );
          japanese.write(span.text ?? '');
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child);
        }
      }

      for (final text in tester.allWidgets.whereType<RichText>()) {
        visit(text.text);
      }
      final visibleJapanese = japanese.toString().replaceAll('\u200B', '');
      expect(visibleJapanese, contains('骨は丈夫です'));
      expect(visibleJapanese, contains('直角です'));
      expect(visibleJapanese, contains('かな'));
      expect(visibleJapanese, isNot(contains('中文')));
      expect(visibleJapanese, isNot(contains('引用')));
    });
  }

  for (final query in ['', '骨']) {
    testWidgets(
      'Japanese document shapes kana-free headings lists and commas "$query"',
      (tester) async {
        await tester.pumpWidget(
          l10nHost(
            SearchHighlight(
              query: query,
              current: 0,
              child: const Scaffold(
                body: AppMarkdown(
                  data:
                      '# 骨、直、角\n\nこれは日本語です。骨、直、角は漢字です。\n\n- **骨**、直、角\n\n骨、直、角',
                  fontSize: 16,
                ),
              ),
            ),
          ),
        );
        final shaped = StringBuffer();
        void visit(InlineSpan span, bool japanese) {
          if (span is! TextSpan) return;
          final tagged =
              span.style?.locale == const Locale('ja', 'JP') || japanese;
          if (tagged) shaped.write(span.text ?? '');
          for (final child in span.children ?? const <InlineSpan>[]) {
            visit(child, tagged);
          }
        }

        for (final text in tester.allWidgets.whereType<RichText>()) {
          visit(text.text, false);
        }
        expect(
          '骨'.allMatches(shaped.toString()).length,
          greaterThanOrEqualTo(4),
        );
        expect(shaped.toString().replaceAll('\u200B', ''), contains('骨、直、角'));
      },
    );
  }

  testWidgets(
    'Chinese paragraphs with a Japanese quotation do not inherit Japanese',
    (tester) async {
      await tester.pumpWidget(
        l10nHost(
          const Scaffold(
            body: AppMarkdown(data: '# 骨、直、角\n\n中文引用「かな」后仍是中文。', fontSize: 16),
          ),
        ),
      );
      final shaped = StringBuffer();
      void visit(InlineSpan span) {
        if (span is! TextSpan) return;
        if (span.style?.locale == const Locale('ja', 'JP')) {
          shaped.write(span.text ?? '');
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child);
        }
      }

      for (final text in tester.allWidgets.whereType<RichText>()) {
        visit(text.text);
      }
      expect(shaped.toString(), contains('かな'));
      expect(shaped.toString(), isNot(contains('骨')));
      expect(shaped.toString(), isNot(contains('中文')));
    },
  );

  testWidgets('dark download Stop uses accessible destructive label color', (
    tester,
  ) async {
    final theme = AppTheme.dark();
    await tester.pumpWidget(
      l10nHost(
        Theme(
          data: theme,
          child: DownloadIndicator(fraction: .5, onCancel: () {}),
        ),
        scaffold: true,
      ),
    );
    await tester.tap(findTooltip('Stop'));
    await tester.pump(const Duration(milliseconds: 300));
    final stop = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Stop'),
    );
    final context = tester.element(find.widgetWithText(FilledButton, 'Stop'));
    final colors = Theme.of(context).colorScheme;
    expect(stop.style!.foregroundColor!.resolve({}), colors.onError);
    expect(stop.style!.backgroundColor!.resolve({}), colors.error);
    final a = colors.onError.computeLuminance();
    final b = colors.error.computeLuminance();
    expect(
      (a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05)),
      greaterThanOrEqualTo(4.5),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
