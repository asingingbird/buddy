import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// DESIGN.md §7: a library row's title never breaks inside a word. At 320 px
/// and text ×2 a one-word name too wide for the row is drawn smaller on one
/// line, not split as "humanize" / "r". "humanizer" was too wide beside the
/// three buttons a row had; beside its ⋮ it fits (131 px in 172), so the
/// Skills name is a longer word.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// The lines the paragraph drawing exactly [text] takes.
  int linesOf(WidgetTester tester, String text) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == text,
      ),
    );
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    return {for (final b in boxes) b.top.round()}.length;
  }

  // Agents' title is cut with an ellipsis where its one word can't fit
  // ("Summarization", 189 px in 186 here): it is never split, but not whole.
  // Large text on a small screen is accepted debt (§7, §8), so only the
  // Skills title is held to whole.
  for (final (library, promise) in const [
    ('Skills', 'stays whole'),
    ('Agents', 'is never split across lines'),
  ]) {
    testWidgets('$library: a one-word name $promise at 320 px, text ×2', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640) * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        await c
            .read(agentRepoProvider)
            .upsertSkill(
              const Skill(
                id: 'h',
                name: 'internationalization',
                instructions: 'x',
              ),
            );
        await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'p',
                name: 'Summarization',
                surface: AgentSurface.chat,
              ),
            );
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          library == 'Skills' ? const SkillsScreen() : const AgentsScreen(),
          // A null family is the platform's (Roboto on Android).
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
      );
      await tester.pumpAndSettle();
      final name = library == 'Skills'
          ? 'internationalization'
          : 'Summarization';
      expect(linesOf(tester, name), 1);
      if (library == 'Skills') {
        // Whole, not cut short with an ellipsis: drawn smaller, every letter
        // inside the width the title was laid out in.
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == name,
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          paragraph.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(paragraph.size.width + 0.5),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
}
