import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The restore result's summary rows, drawn with a phone's fonts.
///
/// SE3-SKIPPED-KEYS-LENGTH C (owner, 2026-12-01): a value whose lines don't
/// each fit on one line beside its label goes under it, at the card's
/// width, in English as in Chinese (DATA-51 line 2's rule, now for both
/// languages). It changes DATA-45 A, which kept every English row side by
/// side at the default text size: on a 390 px phone the skipped-keys line
/// was a 10-line column beside API keys.
///
/// Found 2026-12-01 by the page writer: at 390 px the Chinese skipped-keys
/// line broke inside 联网访问 (“联网访 / 问”). Each place it names is kept
/// whole, and the line breaks between them.
void main() {
  setUpAll(loadRealFonts);

  /// The result after a restore that brought back settings, 2 providers,
  /// 6 models, 3 tags and 12 chats and skipped the backup's keys, as the
  /// card shows it.
  Future<AppLocalizations> pump(
    WidgetTester tester, {
    required double width,
    required String locale,
    double size = 14,
  }) async {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        BackupFlowScaffold(
          title: 'Restore',
          child: BackupRestoreResultView(
            settingsRestored: true,
            hadKeys: true,
            result: const ImportResult(
              providers: 2,
              models: 6,
              tags: 3,
              sessionsNew: 12,
            ),
            onRestart: () {},
          ),
        ),
        locale: Locale(locale),
        theme: AppTheme.light(
          font: const AppFont(family: 'Roboto'),
          themeSize: size,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(
      tester.element(find.byType(BackupRestoreResultView)),
    );
  }

  RenderParagraph paragraph(WidgetTester tester, Finder row, String text) =>
      tester.renderObject<RenderParagraph>(
        find.descendant(of: row, matching: find.text(text)),
      );

  /// [p]'s text laid out as [p] draws it, [width] wide (its own width when
  /// null).
  TextPainter painter(RenderParagraph p, {double? width}) => TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textAlign: p.textAlign,
    textScaler: p.textScaler,
    locale: p.locale,
  )..layout(maxWidth: width ?? p.size.width);

  int lines(RenderParagraph p, {double? width}) {
    final tp = painter(p, width: width);
    final n = tp.computeLineMetrics().length;
    tp.dispose();
    return n;
  }

  for (final width in [390.0, 1280.0]) {
    for (final locale in ['en', 'zh']) {
      for (final size in [14.0, 20.0]) {
        testWidgets(
          'SE3-SKIPPED-KEYS-LENGTH C: a value that would wrap beside its '
          'label goes under it ($locale, ${width.toInt()} px, Text size '
          '${size.toInt()})',
          (tester) async {
            final l10n = await pump(
              tester,
              width: width,
              locale: locale,
              size: size,
            );
            final rows = find.byType(BackupSummaryRow);
            expect(rows, findsNWidgets(4));
            final stacked = <String>{};
            for (final row in tester.widgetList<BackupSummaryRow>(rows)) {
              final at = find.byWidget(row);
              final label = tester.getRect(
                find.descendant(of: at, matching: find.text(row.label)),
              );
              final value = paragraph(tester, at, row.value);
              final valueRect = tester.getRect(
                find.descendant(of: at, matching: find.text(row.value)),
              );
              final explicit = row.value.split('\n').length;
              // Each line of the value on one line beside the label, as the
              // row lays them out side by side: half the row each.
              final half = (tester.getSize(at).width - AppSpacing.md) / 2;
              final fitsBeside = lines(value, width: half) == explicit;
              if (valueRect.top >= label.bottom) {
                stacked.add(row.label);
                expect(fitsBeside, isFalse, reason: '${row.label} stacks');
                // At the card's width, from the label's edge.
                expect(valueRect.left, moreOrLessEquals(label.left));
              } else {
                expect(fitsBeside, isTrue, reason: '${row.label} beside');
                // No line of a value beside its label wraps.
                expect(lines(value), explicit, reason: row.value);
              }
            }
            // The skipped-keys line never fits beside its label.
            expect(stacked, contains(l10n.backupSecrets));
            if (locale == 'en' && size == 14) {
              final keys = tester
                  .widgetList<BackupSummaryRow>(rows)
                  .singleWhere((row) => row.label == l10n.backupSecrets);
              // The card's count: 4 lines on a phone, 2 on a 1280 px
              // window, rather than 10 and 4 beside API keys.
              expect(
                lines(paragraph(tester, find.byWidget(keys), keys.value)),
                width < 600 ? 4 : 2,
              );
              // Short values stay beside their labels; on a phone
              // Providers & models' "2 providers restored" goes under its
              // label too.
              expect(
                stacked,
                width < 600
                    ? {l10n.backupSecrets, l10n.backupProviders}
                    : {l10n.backupSecrets},
              );
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  // SE4-CHATS-UNDER-LABEL A (owner, 2026-12-01): the one rule at every text
  // size, so "12 chats restored" goes under Chat history once it no longer
  // fits on one line beside it, rather than wrapping beside it in two.
  for (final (width, size, under) in [
    (360.0, 14.0, true),
    (390.0, 15.0, false),
    (390.0, 16.0, true),
    (412.0, 16.0, false),
    (412.0, 17.0, true),
    (1280.0, 20.0, false),
  ]) {
    testWidgets('SE4-CHATS-UNDER-LABEL A: "12 chats restored" is '
        '${under ? 'under' : 'beside'} its label (${width.toInt()} px, Text '
        'size ${size.toInt()})', (tester) async {
      final l10n = await pump(tester, width: width, locale: 'en', size: size);
      final row = find.ancestor(
        of: find.text(l10n.backupChatHistory),
        matching: find.byType(BackupSummaryRow),
      );
      final value = tester.widget<BackupSummaryRow>(row).value;
      expect(value, l10n.backupRestoredChats(12));
      final label = tester.getRect(
        find.descendant(of: row, matching: find.text(l10n.backupChatHistory)),
      );
      final valueRect = tester.getRect(
        find.descendant(of: row, matching: find.text(value)),
      );
      expect(valueRect.top >= label.bottom, under);
      // On one line, beside its label or under it.
      expect(lines(paragraph(tester, row, value)), 1);
      expect(tester.takeException(), isNull);
    });
  }

  /// The skipped-keys line's places, and the token's name, as the line
  /// reads (joiners and break marks left out).
  const places = [
    '“服务商与模型”',
    '“联网访问”',
    '“MCP 服务器”',
    '“网络”',
    '“天气”',
    '“空气质量”卡片',
    'WAQI 令牌',
  ];

  for (final width in [320.0, 360.0, 390.0, 412.0, 1280.0]) {
    for (final size in [14.0, 20.0]) {
      testWidgets('the Chinese skipped-keys line keeps each place whole '
          '(${width.toInt()} px, Text size ${size.toInt()})', (tester) async {
        final l10n = await pump(tester, width: width, locale: 'zh', size: size);
        final row = find.ancestor(
          of: find.text(l10n.backupSecrets),
          matching: find.byType(BackupSummaryRow),
        );
        final p = paragraph(tester, row, l10n.backupResultKeysSkipped);
        final drawn = p.text.toPlainText();
        // What it reads: the invisible joiners and break marks out, a
        // no-break space as a space.
        final shown = StringBuffer();
        final at = <int>[];
        for (var i = 0; i < drawn.length; i++) {
          final c = drawn[i];
          if (c == '⁠' || c == '​') continue;
          shown.write(c == ' ' ? ' ' : c);
          at.add(i);
        }
        expect(
          shown.toString(),
          '已跳过，可在“服务商与模型”“联网访问”“MCP 服务器”和“网络”中重新填写，'
          '并在“天气”的“空气质量”卡片中重新填写 WAQI 令牌',
        );
        final tp = painter(p);
        expect(
          tp.computeLineMetrics().length,
          greaterThan(1),
          reason: 'it wraps here',
        );
        TextRange line(int offset) =>
            tp.getLineBoundary(TextPosition(offset: offset));
        for (final place in places) {
          final start = shown.toString().indexOf(place);
          expect(start, isNot(-1), reason: place);
          final first = at[start];
          final last = at[start + place.length - 1];
          expect(line(last), line(first), reason: '$place on one line');
        }
        tp.dispose();
        expect(tester.takeException(), isNull);
      });
    }
  }
}
