import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'tooltip_finder.dart';

/// A library page's round New button, named [newLabel] ("New agent").
Finder newButton(String newLabel) => find.descendant(
  of: find.byType(SpeedDialButton),
  matching: findTooltip(newLabel),
);

/// Opens a library page's New button (Settings › Agents, Skills, MCP
/// servers), whose ways to make one fan out around it, and lets them
/// finish coming out.
Future<void> openNewButton(WidgetTester tester, String newLabel) async {
  await tester.tap(newButton(newLabel));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Opens the New button and chooses the way named [action] ("Import",
/// "Workshop", "From scratch").
Future<void> chooseNew(
  WidgetTester tester,
  String newLabel,
  String action,
) async {
  await openNewButton(tester, newLabel);
  await tester.tap(findTooltip(action).last);
  await tester.pump();
}
