import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'APP-23 panel route and Dismiss stay separate under notification scope ${locale.languageCode}',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        final label = locale.languageCode == 'zh' ? '思考强度' : 'Effort';
        final dismissLabel = locale.languageCode == 'zh' ? '关闭' : 'Dismiss';
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () {},
                    child: const Text('Background sentinel'),
                  ),
                  PanelDropdown<String>(
                    value: 'Low',
                    options: const ['Low', 'High'],
                    label: (s) => s,
                    onSelected: (_) {},
                    width: 200,
                    groupId: 'panel',
                    semanticLabel: label,
                  ),
                ],
              ),
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Low'));
        await tester.pumpAndSettle();
        final nodes = <SemanticsNode>[];
        void visit(SemanticsNode node) {
          nodes.add(node);
          node.visitChildren((child) {
            visit(child);
            return true;
          });
        }

        // Walk only attached semantics from the actual app root.
        final listNode = tester.getSemantics(
          find.byKey(const ValueKey('panel-dropdown-list')),
        );
        expect(listNode.owner, isNotNull);
        visit(listNode.owner!.rootSemanticsNode!);
        expect(nodes.any((n) => n.label == 'Background sentinel'), isFalse);
        final route = nodes.singleWhere((n) => n.label == label);
        expect(route.getSemanticsData().flagsCollection.namesRoute, isTrue);
        expect(route.getSemanticsData().flagsCollection.scopesRoute, isTrue);
        final dismiss = nodes.singleWhere((n) => n.label == dismissLabel);
        expect(dismiss.owner, isNotNull);
        expect(
          dismiss.getSemanticsData().hasAction(SemanticsAction.dismiss),
          isTrue,
        );
        dismiss.owner!.performAction(dismiss.id, SemanticsAction.dismiss);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('panel-dropdown-list')), findsNothing);
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await db.close();
        semantics.dispose();
      },
    );
  }
}
