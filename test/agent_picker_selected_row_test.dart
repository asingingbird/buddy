import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-45.4: the tick alone marks the chosen agent, as in the model picker,
/// the voice picker and Call's Language and Level tabs (REG-232, XC-41.13,
/// XC-41.19); the chosen row's name and model line keep the rows' text
/// colours instead of the primary blue, 4.25:1 on a light sheet.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  for (final dark in [false, true]) {
    testWidgets('XC-45.4 the chosen agent keeps the rows\' text colours '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final (id, name) in [('a1', 'Tutor'), ('a2', 'Editor')]) {
        await container
            .read(agentsProvider.notifier)
            .save(Agent(id: id, name: name, surface: AgentSurface.chat));
      }
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAgentPicker(
                context,
                surface: AgentSurface.chat,
                selectedId: 'a1',
                onSelected: (_) {},
              ),
              child: const Text('open'),
            ),
          ),
          theme: theme,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(const Locale('en'));
      Finder tile(String name) =>
          find.ancestor(of: find.text(name), matching: find.byType(ListTile));
      Color? color(Finder text) =>
          tester.renderObject<RenderParagraph>(text).text.style?.color;
      Color? subtitleColor(String name) => color(
        find.descendant(
          of: tile(name),
          matching: find.text(l10n.agentModelAny),
        ),
      );

      final chosen = color(find.text('Tutor'));
      expect(chosen, color(find.text('Editor')), reason: 'same as other rows');
      expect(chosen, isNot(theme.colorScheme.primary));
      final chosenSubtitle = subtitleColor('Tutor');
      expect(chosenSubtitle, subtitleColor('Editor'));
      expect(chosenSubtitle, isNot(theme.colorScheme.primary));
      // The row still tells screen readers it is the chosen one.
      expect(tester.widget<ListTile>(tile('Tutor')).selected, isTrue);
      // The tick marks the choice.
      expect(
        find.descendant(
          of: tile('Tutor'),
          matching: find.byIcon(AppIcons.statusCheck),
        ),
        findsOneWidget,
      );
    });
  }
}
