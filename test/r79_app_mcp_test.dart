import 'dart:ui' show Tristate;

import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('APP-24.3 360 has two columns while 320 has one', () {
    // The hub's 16 px padding (the layer rule), the Navigation editor's 24.
    expect(ToolsHubScreen.gridMetricsFor(360), (columns: 2, tileEdge: 156.0));
    expect(ToolsHubScreen.gridMetricsFor(320).columns, 1);
    expect(ToolsHubScreen.gridMetricsFor(360, pad: 24), (
      columns: 2,
      tileEdge: 148.0,
    ));
    expect(ToolsHubScreen.gridMetricsFor(320, pad: 24).columns, 1);
  });
  testWidgets('XC-61.1 settings labels are heading nodes', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(home: SettingsSectionLabel(label: 'Appearance')),
    );
    expect(
      tester
          .getSemantics(find.byType(SettingsSectionLabel))
          .getSemanticsData()
          .flagsCollection
          .isHeader,
      isTrue,
    );
    handle.dispose();
  });
  testWidgets('APP-23 picker announces state and offers Dismiss', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: MenuPickerField<String>.pill(
              value: 'Low',
              items: const ['Low', 'High'],
              itemLabel: (s) => s,
              semanticLabel: 'Effort',
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    final trigger = find.byType(MenuPickerField<String>);
    expect(
      tester
          .getSemantics(trigger)
          .getSemanticsData()
          .flagsCollection
          .isExpanded,
      Tristate.isFalse,
    );
    await tester.tap(find.text('Low'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Dismiss'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(trigger)
          .getSemanticsData()
          .flagsCollection
          .isExpanded,
      Tristate.isFalse,
    );
    handle.dispose();
  });
}
