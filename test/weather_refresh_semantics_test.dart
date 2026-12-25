import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  const report = WeatherReport(
    city: 'Mountain View',
    unit: WeatherUnit.metric,
    current: CurrentWeather(temp: 20),
  );

  for (final (locale, refresh, loading) in [
    (const Locale('en'), 'Refresh', 'Loading…'),
    (const Locale('zh'), '刷新', '加载中…'),
  ]) {
    testWidgets(
      'TOOLS33 Refresh keeps its name while refreshing and reads Loading as '
      'its value (${locale.languageCode})',
      (tester) async {
        final semantics = tester.ensureSemantics();
        Future<SemanticsNode> refreshButton({required bool refreshing}) async {
          await tester.pumpWidget(
            l10nHost(
              WeatherPanel(
                report: report,
                onRefresh: () {},
                onToggleUnit: () {},
                refreshing: refreshing,
              ),
              locale: locale,
            ),
          );
          // By the button's tooltip: find.byTooltip skips a tooltip kept out
          // of semantics by its theme.
          return tester.getSemantics(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == refresh,
            ),
          );
        }

        // While a refresh runs, the button keeps its name and says it is
        // loading: "Refresh, Loading…, dimmed button". The name is said once:
        // iOS joins a label and a tooltip, and Android before API 28 appends
        // the tooltip, so the tooltip stays out of semantics here.
        expect(
          await refreshButton(refreshing: true),
          isSemantics(
            label: refresh,
            value: loading,
            tooltip: '',
            isButton: true,
            isEnabled: false,
          ),
        );
        // Idle, it is the plain Refresh button again, named by its tooltip.
        expect(
          await refreshButton(refreshing: false),
          isSemantics(
            label: '',
            tooltip: refresh,
            value: '',
            isButton: true,
            isEnabled: true,
          ),
        );
        semantics.dispose();
      },
    );
  }
}
