import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-32 (owner, open-decisions page, 2026-11-08): Scribe's card is grey like a
/// settings card, so Add instructions, a typed instruction and its bulb take
/// the settings cards' `appAccentText` instead of the accent fill (4.31:1).

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'typed',
        input: 'Meeting notes',
        instruction: 'Keep it short',
        title: 'Typed',
        titleEdited: true,
      ),
      ScribeEntry(
        id: 'plain',
        input: 'Meeting notes',
        title: 'Plain',
        titleEdited: true,
      ),
    ],
  );
}

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    final theme = brightness == Brightness.dark
        ? AppTheme.dark()
        : AppTheme.light();
    testWidgets('Add instructions, a typed instruction and its bulb use '
        'appAccentText on the card ($brightness)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scribeControllerProvider.overrideWith(_Scribe.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const ScribeScreen(), theme: theme),
      );
      await tester.pumpAndSettle();

      final ink = AppColors.accentText(brightness);
      expect(
        _contrast(ink, AppColors.surface(brightness)),
        greaterThanOrEqualTo(4.5),
      );

      final add = find.text('Add instructions');
      expect(add, findsOneWidget);
      expect(DefaultTextStyle.of(tester.element(add)).style.color, ink);
      final addBulb = find.descendant(
        of: find.ancestor(of: add, matching: find.byType(TextButton)),
        matching: find.byIcon(Icons.tips_and_updates_outlined),
      );
      expect(IconTheme.of(tester.element(addBulb)).color, ink);

      final typed = find.byWidgetPredicate(
        (w) => w is EditableText && w.controller.text == 'Keep it short',
      );
      expect(tester.widget<EditableText>(typed).style.color, ink);
      final typedBulb = find.descendant(
        of: find.ancestor(of: typed, matching: find.byType(TextField)),
        matching: find.byIcon(Icons.tips_and_updates_outlined),
      );
      expect(tester.widget<Icon>(typedBulb).color, ink);
    });
  }
}
