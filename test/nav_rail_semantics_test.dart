import 'package:buddy/app/nav_rail_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'interactive navigation item exposes button, tap action, and selected semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavRailButton(
              item: NavItem(
                id: 'chat',
                icon: Icons.chat_outlined,
                activeIcon: Icons.chat,
                label: 'Chat',
                selected: true,
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      );

      expect(
        tester.getSemantics(find.bySemanticsLabel('Chat')),
        matchesSemantics(
          label: 'Chat',
          isButton: true,
          hasTapAction: true,
          hasSelectedState: true,
          isSelected: true,
        ),
      );

      await tester.tap(find.bySemanticsLabel('Chat'));
      expect(tapped, isTrue);

      semantics.dispose();
    },
  );

  testWidgets(
    'preview-only navigation item does not advertise button role or tap action',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NavRailButton(
              item: NavItem(
                id: 'chat',
                icon: Icons.chat_outlined,
                activeIcon: Icons.chat,
                label: 'Chat',
                selected: false,
                onTap: null,
              ),
            ),
          ),
        ),
      );

      expect(
        tester.getSemantics(find.bySemanticsLabel('Chat')),
        matchesSemantics(
          label: 'Chat',
          isButton: false,
          hasTapAction: false,
          hasSelectedState: true,
          isSelected: false,
        ),
      );
      semantics.dispose();
    },
  );
}
