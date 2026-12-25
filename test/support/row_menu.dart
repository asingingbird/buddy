import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'tooltip_finder.dart';

/// Chooses [item] (its words) in the ⋮ menu of the row named [name] on
/// Settings › Agents, Skills or MCP servers, where it was a button of the
/// row until the owner's MENU-1 A (2026-11-19). The caller pumps after, as
/// after a tap on the button.
Future<void> chooseRowAction(
  WidgetTester tester,
  AppLocalizations l10n,
  String name,
  String item,
) async {
  await tester.tap(findTooltip(l10n.moreActionsNamed(name)).first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(
    find.descendant(of: find.byType(MenuItemButton), matching: find.text(item)),
  );
}
