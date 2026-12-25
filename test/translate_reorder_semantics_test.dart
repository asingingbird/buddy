import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'fixed cards have no Moves; real Move actions still reorder content',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await tester.runAsync(
        () => container
            .read(settingsRepoProvider)
            .setString(
              'translate.history',
              '[{"id":"loaded","src":"Loaded","tgt":""}]',
            ),
      );
      final ctl = container.read(translateControllerProvider.notifier);
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline) &&
            ctl.state.entries.first.id != 'loaded') {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      expect(ctl.state.entries.first.id, 'loaded');
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
          TranslationEntry(id: 'empty', source: ' ', order: 2000),
          TranslationEntry(id: 'b', source: 'Beta', order: 3000),
          TranslationEntry(id: 'blank'),
        ],
        imageEntries: const [],
      );
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pump();

      List<String> listed() =>
          (ctl.state.entries.toList()
                ..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b))))
              .map((e) => e.id)
              .toList();
      // The framework's Move container around a card: the card's own node,
      // or the node just around it.
      SemanticsNode reorderNode(String id) {
        final node = tester.getSemantics(find.byKey(ValueKey(id)));
        return node.getSemanticsData().hasAction(SemanticsAction.customAction)
            ? node
            : node.parent!;
      }

      for (final id in ['blank', 'empty']) {
        final node = reorderNode(id);
        // Dispatch the same custom action a screen reader previously received,
        // even though it must no longer be advertised or handled by this node.
        for (final label in [
          'Move to the start',
          'Move up',
          'Move down',
          'Move to the end',
        ]) {
          tester.semantics.performAction(
            find.semantics.byPredicate((n) => n.id == node.id),
            SemanticsAction.customAction,
            args: CustomSemanticsAction.getIdentifier(
              CustomSemanticsAction(label: label),
            ),
            checkForAction: false,
          );
          await tester.pump();
          expect(listed(), ['a', 'empty', 'b', 'blank']);
          expect(isBlankCard(ctl.state.entries.last), isTrue);
          expect(node.getSemanticsData().customSemanticsActionIds, isEmpty);
        }
      }
      final list = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      list.onReorderItem!(3, 0);
      list.onReorderItem!(1, 0);
      expect(listed(), ['a', 'empty', 'b', 'blank']);

      final b = reorderNode('b');
      tester.semantics.customAction(
        find.semantics.byPredicate((n) => n.id == b.id),
        const CustomSemanticsAction(label: 'Move to the start'),
      );
      await tester.pump();
      expect(listed(), ['b', 'a', 'empty', 'blank']);
      final movedB = reorderNode('b');
      tester.semantics.customAction(
        find.semantics.byPredicate((n) => n.id == movedB.id),
        const CustomSemanticsAction(label: 'Move to the end'),
      );
      await tester.pump();
      expect(listed(), ['a', 'empty', 'b', 'blank']);

      // Becoming placed does not rebuild the blank card's editable ancestry.
      final field = find
          .descendant(
            of: find.byKey(const ValueKey('blank')),
            matching: find.byType(TextField),
          )
          .first;
      await tester.tap(field);
      await tester.enterText(field, 'New text');
      await tester.pump();
      final editable = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      expect(editable.focusNode.hasFocus, isTrue);
      expect(editable.controller.selection.baseOffset, 8);
      expect(
        reorderNode(
          'blank',
        ).getSemanticsData().hasAction(SemanticsAction.customAction),
        isTrue,
      );
      expect(listed(), ['a', 'empty', 'b', 'blank']);
      ctl.setSourceText('b', '');
      await tester.pump();
      expect(
        reorderNode('b').getSemanticsData().customSemanticsActionIds,
        isEmpty,
      );
      // The filter removes only the reorder container's actions, not editing
      // accessibility on any source field, including the emptied card.
      for (final id in ['a', 'empty', 'b', 'blank']) {
        final source = find
            .descendant(
              of: find.byKey(ValueKey(id)),
              matching: find.byType(TextField),
            )
            .first;
        bool hasField(SemanticsNode node) {
          var field =
              node.flagsCollection.isTextField &&
              node.getSemanticsData().hasAction(SemanticsAction.tap);
          node.visitChildren((child) {
            field |= hasField(child);
            return true;
          });
          return field;
        }

        expect(hasField(tester.getSemantics(source)), isTrue, reason: id);
      }

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        container.dispose();
        await db.close();
      });
      semantics.dispose();
    },
  );
}
