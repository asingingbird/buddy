import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

/// The tick alone marks the chosen category or unit in Convert's picker
/// sheet, as in the agent picker, the model picker, the voice picker and
/// Call's Language and Level tabs (REG-232, XC-41.13, XC-41.19, XC-45.4): the
/// chosen row's name keeps the rows' text colour instead of the primary blue.
void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  for (final dark in [false, true]) {
    testWidgets('XC-45 Convert\'s chosen category and unit keep the rows\' '
        'text colour (${dark ? 'dark' : 'light'})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
          ],
          child: l10nHost(const ConvertScreen(), theme: theme),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.tap(find.text(l10n.convertUnitsTab));
      await tester.pumpAndSettle();

      Color? titleColor(Finder tile) {
        final label = (tester.widget<ListTile>(tile).title! as Text).data!;
        return tester
            .renderObject<RenderParagraph>(
              find.descendant(of: tile, matching: find.text(label)),
            )
            .text
            .style
            ?.color;
      }

      // The category sheet, then the From unit's sheet.
      for (final (sheet, field) in [('category', 0), ('unit', 1)]) {
        await tester.tap(find.byIcon(Icons.arrow_drop_down).at(field));
        await tester.pumpAndSettle();
        Finder row({required bool selected}) => find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byWidgetPredicate(
            (w) => w is ListTile && w.selected == selected,
            description: '${selected ? 'the chosen' : 'another'} $sheet row',
          ),
        );
        final chosen = row(selected: true);
        expect(chosen, findsOneWidget, reason: sheet);
        final other = row(selected: false).first;
        final chosenColor = titleColor(chosen);
        expect(chosenColor, titleColor(other), reason: '$sheet: same as rows');
        expect(chosenColor, isNot(theme.colorScheme.primary), reason: sheet);
        // The tick marks the choice.
        final tick = find.descendant(
          of: chosen,
          matching: find.byIcon(AppIcons.statusCheck),
        );
        expect(tick, findsOneWidget, reason: sheet);
        expect(
          tester.widget<Icon>(tick).color,
          theme.colorScheme.primary,
          reason: sheet,
        );
        await tester.tap(chosen);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing, reason: sheet);
      }
    });
  }
}
