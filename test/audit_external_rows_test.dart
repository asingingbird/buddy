import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Call extends CallController {
  @override
  CallState build() => const CallState(
    phase: CallPhase.listening,
    turns: [CallTurn(id: 'turn', role: Role.assistant, text: 'Question')],
    hints: ['Old'],
  );
  void changeHints() => state = state.copyWith(hints: ['New']);
}

class _Providers extends ProvidersController {
  _Providers(this.ready);
  final Future<ProvidersState> ready;
  @override
  Future<ProvidersState> build() => ready;
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  const models = ProvidersState(
    models: [
      ent.Model(
        id: 'pin',
        providerId: 'p',
        apiName: 'pin',
        displayName: 'Pinned',
        caps: ent.ModelCapabilities(tools: true),
      ),
      ent.Model(
        id: 'fallback',
        providerId: 'p',
        apiName: 'fallback',
        displayName: 'Fallback',
        caps: ent.ModelCapabilities(tools: true),
      ),
    ],
  );

  testWidgets('Call hints update from Old to New with the same sentinel', (
    tester,
  ) async {
    final call = _Call();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => call),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, const CallScreen()));
    await tester.pump();
    expect(find.text('Old…'), findsOneWidget);

    call.changeHints();
    await tester.pump();

    expect(find.text('New…'), findsOneWidget);
    expect(find.text('Old…'), findsNothing);
  });

  testWidgets('Workshop existing message uses changed content font size', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(
          () => _Providers(Future.value(models)),
        ),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => container.read(providersControllerProvider.future),
    );
    await tester.pumpWidget(
      l10nProviderHost(container, const WorkshopScreen()),
    );
    await tester.pumpAndSettle();
    final route = ProviderScope.containerOf(
      tester.element(
        find
            .descendant(
              of: find.byType(WorkshopScreen),
              matching: find.byType(Scaffold),
            )
            .first,
      ),
    );
    final ctl = route.read(workshopControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      messages: const [
        WorkshopMessage(
          id: 'message',
          role: Role.assistant,
          text: 'Existing reply',
          createdAt: 1,
        ),
      ],
    );
    await tester.pumpAndSettle();
    Finder reply() => find.byWidgetPredicate(
      (w) => w is AppMarkdown && w.data == 'Existing reply',
    );
    expect(
      tester.widget<AppMarkdown>(reply()).fontSize,
      UiTextSizeNotifier.defaultSize,
    );

    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(20),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<AppMarkdown>(reply()).fontSize,
      container.read(uiTextSizeProvider),
    );
  });

  testWidgets(
    'Workshop header contains its scaled model pill at 1.5 text scale',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(
            () => _Providers(Future.value(models)),
          ),
        ],
      );
      addTearDown(container.dispose);
      tester.view.physicalSize = const Size(1100, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => container.read(providersControllerProvider.future),
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const MediaQuery(
            data: MediaQueryData(
              size: Size(1100, 1400),
              textScaler: TextScaler.linear(1.5),
            ),
            child: WorkshopScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final route = ProviderScope.containerOf(
        tester.element(
          find
              .descendant(
                of: find.byType(WorkshopScreen),
                matching: find.byType(Scaffold),
              )
              .first,
        ),
      );
      final ctl = route.read(workshopControllerProvider.notifier);
      ctl.state = ctl.state.copyWith(
        messages: const [
          WorkshopMessage(
            id: 'scaled',
            role: Role.assistant,
            text: 'Reply',
            createdAt: 1,
          ),
        ],
      );
      await tester.pumpAndSettle();
      final model = tester.getRect(find.byType(ScrollableModelBar));
      final body = tester.getRect(
        find.byType(FollowingListView<WorkshopMessage>),
      );

      expect(model.bottom, lessThanOrEqualTo(body.top));
      expect(model.height, closeTo(48, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unchanged ordinary rows stay cached across parent updates', (
    tester,
  ) async {
    final controller = FollowingListController();
    final item = Object();
    var builds = 0;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    Widget host() => l10nProviderHost(
      container,
      Scaffold(
        body: FollowingListView<Object>(
          controller: controller,
          items: [item],
          idOf: (_) => 'row',
          itemBuilder: (_, _, _) {
            builds++;
            return const Text('Ordinary');
          },
        ),
      ),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    final before = builds;

    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(builds, before);
  });
}
