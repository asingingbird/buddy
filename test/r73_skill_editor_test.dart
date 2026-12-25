import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/check_issue_text.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Round 73: the fifteenth review's skill editor lines (REG-267 line 19,
/// AGT-44 line 2).
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    test('REG-267 line 19: the skill description limit is written 65,536, '
        'as the app writes counts, in ${locale.languageCode}', () {
      final l10n = lookupAppLocalizations(locale);
      final text = checkIssueText(
        l10n,
        const CheckIssue('description', 'At most 65536 characters, please.'),
      );
      expect(text, l10n.agtCheckLength(l10n.agentDescription, '65,536'));
      expect(text, isNot(contains('65536')));
      // Limits under a thousand read as before.
      expect(
        checkIssueText(
          l10n,
          const CheckIssue('agent.identity.name', 'At most 60 characters.'),
        ),
        l10n.agtCheckLength(l10n.agentName, '60'),
      );
    });
  }

  group('AGT-44 line 2: a description pasted with line breaks', () {
    late AppDatabase db;
    late ProviderContainer container;
    String clipboard = '';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await container.read(agentRegistryProvider.future);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<TextEditingController> editor(WidgetTester tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': clipboard},
          'Clipboard.hasStrings' => {'value': clipboard.isNotEmpty},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const SkillEditorScreen()),
      );
      await tester.pumpAndSettle();
      return tester
          .widgetList<TextField>(find.byType(TextField))
          .elementAt(1)
          .controller!;
    }

    Finder description() => find.byType(TextField).at(1);

    testWidgets('Ctrl+V turns each line break into a space', (tester) async {
      final field = await editor(tester);
      await tester.tap(description());
      await tester.pump();
      clipboard = 'Use for one-line\nclosers\r\nand\rsign-offs';
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(field.text, 'Use for one-line closers and sign-offs');
      expect(
        field.selection,
        TextSelection.collapsed(offset: field.text.length),
      );
    });

    testWidgets('pasting over a selection leaves the caret after the pasted '
        'text, as other fields do', (tester) async {
      final field = await editor(tester);
      await tester.tap(description());
      await tester.pump();
      field.value = const TextEditingValue(
        text: 'Hello world',
        selection: TextSelection(baseOffset: 6, extentOffset: 11),
      );
      await tester.pump();
      clipboard = 'big\nplanet';
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(field.text, 'Hello big planet');
      expect(field.selection, const TextSelection.collapsed(offset: 16));
    });

    testWidgets("the text menu's Paste turns each line break into a space", (
      tester,
    ) async {
      final field = await editor(tester);
      field.text = 'Start: ';
      await tester.pump();
      clipboard = 'a\nb';
      await tester.longPress(description());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(field.text, 'Start: a b');
      expect(find.text('Paste'), findsNothing, reason: 'the menu closes');
    });

    testWidgets("the desktop right-click menu's Paste does too", (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final field = await editor(tester);
        await tester.tap(description());
        await tester.pump();
        clipboard = 'one-line\nclosers';
        await tester.tap(description(), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Paste'));
        await tester.pumpAndSettle();
        expect(field.text, 'one-line closers');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
