import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart'
    show WorkshopTarget;
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

void main() {
  // Owner, 2026-11-14: Agents and Skills are pages of their own in Settings
  // and the Workshop a tool; each still names its own creation action.
  late AppDatabase db;
  late ProviderContainer container;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<AppLocalizations> pump(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      l10nProviderHost(container, page, theme: AppTheme.light()),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byWidget(page)));
  }

  // Each page's round New button fans out Import, Workshop and From scratch
  // (owner, 2026-11-21).
  testWidgets('Settings › Agents offers New agent: Import, Workshop, From '
      'scratch, which opens the editor', (tester) async {
    final l10n = await pump(tester, const AgentsScreen());
    expect(newButton(l10n.agentNew), findsOneWidget);
    expect(newButton(l10n.skillNew), findsNothing);
    await openNewButton(tester, l10n.agentNew);
    for (final action in [
      l10n.agentImport,
      l10n.agentNewInWorkshop,
      l10n.agentNewFromScratch,
    ]) {
      expect(findTooltip(action), findsOneWidget, reason: action);
    }
    await tester.tap(findTooltip(l10n.agentNewFromScratch));
    await tester.pumpAndSettle();
    expect(find.byType(AgentEditorScreen), findsOneWidget);
  });

  testWidgets('Settings › Skills offers New skill: From scratch opens the '
      'editor', (tester) async {
    final l10n = await pump(tester, const SkillsScreen());
    expect(newButton(l10n.skillNew), findsOneWidget);
    expect(newButton(l10n.agentNew), findsNothing);
    await chooseNew(tester, l10n.skillNew, l10n.agentNewFromScratch);
    await tester.pumpAndSettle();
    expect(find.byType(SkillEditorScreen), findsOneWidget);
  });

  testWidgets('the Workshop tool starts a new session from its bar and its '
      'History', (tester) async {
    await tester.runAsync(() async {
      await AgentRepo(db).upsert(
        const Agent(id: 'coach', name: 'Coach', surface: AgentSurface.chat),
      );
      // A model the Workshop can use, so it shows its Working on line.
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
    });
    // Each New session leaves a session on Coach for one on New agent
    // (AGT-59 line 13: counting the buttons passed with them doing nothing).
    Future<AppLocalizations> onCoach() async {
      await tester.pumpWidget(const SizedBox());
      final l10n = await pump(
        tester,
        const WorkshopScreen(
          inTab: true,
          target: WorkshopTarget('agent', 'coach'),
        ),
      );
      // The library and the session are read outside the test's clock.
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(find.text('Working on: Coach'), findsOneWidget);
      return l10n;
    }

    var l10n = await onCoach();
    expect(findTooltip(l10n.workshopNewSession), findsOneWidget);
    await tester.tap(findTooltip(l10n.workshopNewSession));
    await tester.pumpAndSettle();
    expect(find.text('Working on: New agent'), findsOneWidget);

    l10n = await onCoach();
    await tester.tap(findTooltip(l10n.chatHistory));
    await tester.pumpAndSettle();
    expect(findTooltip(l10n.workshopNewSession), findsNWidgets(2));
    await tester.tap(findTooltip(l10n.workshopNewSession).last);
    await tester.pumpAndSettle();
    expect(find.text('Working on: New agent'), findsOneWidget);
  });
}
