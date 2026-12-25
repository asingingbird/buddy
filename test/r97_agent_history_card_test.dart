import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-57.3 A (owner, 2026-11-28): an opened version on an agent's or a
/// skill's History keeps its card's light hairline all round, as every
/// other card that opens in place does (the provider cards, a tool call's
/// details, Thinking): no ExpansionTile lines along its top and bottom.
void main() {
  final app = GlobalKey();

  /// The red, green and blue painted at [at] (logical pixels).
  Future<List<int>> pixel(WidgetTester tester, Offset at) async {
    final boundary =
        app.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final layer = boundary.debugLayer! as OffsetLayer;
    return (await tester.runAsync(() async {
      final image = await layer.toImage(
        Rect.fromLTWH(at.dx.floorToDouble(), at.dy.floorToDouble(), 1, 1),
      );
      final data = await image.toByteData();
      image.dispose();
      return data!.buffer.asUint8List().sublist(0, 3);
    }))!;
  }

  for (final kind in ['agent', 'skill']) {
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      testWidgets('$kind History, $theme: opened, the card is one hairline '
          'all round', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await tester.runAsync(db.close);
        });
        // Two saves: the first is kept as a version.
        final screen = (await tester.runAsync(() async {
          final loader = c.read(agentLoaderProvider);
          if (kind == 'agent') {
            final first = await loader.saveAgent(
              const Agent(
                id: 'tutor',
                name: 'Tutor',
                surface: AgentSurface.chat,
                description: 'Explains.',
                systemPrompt: 'Explain.',
              ),
            );
            final now = await loader.saveAgent(
              first.copyWith(description: 'Explains step by step.'),
            );
            return AgentHistoryScreen.agent(agent: now);
          }
          final first = await loader.saveSkill(
            const Skill(
              id: 'cite',
              name: 'Cite sources',
              description: 'Adds sources.',
              instructions: 'Cite.',
            ),
          );
          final now = await loader.saveSkill(
            first.copyWith(description: 'Adds a source to every fact.'),
          );
          return AgentHistoryScreen.skill(skill: now);
        }))!;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          RepaintBoundary(
            key: app,
            child: l10nProviderHost(
              c,
              screen,
              theme: (dark ? AppTheme.dark : AppTheme.light)(
                font: const AppFont(family: 'Roboto'),
              ),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump(const Duration(milliseconds: 50));
        }
        final hairline = tester
            .element(find.byType(SettingsCard).first)
            .appHairline;
        final want = [
          (hairline.r * 255).round(),
          (hairline.g * 255).round(),
          (hairline.b * 255).round(),
        ];
        Future<Map<String, List<int>>> edges() async {
          final card = tester.getRect(find.byType(SettingsCard).first);
          return {
            'top': await pixel(tester, Offset(card.center.dx, card.top)),
            'bottom': await pixel(
              tester,
              Offset(card.center.dx, card.bottom - 1),
            ),
            'left': await pixel(tester, Offset(card.left, card.center.dy)),
            'right': await pixel(
              tester,
              Offset(card.right - 1, card.center.dy),
            ),
          };
        }

        expect(await edges(), {
          for (final e in ['top', 'bottom', 'left', 'right']) e: want,
        }, reason: 'shut');
        await tester.tap(find.byType(ExpansionTile).first);
        await tester.pumpAndSettle();
        expect(
          find.byType(DiffView, skipOffstage: false),
          findsWidgets,
          reason: 'opened',
        );
        expect(await edges(), {
          for (final e in ['top', 'bottom', 'left', 'right']) e: want,
        }, reason: 'opened');
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
