// Settings' rows (owner, 2026-11-27): the Agents row names every place an
// agent runs (XC-71.11 A), and a row whose grey line wraps keeps the 72 px
// the others have, its text centred (SET-51.17 A). Real fonts, as a phone
// draws them.
import 'package:buddy/core/support_config.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// The lines the paragraph drawing exactly [text] takes.
  int linesOf(WidgetTester tester, String text) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == text,
      ),
    );
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    return {for (final b in boxes) b.top.round()}.length;
  }

  Future<void> pumpSettings(
    WidgetTester tester,
    double width,
    Locale locale,
  ) async {
    tester.view.physicalSize = Size(width, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SettingsScreen(),
        locale: locale,
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('XC-71.11 A: the Agents row names Free talk', () {
    for (final (locale, subtitle, lines) in const [
      (Locale('en'), 'Saved instructions for Chat, Draw and Free talk', 2),
      (Locale('zh'), '为聊天、画图和自由对话保存的指令', 1),
    ]) {
      testWidgets('${locale.languageCode}: within two lines at 320 px', (
        tester,
      ) async {
        await pumpSettings(tester, 320, locale);
        expect(find.text(subtitle), findsOneWidget);
        expect(linesOf(tester, subtitle), lines);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SET-51.17 A: every row of the main list keeps 72 px', () {
    for (final width in const [320.0, 360.0, 390.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('${width.toInt()} px ${locale.languageCode}', (
          tester,
        ) async {
          // With a guide, which lists no row here: Help & user guide is
          // About's (owner, 2026-11-30).
          SupportConfig.debugRunAs(
            SupportConfig(
              helpCenter: PolicyUrl.tryParse('https://example.com/docs/'),
            ),
          );
          addTearDown(SupportConfig.debugReset);
          await pumpSettings(tester, width, locale);
          expect(find.byIcon(AppIcons.help), findsNothing);
          final tiles = [
            for (final e in find.byType(ListTile).evaluate())
              tester.getRect(find.byWidget(e.widget)),
          ];
          expect(tiles.length, greaterThanOrEqualTo(12));
          for (var i = 1; i < tiles.length; i++) {
            // Each row 72 px or more, its tile centred in it.
            final apart = tiles[i].center.dy - tiles[i - 1].center.dy;
            expect(apart, greaterThanOrEqualTo(72 - 0.5), reason: 'row $i');
            // A 62 px tile has 5 px above and below it.
            if (tiles[i].height < 72) {
              expect(
                tiles[i].top - tiles[i - 1].bottom,
                greaterThanOrEqualTo(5 - 0.5),
                reason: 'row $i centred',
              );
            }
          }
          // Each row's highlight, drawn by the ink that takes its tap, fills
          // the row, 72 px or more, so the first row's stands 16 px under
          // the top bar (the layer rule, DESIGN.md §4).
          for (final e in find.byType(ListTile).evaluate()) {
            final tile = find.byElementPredicate((x) => x == e);
            final title = ((e.widget as ListTile).title! as Text).data;
            expect(
              (e.widget as ListTile).onTap,
              isNull,
              reason: '$title: the row takes the tap, not the tile',
            );
            final row = find.ancestor(
              of: tile,
              matching: find.byWidgetPredicate(
                (w) => w is InkWell && w.onTap != null,
              ),
            );
            expect(row, findsOneWidget, reason: title);
            final box = tester.getRect(row);
            expect(box.height, greaterThanOrEqualTo(72 - 0.5), reason: title);
            final drawn = tester.getRect(tile);
            expect(box.top, lessThanOrEqualTo(drawn.top), reason: title);
            expect(box.bottom, greaterThanOrEqualTo(drawn.bottom));
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
