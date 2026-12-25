import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  // Chat, Draw, the Workshop and the other tools all name their model button
  // with this one widget.
  for (final (name, onTap) in [
    ('Fake Slow', () {}),
    ('选择模型', null),
    ('a-very-long-model-name-that-scrolls-inside-the-bar-2026-11-10', () {}),
  ]) {
    testWidgets('model button carries its visible name: $name', (tester) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: IntrinsicWidth(
                child: ScrollableModelBar(label: name, onTap: onTap),
              ),
            ),
          ),
          scaffold: true,
        ),
      );
      // Android's content description is the node's label, or its tooltip
      // when it has none: the button's own node must carry the name.
      final node = tester.getSemantics(find.byType(TextButton));
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), onTap != null);
      expect(data.label, name);
      // The name is read once: no separate text or scroll node inside it,
      // and no second copy as an outer tooltip.
      var children = 0;
      node.visitChildren((_) {
        children++;
        return true;
      });
      expect(children, 0);
      expect(data.tooltip, isEmpty);
      expect(find.bySemanticsLabel(name), findsOneWidget);
      semantics.dispose();
    });
  }
}
