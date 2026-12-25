import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-38.15: while a search filters the Agents list, a filtered list can't
/// be reordered (the handles hide and a Move would change nothing), so a
/// screen reader is offered no Moves on its rows (TalkBack's Actions,
/// VoiceOver's rotor). Unfiltered, the Moves are there and move the agent.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  /// The Move labels a screen reader offers on [id]'s row: those of the row's
  /// node or the nearest node above it that has any.
  List<String> movesOf(WidgetTester tester, String id) {
    SemanticsNode? node = tester.getSemantics(find.byKey(ValueKey(id)));
    while (node != null &&
        (node.getSemanticsData().customSemanticsActionIds?.isEmpty ?? true)) {
      node = node.parent;
    }
    return [
      for (final action
          in node?.getSemanticsData().customSemanticsActionIds ?? const <int>[])
        CustomSemanticsAction.getAction(action)!.label ?? '',
    ];
  }

  List<String> order(WidgetTester tester, List<String> ids) {
    final shown = [
      for (final id in ids)
        if (find.byKey(ValueKey(id)).evaluate().isNotEmpty)
          (id, tester.getTopLeft(find.byKey(ValueKey(id))).dy),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    return [for (final row in shown) row.$1];
  }

  testWidgets('AGT-38.15 a filtered Agents row offers no Moves; unfiltered '
      'rows do, and they move', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final loader = c.read(agentLoaderProvider);
      for (final (id, name) in const [
        ('a1', 'Alpha'),
        ('a2', 'Bravo'),
        ('a3', 'Charlie'),
      ]) {
        await loader.saveAgent(
          Agent(id: id, name: name, surface: AgentSurface.chat),
        );
      }
      await c.read(agentRegistryProvider.notifier).refresh();
      await c.read(providersControllerProvider.future);
    });
    await tester.pumpWidget(l10nProviderHost(c, const AgentsScreen()));
    await tester.pumpAndSettle();
    expect(
      movesOf(tester, 'a1'),
      containsAll(['Move down', 'Move to the end']),
    );

    // "ha" finds Alpha and Charlie.
    await tester.enterText(find.byType(TextField).first, 'ha');
    await tester.pumpAndSettle();
    expect(order(tester, ['a1', 'a2', 'a3']), ['a1', 'a3']);
    expect(movesOf(tester, 'a1'), isEmpty);
    expect(movesOf(tester, 'a3'), isEmpty);
    // The search field keeps the text and the focus.
    expect(find.text('ha'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<TextField>(),
      isNotNull,
    );

    // Cleared, the Moves are back and move the agent.
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    expect(movesOf(tester, 'a1'), contains('Move down'));
    final node = tester.getSemantics(find.byKey(const ValueKey('a1')));
    var mover = node;
    while (mover.getSemanticsData().customSemanticsActionIds?.isEmpty ?? true) {
      mover = mover.parent!;
    }
    tester.semantics.customAction(
      find.semantics.byPredicate((n) => n.id == mover.id),
      const CustomSemanticsAction(label: 'Move down'),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(order(tester, ['a1', 'a2', 'a3']), ['a2', 'a1', 'a3']);
    semantics.dispose();
  });
}
