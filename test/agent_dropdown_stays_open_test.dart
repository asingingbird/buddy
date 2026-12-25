import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Picking an agent from the options dropdown must leave the dropdown open.
///
/// The agent picker is a sheet raised FROM the dropdown. The user came there
/// to change settings and may carry on changing others, so choosing an agent
/// is one step of that, not the end of it.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    // The options line only draws its cells for a model with known
    // capabilities, so a real chat model is configured and selected.
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4o',
        displayName: 'GPT-4o',
        caps: ent.ModelCapabilities(acceptsTemperature: true),
      ),
    );
    await container.read(providersControllerProvider.future);
    container.read(chatControllerProvider.notifier).setModel('p1/m1');
    await container
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            settings: AgentSettings(temperature: 0.7, temperatureSet: true),
          ),
        );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets('choosing an agent keeps the options dropdown open', (
    tester,
  ) async {
    // Wide enough that the options line shows every cell rather than folding
    // into the single settings button.
    const size = Size(1200, 1600);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: size),
        child: l10nProviderHost(container, const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // The dropdown's section labels are drawn in capitals; its agent section
    // being on screen is how the test knows the dropdown is open.
    final dropdown = find.text('AGENTS');

    // Open the dropdown from the options line.
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
    expect(dropdown, findsOneWidget, reason: 'dropdown is open');

    // Open the agent picker from the dropdown's agent row and choose.
    await tester.tap(find.text('No agent'));
    await tester.pumpAndSettle();
    expect(find.text('Choose agent'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Tutor'));
    await tester.pumpAndSettle();

    // The choice took effect…
    expect(container.read(chatControllerProvider).agentId, 'a1');
    // …the picker is gone…
    expect(find.text('Choose agent'), findsNothing);
    // …and the dropdown is still there, showing the new agent, ready for the
    // next setting.
    expect(dropdown, findsOneWidget, reason: 'dropdown stays open');
    expect(
      find.descendant(of: find.byType(ListTile), matching: find.text('Tutor')),
      findsOneWidget,
    );
    expect(find.byIcon(AppIcons.agent), findsWidgets);
    final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
    expect(find.text(l10n.agentEdit), findsNothing);
    // Improve is in the agent picker now, never in the dropdown.
    expect(find.text(l10n.agentImprove), findsNothing);
    expect(findTooltip(l10n.agentImprove), findsNothing);
    // Reset to agent is a button at the agent row's end, there only after
    // an override.
    final reset = find.descendant(
      of: find.byType(ListTile),
      matching: findTooltip(l10n.agentResetToAgent),
    );
    expect(reset, findsNothing, reason: 'Reset requires an override');
    final ctl = container.read(chatControllerProvider.notifier);
    ctl.setTemperature(0.3);
    await tester.pumpAndSettle();
    expect(find.text(l10n.agentEdit), findsNothing);
    expect(reset, findsOneWidget);
    expect(find.text(l10n.agentResetToAgent), findsNothing, reason: 'no row');
    // The whole button: its tooltip wraps only the painted highlight.
    expect(
      tester
          .getSize(find.ancestor(of: reset, matching: find.byType(IconButton)))
          .height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(ctl.agentOverridden, isFalse);
    expect(reset, findsNothing);
    expect(dropdown, findsOneWidget);
  });

  testWidgets('narrow, the agent folds into the dropdown of the one '
      'settings button', (tester) async {
    const size = Size(380, 800);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: size),
        child: l10nProviderHost(container, const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // No agent cell and no agent head: one plain settings button.
    expect(find.byType(CapabilityBar), findsNothing);
    final button = find.byType(FoldedCapabilityButton);
    expect(button, findsOneWidget);
    expect(
      find.descendant(of: button, matching: find.byIcon(AppIcons.agent)),
      findsNothing,
    );

    // The agent is in the dropdown it opens.
    container.read(chatControllerProvider.notifier).setAgent('a1');
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('AGENTS'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ListTile), matching: find.text('Tutor')),
      findsOneWidget,
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
    expect(find.text(l10n.agentEdit), findsNothing);
    expect(find.text(l10n.agentImprove), findsNothing);
    expect(findTooltip(l10n.agentResetToAgent), findsNothing);
  });
}
