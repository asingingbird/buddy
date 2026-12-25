import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'APP-23 PanelDropdown root overlay keeps rows and blocks background',
    (tester) async {
      final handle = tester.ensureSemantics();
      var selected = 'Low';
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: Column(
              children: [
                const Text('Background sentinel'),
                StatefulBuilder(
                  builder: (context, setState) => PanelDropdown<String>(
                    value: selected,
                    options: const ['Low', 'High'],
                    label: (value) => value,
                    semanticLabel: 'Effort',
                    onSelected: (value) => setState(() => selected = value),
                    width: 200,
                    groupId: 'panel',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      final nodes = <SemanticsNode>[];
      bool collect(SemanticsNode node) {
        nodes.add(node);
        node.visitChildren(collect);
        return true;
      }

      var root = tester.getSemantics(
        find.byKey(const ValueKey('panel-dropdown-list')),
      );
      while (root.parent != null) {
        root = root.parent!;
      }
      collect(root);
      expect(nodes.any((node) => node.label == 'Background sentinel'), isFalse);
      expect(find.bySemanticsLabel('Dismiss'), findsOneWidget);
      expect(find.bySemanticsLabel('High'), findsOneWidget);
      expect(
        nodes.any(
          (node) =>
              node.label == 'Effort' &&
              node.getSemanticsData().flagsCollection.scopesRoute &&
              node.getSemanticsData().flagsCollection.namesRoute,
        ),
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'High');
      expect(find.bySemanticsLabel('Background sentinel'), findsOneWidget);
      await tester.tap(find.text('High'));
      await tester.pumpAndSettle();
      nodes.clear();
      root = tester.getSemantics(
        find.byKey(const ValueKey('panel-dropdown-list')),
      );
      while (root.parent != null) {
        root = root.parent!;
      }
      collect(root);
      final dismissNodes = nodes
          .where((node) => node.label == 'Dismiss')
          .toList();
      expect(
        dismissNodes,
        hasLength(1),
        reason: 'Dismiss must be attached to the live semantics tree',
      );
      final dismiss = dismissNodes.single;
      dismiss.owner!.performAction(dismiss.id, SemanticsAction.dismiss);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('panel-dropdown-list')), findsNothing);
      handle.dispose();
    },
  );
}
