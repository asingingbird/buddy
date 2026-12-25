import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(loadRealFonts);

  // REG-303.31 A (with DATA-51 line 2): a restore summary row whose value
  // goes under its label takes the card's width, so its label and value
  // start at the card's edge, where the side-by-side rows' labels do. The
  // stacked rows were as wide as their text and centred (390 px zh: 124-136
  // against 73).
  for (final (width, locale) in [
    (360.0, 'zh'),
    (390.0, 'zh'),
    (412.0, 'zh'),
    (390.0, 'en'),
  ]) {
    testWidgets('REG-303.31 A: stacked rows start at the card\'s edge, '
        '$locale $width', (tester) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            child: BackupRestoreResultView(
              result: const ImportResult(
                providers: 1,
                models: 3,
                tags: 2,
                mcpServers: 1,
                agents: 1,
                skills: 3,
                savedWords: 4,
                sessionsNew: 8,
                drawings: 2,
                callSessions: 1,
                secrets: 2,
              ),
              settingsRestored: true,
              onRestart: () {},
            ),
          ),
          locale: Locale(locale),
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
      );
      await tester.pumpAndSettle();
      final rows = tester
          .widgetList<BackupSummaryRow>(find.byType(BackupSummaryRow))
          .toList();
      expect(rows, hasLength(6));
      Rect text(BackupSummaryRow row, String text) => tester.getRect(
        find.descendant(of: find.byWidget(row), matching: find.text(text)),
      );
      final card = tester.getRect(
        find
            .ancestor(
              of: find.byType(BackupSummaryRow).first,
              matching: find.byType(Container),
            )
            .first,
      );
      final edge = text(rows.first, rows.first.label).left;
      // Inside the card's 16 px padding and its 1 px border.
      expect(edge, moreOrLessEquals(card.left + 17));
      var stacked = 0;
      for (final row in rows) {
        final label = text(row, row.label);
        final value = text(row, row.value);
        expect(label.left, moreOrLessEquals(edge), reason: row.label);
        if (value.top >= label.bottom) {
          stacked++;
          expect(value.left, moreOrLessEquals(edge), reason: row.value);
        } else {
          // Side by side: the value ends at the card's other edge.
          expect(value.right, moreOrLessEquals(card.right - 17));
        }
      }
      // Some rows stack at these widths, in English too: a value that
      // would wrap beside its label goes under it in both languages (owner,
      // 2026-12-01, SE3-SKIPPED-KEYS-LENGTH C; English rows stayed side by
      // side before).
      expect(stacked, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  }
}
