import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/l10n_host.dart';

/// A tool tile renders the destination's label, and [NavDestination.label] is
/// compile-time English (the registry is const data whose `id` is what gets
/// persisted). Rendering that field directly put English words — 'Weather',
/// 'Convert' — on the Tools hub and the Navigation editor grid in a Chinese UI.
/// The tile must resolve the label through [navLabelOf] at RENDER time instead,
/// which is the same resolution the nav bar already uses.
void main() {
  Future<void> pumpTile(
    WidgetTester tester,
    NavDestination dest, {
    required Locale locale,
  }) => tester.pumpWidget(
    l10nHost(
      Center(
        child: SizedBox(width: 150, height: 150, child: ToolTile(dest: dest)),
      ),
      locale: locale,
      scaffold: true,
    ),
  );

  testWidgets('a tile renders the catalog label, not the registry English', (
    tester,
  ) async {
    final weather = navDestinationOf('weather')!;
    await pumpTile(tester, weather, locale: const Locale('zh'));

    expect(
      find.text(weather.label),
      findsNothing,
      reason: 'the const registry label is English and must not render as-is',
    );
    expect(find.text('天气'), findsOneWidget);
  });

  testWidgets('no tool tile shows Latin copy in a Chinese UI, but OCR', (
    tester,
  ) async {
    for (final d in navRegistry) {
      await pumpTile(tester, d, locale: const Locale('zh'));
      final rendered = tester.widget<Text>(find.byType(Text)).data!;
      if (d.id == 'ocr') {
        // OCR is the tool's Chinese name too (owner, 2026-11-28, XC-72.11
        // note: "use OCR, even for chinese"), from the catalog.
        expect(rendered, 'OCR');
        continue;
      }
      expect(
        RegExp(r'[A-Za-z]').hasMatch(rendered),
        isFalse,
        reason: 'tool tile "${d.id}" renders "$rendered" in a Chinese UI',
      );
    }
  });

  testWidgets('English still renders the English catalog label', (
    tester,
  ) async {
    final convert = navDestinationOf('convert')!;
    await pumpTile(tester, convert, locale: const Locale('en'));
    expect(find.text('Convert'), findsOneWidget);
  });

  for (final locale in ['en', 'zh']) {
    for (final width in [390.0, 1280.0]) {
      for (final osScale in [1.0, 2.0]) {
        testWidgets('all $locale tool labels fit one line at $width/$osScale', (
          tester,
        ) async {
          await tester.binding.setSurfaceSize(Size(width, 6000));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final semantics = tester.ensureSemantics();
          try {
            final tools = [
              for (final d in navRegistry)
                if (d.id != 'tools' && d.id != 'settings') d,
            ];
            ({int columns, double tileEdge})? previousMetrics;
            double? initialIconSize;
            for (final uiSize in [10.0, 20.0]) {
              late ({int columns, double tileEdge}) metrics;
              await tester.pumpWidget(
                l10nHost(
                  MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 6000),
                      textScaler: TextScaler.linear(osScale),
                    ),
                    child: Builder(
                      builder: (context) => Theme(
                        data: Theme.of(context).copyWith(
                          textTheme: Theme.of(context).textTheme.copyWith(
                            labelSmall: Theme.of(
                              context,
                            ).textTheme.labelSmall!.copyWith(fontSize: uiSize),
                          ),
                        ),
                        child: Builder(
                          builder: (context) {
                            final l10n = AppLocalizations.of(context);
                            final minimumEdge = ToolTile.minimumEdgeFor(
                              context,
                              tools.map((d) => navLabelOf(l10n, d)),
                            );
                            metrics = ToolsHubScreen.gridMetricsFor(
                              width,
                              minimumTileEdge: minimumEdge,
                            );
                            expect(
                              metrics.tileEdge,
                              greaterThanOrEqualTo(minimumEdge),
                            );
                            expect(
                              metrics.columns,
                              lessThanOrEqualTo(
                                ToolsHubScreen.gridMetricsFor(width).columns,
                              ),
                            );
                            return SingleChildScrollView(
                              // The hub's grid padding.
                              padding: const EdgeInsets.all(ToolsHubScreen.pad),
                              child: Wrap(
                                spacing: AppSpacing.md,
                                runSpacing: AppSpacing.md,
                                children: [
                                  for (final d in tools)
                                    SizedBox(
                                      width: metrics.tileEdge,
                                      height: metrics.tileEdge,
                                      child: ToolTile(dest: d, onTap: () {}),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  locale: Locale(locale),
                  scaffold: true,
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
              if (previousMetrics != null) expect(metrics, previousMetrics);
              previousMetrics = metrics;
              for (final tile in find.byType(ToolTile).evaluate()) {
                final tileFinder = find.byWidget(tile.widget);
                final label = find.descendant(
                  of: tileFinder,
                  matching: find.byType(Text),
                );
                final text = tester.widget<Text>(label);
                expect(text.style!.fontSize, ToolTile.labelFontSize);
                expect(
                  text.style!.fontWeight,
                  ToolTile.labelStyle(tile).fontWeight,
                );
                expect(text.maxLines, 1);
                expect(text.softWrap, isFalse);
                final painter = TextPainter(
                  text: TextSpan(text: text.data, style: text.style),
                  textDirection: Directionality.of(tile),
                  textScaler: MediaQuery.textScalerOf(tile),
                  maxLines: 1,
                )..layout();
                final labelRect = tester.getRect(label);
                final tileRect = tester.getRect(tileFinder);
                // The rect's width is a difference of window positions,
                // which can lose the last bit of a centred label's width.
                expect(
                  painter.width,
                  lessThanOrEqualTo(labelRect.width + 1e-9),
                );
                expect(tileRect.contains(labelRect.topLeft), isTrue);
                expect(tileRect.contains(labelRect.bottomRight), isTrue);
                painter.dispose();
                final icon = find.descendant(
                  of: tileFinder,
                  matching: find.byType(Icon),
                );
                final iconSize = tester.widget<Icon>(icon).size;
                initialIconSize ??= iconSize;
                expect(iconSize, initialIconSize);
                final accessibleTile = find.descendant(
                  of: tileFinder,
                  matching: find.byWidgetPredicate(
                    (widget) =>
                        widget is Semantics &&
                        widget.properties.label == text.data,
                  ),
                );
                expect(accessibleTile, findsOneWidget);
                expect(
                  tester.getSemantics(accessibleTile),
                  matchesSemantics(
                    label: text.data!,
                    isButton: true,
                    hasTapAction: true,
                  ),
                );
              }
            }
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  }
}
