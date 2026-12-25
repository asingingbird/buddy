import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-59 line 2: a share file whose tool id is a list nested 100,000 or
/// more deep (200 KB) is checked like any other unknown tool: the checker
/// names the id's kind instead of writing it out, which overflowed the
/// stack and left the import preview an error box.
void main() {
  String nested(int depth) =>
      '{"format":"buddy.agent/2","agent":{"identity":{"name":"x"},'
      '"settings":{"tools":[${'[' * depth}${']' * depth}]}}}';

  CheckResult check(String text) => const AgentChecker().check(
    AgentImportDocument.parse(text, fileName: 'n.bs').document,
    const CheckContext(skills: {}, agents: {}),
    CheckMode.import,
  );

  test('the checker refuses a tool id nested 100,000 or 400,000 lists deep '
      'as an unknown tool, without overflowing', () {
    for (final depth in [100000, 400000]) {
      late CheckResult result;
      expect(() => result = check(nested(depth)), returnsNormally);
      expect(result.ok, isFalse, reason: '$depth');
      expect(result.errors.map((e) => e.path), [
        'agent.settings.tools[0]',
      ], reason: '$depth');
    }
  });

  test('an unknown tool id is named as text, a number or by its kind', () {
    for (final (id, shown) in [
      ('"nope"', "Unknown tool 'nope'. Known tools: "),
      ('5', 'Unknown tool 5. Known tools: '),
      ('[]', 'Unknown tool id (a list). Known tools: '),
      ('{"a":[1]}', 'Unknown tool id (an object). Known tools: '),
    ]) {
      final result = check(
        '{"format":"buddy.agent/2","agent":{"identity":{"name":"x"},'
        '"settings":{"tools":[$id]}}}',
      );
      expect(result.errors.single.message, startsWith(shown), reason: id);
    }
  });

  testWidgets('the import preview of a 100,000-deep tool id lists the '
      'problem and greys Import', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => importAgentOrSkill(
                context,
                ref,
                dropped: XFile.fromData(
                  utf8.encode(nested(100000)),
                  name: 'n.bs',
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (
      var i = 0;
      i < 1200 && find.byType(AlertDialog).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is SettingsSectionLabel && w.label == 'Problems',
      ),
      findsOneWidget,
    );
    final import = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Import'),
    );
    expect(import.onPressed, isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
