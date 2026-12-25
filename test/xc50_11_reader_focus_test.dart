import 'package:buddy/app/app.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart' show ChatMessage;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// XC-50 line 11: Translate's screen-reader focus after a Move (TR-27 line 6)
/// and on Scroll to bottom's arrival (TR-28 line 4), on the other lists.
/// After a Move on Agents' list or Web search's engine and key lists the
/// reorderable list rebuilds the moved row, so a screen reader's focus on it
/// was dropped; the focus now goes to the moved row's Move node. Chat's,
/// Draw's, Call's and the Workshop's Scroll to latest message
/// goes as it is pressed; as the list arrives the focus now goes to the
/// latest message.
final _en = lookupAppLocalizations(const Locale('en'));

/// Records the focus events a screen reader would be sent.
List<int> _recordFocus(WidgetTester tester) {
  final focused = <int>[];
  tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
    SystemChannels.accessibility,
    (message) async {
      if (message case {'type': 'focus', 'nodeId': final int id}) {
        focused.add(id);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(
          SystemChannels.accessibility,
          null,
        ),
  );
  return focused;
}

/// A screen reader on (TalkBack sets accessibleNavigation).
void _screenReaderOn(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(accessibleNavigation: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

/// The node with Moves around the widget keyed [key]: its own or the
/// nearest one above it.
SemanticsNode _moves(WidgetTester tester, Key key) {
  SemanticsNode? node = tester.getSemantics(find.byKey(key));
  while (node != null &&
      (node.getSemanticsData().customSemanticsActionIds?.isEmpty ?? true)) {
    node = node.parent;
  }
  return node!;
}

void _move(WidgetTester tester, SemanticsNode node, String label) =>
    tester.semantics.customAction(
      find.semantics.byPredicate((n) => n.id == node.id),
      CustomSemanticsAction(label: label),
    );

/// A screen reader's double-tap on Scroll to latest message.
void _pressLatest(WidgetTester tester) => tester.semantics.tap(
  find.semantics.byLabel(_en.conversationScrollToBottom),
);

/// What a screen reader reads for [node] and the nodes below it.
String _text(SemanticsNode node) {
  final parts = <String>[node.label];
  node.visitChildren((child) {
    parts.add(_text(child));
    return true;
  });
  return parts.where((p) => p.isNotEmpty).join(' ');
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  group("XC-50 line 11: after a Move on Web search's lists a screen "
      "reader's focus stays on the moved row", () {
    const engines = ['tavily', 'brave', 'exa', 'parallel', 'perplexity'];
    const keys = ['key-one-1111', 'key-two-2222', 'key-three-3333'];

    Future<(List<int>, ProviderContainer)> pump(WidgetTester tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        final repo = container.read(searchConfigRepoProvider);
        await repo.setEngineOrder(engines);
        await repo.setKeys('tavily', keys);
      });
      final focused = _recordFocus(tester);
      _screenReaderOn(tester);
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const WebSearchSettingsScreen()),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      return (focused, container);
    }

    List<String> engineOrder(WidgetTester tester) {
      final shown = [
        for (final e in engines)
          (e, tester.getTopLeft(find.byKey(ValueKey('engine-$e'))).dy),
      ]..sort((a, b) => a.$2.compareTo(b.$2));
      return [for (final row in shown) row.$1];
    }

    for (final (label, order) in const [
      ('Move down', ['tavily', 'exa', 'brave', 'parallel', 'perplexity']),
      ('Move up', ['brave', 'tavily', 'exa', 'parallel', 'perplexity']),
      ('Move to the end', ['tavily', 'exa', 'parallel', 'perplexity', 'brave']),
    ]) {
      testWidgets('engine card: $label (brave)', (tester) async {
        final semantics = tester.ensureSemantics();
        final (focused, _) = await pump(tester);
        const brave = ValueKey('engine-brave');
        _move(tester, _moves(tester, brave), label);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await _frames(tester);
        expect(engineOrder(tester), order);
        expect(focused, [_moves(tester, brave).id]);
        semantics.dispose();
      });
    }

    testWidgets('key row: Move down (the first key)', (tester) async {
      final semantics = tester.ensureSemantics();
      final (focused, container) = await pump(tester);
      final tavily = find.byKey(const ValueKey('engine-tavily'));
      await tester.tap(
        find.descendant(of: tavily, matching: find.text(_en.webSearchApiKeys)),
      );
      await tester.pumpAndSettle();
      Key row(int index, String secret) =>
          ValueKey('tavily-key-$index-${secret.hashCode}');
      _move(tester, _moves(tester, row(0, keys[0])), 'Move down');
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await _frames(tester);
      final saved = await tester.runAsync(
        () => container.read(searchConfigRepoProvider).keysFor('tavily'),
      );
      expect(saved, [keys[1], keys[0], keys[2]]);
      expect(focused, [_moves(tester, row(1, keys[0])).id]);
      semantics.dispose();
    });
  });

  group("XC-50 line 11: after a Move on Agents' list a screen reader's "
      'focus stays on the moved row', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    String id(int i) => 'a${i.toString().padLeft(2, '0')}';

    Future<List<int>> pump(WidgetTester tester, int count) async {
      final focused = _recordFocus(tester);
      _screenReaderOn(tester);
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        for (var i = 1; i <= count; i++) {
          await loader.saveAgent(
            Agent(id: id(i), name: 'Agent $i', surface: AgentSurface.chat),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
        await c.read(providersControllerProvider.future);
      });
      await tester.pumpWidget(l10nProviderHost(c, const AgentsScreen()));
      await tester.pumpAndSettle();
      return focused;
    }

    /// Lets the new order save, then the frames after it.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await _frames(tester);
    }

    List<String> saved() => [
      for (final a in c.read(agentsProvider).requireValue) a.id,
    ];

    testWidgets('Move down', (tester) async {
      final semantics = tester.ensureSemantics();
      final focused = await pump(tester, 3);
      final a1 = ValueKey(id(1));
      _move(tester, _moves(tester, a1), 'Move down');
      await settle(tester);
      expect(saved(), [id(2), id(1), id(3)]);
      expect(focused, [_moves(tester, a1).id]);
      semantics.dispose();
    });

    testWidgets('Move to the end of a list longer than it builds', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final focused = await pump(tester, 40);
      final a1 = ValueKey(id(1));
      expect(find.byKey(ValueKey(id(40))), findsNothing);
      _move(tester, _moves(tester, a1), 'Move to the end');
      await settle(tester);
      expect(saved().last, id(1));
      expect(focused, [_moves(tester, a1).id]);
      // It is in view.
      expect(find.byKey(a1).hitTestable(), findsOne);
      semantics.dispose();
    });
  });

  group('XC-50 line 11: as Scroll to latest message arrives, a screen '
      "reader's focus goes to the latest message", () {
    final messages = [
      for (var i = 1; i <= 30; i++) 'Message $i, a line or two of words.',
    ];

    Future<List<int>> pump(
      WidgetTester tester, {
      GlobalKey? latestWords,
    }) async {
      final focused = _recordFocus(tester);
      _screenReaderOn(tester);
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FollowingListView<String>(
              controller: FollowingListController(),
              items: messages,
              idOf: (m) => m,
              latestWords: latestWords == null
                  ? null
                  : (key: latestWords, line: 20),
              itemBuilder: (context, m, flash) => Padding(
                padding: const EdgeInsets.only(bottom: 60),
                child: Text(
                  m,
                  key: identical(m, messages.last) ? latestWords : null,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Read back up the conversation.
      await tester.drag(
        find.byType(FollowingListView<String>),
        const Offset(0, 900),
      );
      await tester.pumpAndSettle();
      return focused;
    }

    Future<void> scrollToLatest(WidgetTester tester) async {
      _pressLatest(tester);
      await tester.pumpAndSettle();
    }

    SemanticsNode latestNode(WidgetTester tester) =>
        tester.getSemantics(find.byKey(ValueKey(messages.last)));

    testWidgets('the last message', (tester) async {
      final semantics = tester.ensureSemantics();
      final focused = await pump(tester);
      expect(find.text(messages.last).hitTestable(), findsNothing);
      await scrollToLatest(tester);
      expect(find.text(messages.last).hitTestable(), findsOne);
      final latest = latestNode(tester);
      expect(focused, [latest.id]);
      expect(_text(latest), contains(messages.last));
      expect(_text(latest), isNot(contains(messages[messages.length - 2])));
      semantics.dispose();
    });

    testWidgets("Call's latest words", (tester) async {
      final semantics = tester.ensureSemantics();
      final words = GlobalKey();
      final focused = await pump(tester, latestWords: words);
      await scrollToLatest(tester);
      final node = tester.getSemantics(find.byKey(words));
      expect(focused, [node.id]);
      expect(_text(node), contains(messages.last));
      semantics.dispose();
    });

    testWidgets('not when the reader scrolls away on the way', (tester) async {
      final semantics = tester.ensureSemantics();
      final focused = await pump(tester);
      _pressLatest(tester);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.drag(
        find.byType(FollowingListView<String>),
        const Offset(0, 300),
      );
      await tester.pumpAndSettle();
      expect(focused, isEmpty);
      semantics.dispose();
    });
  });

  testWidgets("XC-50 line 11: Chat's Scroll to latest message takes a screen "
      "reader's focus to the latest reply", (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    _screenReaderOn(tester);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-test',
        displayName: 'GPT Test',
        caps: ent.ModelCapabilities(),
        tagIds: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_FakeLlm()),
      ],
    );
    addTearDown(container.dispose);
    final focused = _recordFocus(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    for (var i = 1; i <= 7; i++) {
      await tester.enterText(field, 'Question number $i about apples?');
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(_en.actionSend));
      await tester.pump();
      for (var j = 0; j < 10; j++) {
        await tester.pump(const Duration(milliseconds: 15));
      }
      await tester.pumpAndSettle();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final list = find.byType(FollowingListView<ChatMessage>);
    await tester.drag(list, const Offset(0, 900));
    await tester.pumpAndSettle();
    focused.clear();
    _pressLatest(tester);
    await tester.pumpAndSettle();
    final rows = find.descendant(
      of: list,
      matching: find.byType(AutoScrollTag),
    );
    final latest = tester.getSemantics(rows.last);
    expect(focused, [latest.id]);
    expect(_text(latest), contains(_FakeLlm.reply));
    expect(_text(latest), isNot(contains('Question number 7')));
    semantics.dispose();
  });
}

class _FakeLlm implements LlmService {
  static const reply =
      'Noted. Here is a longer answer so the conversation fills the page, '
      'with a second sentence that wraps onto another line or two.';

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta(reply);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
