// An on-device model's details sheet (speech and OCR packages) keeps its
// labels in one column as wide as its widest label, 12 px before the values
// and at least 92 px, so at a large Text size no label splits inside a word
// or touches its value, and at the default size nothing moves (owner,
// 2026-11-30, SET-57.2 A). Drawn in Roboto and Noto Sans CJK SC, as a phone
// draws them, at a 1280 px window.
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

void main() {
  setUpAll(loadRealFonts);

  Future<List<String>> pumpSheet(
    WidgetTester tester, {
    required double textSize,
    required String language,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final l10n = await AppLocalizations.delegate.load(Locale(language));
    final labels = [
      l10n.modelDetailSize,
      l10n.modelDetailMode,
      l10n.modelDetailLanguages,
      l10n.modelDetailLicense,
      l10n.modelDetailNotes,
    ];
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light(
          themeSize: textSize,
          font: const AppFont(family: 'Roboto'),
        ),
        home: Scaffold(
          body: SizedBox(
            width: 640,
            height: 800,
            child: LocalModelDetailsSheet(
              title: 'SenseVoice',
              summary: 'Fast dictation in 5 languages.',
              children: [
                for (final label in labels)
                  LocalModelDetailRow(
                    label: label,
                    value: 'Chinese, Cantonese, English, Japanese, Korean',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return labels;
  }

  RenderParagraph paragraph(WidgetTester tester, String text) => tester
      .renderObjectList<RenderParagraph>(find.byType(RichText))
      .firstWhere((p) => p.text.toPlainText() == text);

  /// How many lines [p] is drawn on.
  int lines(RenderParagraph p) => p
      .getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
      )
      .map((b) => b.top.round())
      .toSet()
      .length;

  /// Where the drawn text of [p] ends, in global coordinates.
  double textRight(RenderParagraph p) {
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
    );
    final right = boxes.map((b) => b.right).reduce((a, b) => a > b ? a : b);
    return p.localToGlobal(Offset(right, 0)).dx;
  }

  for (final language in ['en', 'zh']) {
    testWidgets('at Text size 20 every label is one line, 12 px or more '
        'before its value ($language)', (tester) async {
      final labels = await pumpSheet(tester, textSize: 20, language: language);
      final valueLeft = tester
          .getTopLeft(
            find.text('Chinese, Cantonese, English, Japanese, Korean').first,
          )
          .dx;
      final rowLeft = tester
          .getTopLeft(find.byType(LocalModelDetailRow).first)
          .dx;
      var widest = 0.0;
      for (final label in labels) {
        final p = paragraph(tester, label);
        expect(lines(p), 1, reason: label);
        expect(p.didExceedMaxLines, isFalse, reason: label);
        expect(
          valueLeft - textRight(p),
          greaterThanOrEqualTo(12 - 0.01),
          reason: '$label ends against its value',
        );
        final right = textRight(p) - rowLeft;
        if (right > widest) widest = right;
      }
      // The column is as wide as the widest label and its 12 px, or 92 px.
      expect(
        valueLeft - rowLeft,
        closeTo(widest + 12 > 92 ? (widest + 12).ceilToDouble() : 92, 1),
      );
    });

    testWidgets('at the default Text size the values start 92 px in, as '
        'before ($language)', (tester) async {
      final labels = await pumpSheet(tester, textSize: 14, language: language);
      final rowLeft = tester
          .getTopLeft(find.byType(LocalModelDetailRow).first)
          .dx;
      for (final value
          in find
              .text('Chinese, Cantonese, English, Japanese, Korean')
              .evaluate()) {
        final box = value.renderObject! as RenderBox;
        expect(box.localToGlobal(Offset.zero).dx - rowLeft, 92);
      }
      for (final label in labels) {
        expect(lines(paragraph(tester, label)), 1);
      }
    });
  }
}
