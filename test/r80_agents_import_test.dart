import 'dart:convert';

import 'package:buddy/core/text_cut.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'AGT-48 import preview never shapes a giant title or body character',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final giant = 'a${'\u0301' * 2000}';
      final text = jsonEncode({
        'format': 'buddy.agent/2',
        'agent': {
          'identity': {'name': giant, 'avatar': giant},
          'instructions': giant,
          'skills': [
            {
              'new': {'name': giant, 'instructions': giant},
            },
          ],
        },
      });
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
                    utf8.encode(text),
                    name: 'hostile.bs',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      for (final widget in tester.widgetList<Text>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Text),
        ),
      )) {
        expect(
          hasOversizedCharacter(widget.data ?? ''),
          isFalse,
          reason: widget.data,
        );
      }
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Import'),
      );
      expect(button.onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
