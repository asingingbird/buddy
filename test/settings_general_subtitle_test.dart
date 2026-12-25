import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Settings' General row names Font too (owner, 2026-11-25, XC-70.12 A):
/// "Message input, language, theme, font and text size" / 消息输入、语言、
/// 主题、字体与文字大小, at most two lines on every phone.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  test('the subtitle names Font (en, zh)', () {
    expect(
      lookupAppLocalizations(const Locale('en')).settingsGeneralSubtitle,
      'Message input, language, theme, font and text size',
    );
    expect(
      lookupAppLocalizations(const Locale('zh')).settingsGeneralSubtitle,
      '消息输入、语言、主题、字体与文字大小',
    );
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in const [320.0, 360.0, 390.0]) {
      testWidgets('it takes at most two lines at ${width.toInt()} px '
          '(${locale.languageCode})', (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            child: l10nHost(
              const SettingsScreen(),
              locale: locale,
              // Roboto, as an Android phone draws the system font.
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final subtitle = lookupAppLocalizations(locale).settingsGeneralSubtitle;
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(subtitle),
        );
        // One box per run of a line: a line starts where a box begins
        // below the last line's middle.
        final boxes =
            paragraph
                .getBoxesForSelection(
                  TextSelection(baseOffset: 0, extentOffset: subtitle.length),
                )
                .toList()
              ..sort((a, b) => a.top.compareTo(b.top));
        final lines = <TextBox>[];
        for (final box in boxes) {
          if (lines.isEmpty ||
              box.top >= (lines.last.top + lines.last.bottom) / 2) {
            lines.add(box);
          }
        }
        expect(lines.length, lessThanOrEqualTo(2), reason: '$boxes');
        expect(paragraph.didExceedMaxLines, isFalse);
      });
    }
  }
}
