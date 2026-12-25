import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

/// The Convert tab bar is 38 px tabs at the default text size and grows with
/// it (DESIGN.md's compact-target exceptions; the Agents tabs once checked
/// beside it are gone, owner, 2026-11-14). Before, both bars
/// kept a fixed `Tab(height: 38)`, so at Text size 20 with the largest system
/// text on a 360 dp phone "Currency" lost its last letter to the fade and
/// "Units", 货币 and 单位 were cut at the bottom (Android 15 emulator). Now the
/// tab grows by as much as its label's line does, and a word wider than its
/// tab is drawn smaller, whole.
///
/// The fonts a phone draws with (support/real_fonts.dart), for real widths:
/// Roboto, and Noto Sans CJK SC drawing Chinese a full em wide.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts();
  });

  Future<void> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    required double scale,
    required double textSize,
    required Locale locale,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nHost(
          screen,
          locale: locale,
          theme: AppTheme.light(themeSize: textSize),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Every label is drawn whole inside its tab: no line cut at the bottom,
  /// no letter faded at the end.
  void expectWholeLabels(WidgetTester tester, List<String> labels) {
    for (final label in labels) {
      final text = find.descendant(
        of: find.byType(TabBar),
        matching: find.text(label),
      );
      final paragraph = tester.renderObject<RenderParagraph>(text);
      expect(
        paragraph.textSize.height,
        lessThanOrEqualTo(paragraph.size.height + 0.01),
        reason: '$label: cut at the bottom',
      );
      expect(
        paragraph.textSize.width,
        lessThanOrEqualTo(paragraph.size.width + 0.01),
        reason: '$label: cut at the end',
      );
      final tab = tester.getRect(
        find.ancestor(of: text, matching: find.byType(Tab)),
      );
      // What is drawn: the label, or the box that draws it smaller.
      final fitted = find.ancestor(of: text, matching: find.byType(FittedBox));
      final drawn = tester.getRect(fitted.evaluate().isEmpty ? text : fitted);
      expect(drawn.left, greaterThanOrEqualTo(tab.left - 0.01), reason: label);
      expect(drawn.right, lessThanOrEqualTo(tab.right + 0.01), reason: label);
      expect(drawn.top, greaterThanOrEqualTo(tab.top - 0.01), reason: label);
      expect(drawn.bottom, lessThanOrEqualTo(tab.bottom + 0.01), reason: label);
    }
  }

  double tabHeight(WidgetTester tester) =>
      tester.getSize(find.byType(Tab).first).height;

  final screens = <(String, Widget, List<String> Function(AppLocalizations))>[
    (
      'Convert',
      const ConvertScreen(),
      (l10n) => [l10n.convertCurrencyTab, l10n.convertUnitsTab],
    ),
  ];

  for (final (name, screen, labelsOf) in screens) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('$name\'s tabs are 38 px at the default text '
          '(${locale.languageCode})', (tester) async {
        await pumpScreen(
          tester,
          screen,
          scale: 1,
          textSize: UiTextSizeNotifier.defaultSize,
          locale: locale,
        );
        expect(tabHeight(tester), 38);
        expectWholeLabels(tester, labelsOf(l10n));
      });

      for (final scale in const [1.5, 2.0]) {
        testWidgets('$name\'s tab labels stay whole on a 360 px phone at '
            'Text size 20 and OS text ×$scale (${locale.languageCode})', (
          tester,
        ) async {
          await pumpScreen(
            tester,
            screen,
            scale: scale,
            textSize: UiTextSizeNotifier.maxSize,
            locale: locale,
          );
          expectWholeLabels(tester, labelsOf(l10n));
          expect(tabHeight(tester), greaterThan(38));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
