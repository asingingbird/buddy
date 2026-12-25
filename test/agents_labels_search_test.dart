import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'model',
        providerId: 'p',
        apiName: 'api',
        displayName: 'Helper',
        caps: ent.ModelCapabilities(tools: true),
      ),
    ],
  );
}

void main() {
  for (final language in ['en', 'zh']) {
    testWidgets('AGT24 capability labels and Workshop search $language', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() => markWorkshopIntroSeen(db));
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Providers.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(1100, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => container.read(providersControllerProvider.future),
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const WorkshopScreen(),
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      final element = tester.element(
        find
            .descendant(
              of: find.byType(WorkshopScreen),
              matching: find.byType(Scaffold),
            )
            .first,
      );
      final l10n = AppLocalizations.of(element);
      expect(
        AgentSchemaText.tools([AgentToolIds.web, 'unknown_capability'], l10n),
        '${l10n.chatWebToggle}\n[unknown_capability]',
      );
      final route = ProviderScope.containerOf(element);
      final ctl = route.read(workshopControllerProvider.notifier);
      ctl.state = ctl.state.copyWith(
        messages: const [
          WorkshopMessage(
            id: 'user',
            role: Role.user,
            text: 'needle request',
            createdAt: 1,
          ),
          WorkshopMessage(
            id: 'reply',
            role: Role.assistant,
            text: '**needle** reply [label](https://hidden-needle.example)',
            createdAt: 2,
          ),
        ],
      );
      await tester.pumpAndSettle();
      final list = tester.widget<FollowingListView<WorkshopMessage>>(
        find.byType(FollowingListView<WorkshopMessage>),
      );
      expect(list.searchTextOf!(list.items.first).count('needle'), 1);
      expect(list.searchTextOf!(list.items.last).count('needle'), 1);
      final button = tester.widget<FollowingListSearchButton>(
        find.byType(FollowingListSearchButton),
      );
      expect(button.enabled, isTrue);
      await tester.tap(find.byType(FollowingListSearchButton));
      await tester.pumpAndSettle();
      expect(button.controller.searchOpen.value, isTrue);
      button.controller.toggleSearch();
      await tester.pumpAndSettle();
      expect(button.controller.searchOpen.value, isFalse);
    });
  }
}
