import 'package:buddy/data/db/database.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'sources_tool_integration_test.dart' as fixtures;
import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'dictionary fetch shows progress only; AI fallback retains Stop',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = fixtures.sourceFixtureContainer(db);
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final controller = c.read(dictionaryControllerProvider.notifier);
      controller.state = const DictState(
        phase: DictPhase.working,
        word: 'serendipity',
      );
      await tester.pumpWidget(
        l10nProviderHost(c, const DictionaryScreen(), theme: l10nTheme()),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(CircleStopButton), findsNothing);
      controller.state = const DictState(
        phase: DictPhase.aiFallback,
        word: 'glimmerish',
      );
      await tester.pump();
      expect(find.byType(CircleStopButton), findsOneWidget);
      expect(
        tester.widget<CircleStopButton>(find.byType(CircleStopButton)).diameter,
        28,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
