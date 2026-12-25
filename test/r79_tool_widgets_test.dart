import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  testWidgets(
    'XC-61.4 minimum slot centres a compact tile without growing its target',
    (tester) async {
      const child = SizedBox(key: ValueKey('tile'), width: 390, height: 62);
      await tester.pumpWidget(
        l10nHost(const Center(child: MinRowHeight(child: child))),
      );
      final slot = tester.getRect(find.byType(MinRowHeight));
      final tile = tester.getRect(find.byKey(const ValueKey('tile')));
      expect(slot.height, 72);
      expect(tile.height, 62);
      expect(tile.top - slot.top, 5);
      expect(slot.bottom - tile.bottom, 5);
    },
  );
  for (final locale in ['en', 'zh']) {
    testWidgets('XC-61.6 $locale options statuses share a baseline', (
      tester,
    ) async {
      final auto = locale == 'zh' ? '自动' : 'Auto';
      await tester.pumpWidget(
        l10nHost(
          Center(
            child: CapabilityBar(
              cells: [
                const CapCell(
                  icon: Icons.settings,
                  tooltip: 'number',
                  status: CapText('0'),
                ),
                CapCell(
                  icon: Icons.settings,
                  tooltip: 'auto',
                  status: CapText(auto),
                ),
              ],
            ),
          ),
          locale: Locale(locale),
          theme: l10nTheme().copyWith(
            textTheme: l10nTheme().textTheme.apply(fontFamily: 'Roboto'),
          ),
        ),
      );
      double baseline(String text) {
        final p = tester.renderObject<RenderParagraph>(find.text(text));
        final painter =
            TextPainter(
              text: p.text,
              textAlign: p.textAlign,
              textDirection: p.textDirection,
              textScaler: p.textScaler,
              maxLines: p.maxLines,
              locale: p.locale,
              strutStyle: p.strutStyle,
              textWidthBasis: p.textWidthBasis,
              textHeightBehavior: p.textHeightBehavior,
            )..layout(
              maxWidth: p.softWrap ? p.constraints.maxWidth : double.infinity,
            );
        final local = painter.computeLineMetrics().first.baseline;
        painter.dispose();
        return MatrixUtils.transformPoint(
          p.getTransformTo(null),
          Offset(0, local),
        ).dy;
      }

      expect(baseline('0'), closeTo(baseline(auto), 0.1));
    });
    for (final width in [390.0, 1280.0]) {
      testWidgets(
        'TOOLS-42.14 $locale $width last day has no row bottom padding',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 844);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            l10nHost(
              WeatherPanel(
                report: const WeatherReport(
                  city: 'London',
                  current: CurrentWeather(temp: 20),
                  daily: [
                    DailyEntry(date: 'Mon', high: 21, low: 10),
                    DailyEntry(date: 'Tue', high: 22, low: 11),
                  ],
                ),
                onRefresh: () {},
                onToggleUnit: () {},
              ),
              locale: Locale(locale),
              scaffold: true,
              theme: l10nTheme(),
            ),
          );
          final rows = find.byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == '_DayRow',
          );
          expect(rows, findsNWidgets(2));
          EdgeInsets paddingOf(int i) {
            final padding = tester.widget<Padding>(
              find
                  .descendant(of: rows.at(i), matching: find.byType(Padding))
                  .first,
            );
            return padding.padding as EdgeInsets;
          }

          expect(paddingOf(0).top, 6);
          expect(paddingOf(0).bottom, 6);
          expect(paddingOf(1).top, 6);
          expect(paddingOf(1).bottom, 0);
        },
      );
    }
  }
}
