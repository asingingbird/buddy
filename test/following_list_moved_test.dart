// AGT-55: a FollowingListView built anew under another parent with the same
// controller (the Workshop's Split or Unified view, or a window resized
// across 900 px) keeps the controller: the new list hands over its hooks
// before the old one is disposed, and the old one lets go only of its own.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/workshop_layout.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

Finder _searchButton() => find.descendant(
  of: find.byType(FollowingListSearchButton),
  matching: find.byType(IconButton),
);

bool _searchEnabled(WidgetTester tester) =>
    tester.widget<IconButton>(_searchButton()).onPressed != null;

void main() {
  group('the list under another parent', () {
    late FollowingListController controller;
    setUp(() => controller = FollowingListController());
    tearDown(() => controller.dispose());

    Widget list() => FollowingListView<String>(
      items: const ['alpha', 'beta'],
      idOf: (s) => s,
      outlineOf: (s) => s,
      itemBuilder: (_, s, _) => Text(s),
      searchCountOf: (s, q) => q.allMatches(s).length,
      controller: controller,
    );

    /// The list in a Row when [row], else in an IndexedStack: a parent of
    /// another type, so the list is built anew, as the Workshop's is.
    Future<void> show(WidgetTester tester, {required bool row}) =>
        tester.pumpWidget(
          l10nHost(
            Column(
              children: [
                FollowingListSearchButton(controller: controller),
                Expanded(
                  child: row
                      ? Row(children: [Expanded(child: list())])
                      : IndexedStack(
                          sizing: StackFit.expand,
                          children: [list()],
                        ),
                ),
              ],
            ),
            scaffold: true,
          ),
        );

    testWidgets('Search, Outline and the controller still reach it', (
      tester,
    ) async {
      await show(tester, row: true);
      await tester.pump();
      expect(controller.searchable.value, isTrue);

      await show(tester, row: false);
      await tester.pump();

      expect(controller.searchable.value, isTrue);
      expect(_searchEnabled(tester), isTrue);
      expect(controller.hasOutline, isTrue);
      controller.toggleSearch();
      await tester.pump();
      expect(controller.searchOpen.value, isTrue);
      expect(find.byType(FindBar), findsOneWidget);
    });

    testWidgets('an open Search stays open, shown so, and closes', (
      tester,
    ) async {
      await show(tester, row: true);
      await tester.pump();
      controller.toggleSearch();
      await tester.pumpAndSettle();
      expect(find.byType(FindBar), findsOneWidget);

      await show(tester, row: false);
      await tester.pumpAndSettle();

      expect(find.byType(FindBar), findsOneWidget);
      expect(controller.searchOpen.value, isTrue);
      expect(controller.searchBarHeight.value, greaterThan(0));
      await tester.tap(_searchButton());
      await tester.pumpAndSettle();
      expect(find.byType(FindBar), findsNothing);
      expect(controller.searchOpen.value, isFalse);
    });

    testWidgets('a list given another controller leaves the old one to the '
        'list that took it', (tester) async {
      final other = FollowingListController();
      addTearDown(other.dispose);
      // Keyed where the Column matches its children, so the kept list is
      // updated, not built anew.
      Widget keyed(String key, FollowingListController c) => Expanded(
        key: ValueKey(key),
        child: FollowingListView<String>(
          items: const ['alpha', 'beta'],
          idOf: (s) => s,
          outlineOf: (s) => s,
          itemBuilder: (_, s, _) => Text(s),
          searchCountOf: (s, q) => q.allMatches(s).length,
          controller: c,
        ),
      );
      await tester.pumpWidget(
        l10nHost(Column(children: [keyed('x', controller)])),
      );
      await tester.pump();
      expect(controller.searchable.value, isTrue);

      // The new list is built before the kept one is updated (Flutter
      // updates the matching end of a children list last).
      await tester.pumpWidget(
        l10nHost(Column(children: [keyed('y', controller), keyed('x', other)])),
      );
      await tester.pump();

      expect(controller.searchable.value, isTrue);
      expect(controller.hasOutline, isTrue);
      expect(other.searchable.value, isTrue);
    });

    testWidgets('a list taken away with none in its place lets go', (
      tester,
    ) async {
      await show(tester, row: true);
      await tester.pump();
      controller.toggleSearch();
      await tester.pumpAndSettle();
      expect(controller.searchOpen.value, isTrue);

      await tester.pumpWidget(
        l10nHost(
          Column(
            children: [
              FollowingListSearchButton(controller: controller),
              const Expanded(child: Text('Ask anything')),
            ],
          ),
          scaffold: true,
        ),
      );
      await tester.pump();

      expect(controller.searchable.value, isFalse);
      expect(controller.searchOpen.value, isFalse);
      expect(controller.searchBarHeight.value, 0);
      expect(controller.hasOutline, isFalse);
    });
  });

  group('the Workshop after its layout button', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'Cloud Model',
          caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
        ),
      );
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    /// A saved two-message session at 1280x800, split or unified.
    Future<void> open(WidgetTester tester, {required bool unified}) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          SessionRow(
            id: 'w1',
            kind: SessionKind.workshop,
            title: 'Coach',
            defaultModelRef: 'p1/m1',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (final (i, role, text) in const [
          (1, Role.user, 'Keep the follow-up questions short.'),
          (2, Role.assistant, 'Done: each follow-up stays on the topic.'),
        ]) {
          await sessions.insertMessage(
            StoredMessage(
              id: 'w1_$i',
              sessionId: 'w1',
              createdAt: i,
              message: Message(role: role, parts: [TextPart(text)]),
            ),
          );
        }
        await c
            .read(settingsRepoProvider)
            .setBool('workshop.unifiedView', unified);
        await c.read(workshopUnifiedViewProvider.notifier).load();
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const WorkshopScreen(sessionId: 'w1')),
      );
      await tester.pumpAndSettle();
    }

    /// Taps Split view or Unified view, whichever shows.
    Future<void> switchLayout(WidgetTester tester, {required bool from}) async {
      await tester.tap(
        findTooltip(from ? _en.workshopSplitView : _en.workshopUnifiedView),
      );
      await tester.pumpAndSettle();
      expect(
        findTooltip(from ? _en.workshopUnifiedView : _en.workshopSplitView),
        findsOneWidget,
        reason: 'the layout changed',
      );
    }

    for (final unified in [false, true]) {
      final name = unified ? 'unified' : 'split';
      testWidgets('from $name, Search opens its bar and Outline its sheet', (
        tester,
      ) async {
        await open(tester, unified: unified);
        expect(_searchEnabled(tester), isTrue);

        await switchLayout(tester, from: unified);

        expect(_searchEnabled(tester), isTrue);
        await tester.tap(_searchButton());
        await tester.pumpAndSettle();
        expect(find.byType(FindBar), findsOneWidget);
        await tester.tap(findTooltip(_en.chatOutline));
        await tester.pumpAndSettle();
        expect(find.text(_en.chatOutlineCount(1)), findsOneWidget);
      });
    }

    testWidgets('an open Search stays open and its button closes it', (
      tester,
    ) async {
      await open(tester, unified: false);
      await tester.tap(_searchButton());
      await tester.pumpAndSettle();
      expect(find.byType(FindBar), findsOneWidget);

      await switchLayout(tester, from: false);

      expect(find.byType(FindBar), findsOneWidget);
      expect(_searchEnabled(tester), isTrue);
      final toggled = tester
          .widget<Semantics>(
            find.descendant(
              of: find.byType(FollowingListSearchButton),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.toggled != null,
              ),
            ),
          )
          .properties
          .toggled;
      expect(toggled, isTrue, reason: 'the button shows it open');
      await tester.tap(_searchButton());
      await tester.pumpAndSettle();
      expect(find.byType(FindBar), findsNothing);
    });
  });
}
