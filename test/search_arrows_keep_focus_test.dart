import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Answers every turn at once.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Noted: apples.');
    yield const StreamDone(FinishReason.stop);
  }
}

final _en = lookupAppLocalizations(const Locale('en'));

final _next = findTooltip(_en.searchNextMatch);
final _previous = findTooltip(_en.searchPreviousMatch);
final _searchField = find.descendant(
  of: find.byType(FindBar),
  matching: find.byType(TextField),
);
final _box = find.descendant(
  of: find.byType(ChatInputBar, skipOffstage: false),
  matching: find.byType(TextField, skipOffstage: false),
);

/// AGT-31 line 13 (CHK-19 run (f)): Search's up and down
/// arrows bring each match into view while the field that had the focus, the
/// message box or the search field, keeps it and the keyboard. The app-wide
/// rule that a tap outside a text field closes the keyboard
/// (`MobileKeyboardDismissScope`) took the arrows for "outside".
void main() {
  /// Opens Search, looks for [query] and then focuses the message box under
  /// a 300 dp on-screen keyboard.
  Future<void> searchThenFocusBox(WidgetTester tester, String query) async {
    await tester.tap(findTooltip(_en.commonSearch));
    await tester.pumpAndSettle();
    await tester.enterText(_searchField, query);
    await tester.pumpAndSettle();
    await tester.ensureVisible(_box);
    await tester.pumpAndSettle();
    await tester.tap(_box);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(_box).focusNode!.hasFocus, isTrue);
  }

  /// Taps [arrow] and checks the message box kept the focus and its input
  /// connection (the keyboard).
  Future<void> stepKeepsBox(WidgetTester tester, Finder arrow) async {
    tester.testTextInput.log.clear();
    await tester.tap(arrow);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<TextField>(_box).focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(
      tester.testTextInput.log.map((call) => call.method),
      isNot(contains('TextInput.hide')),
    );
  }

  testWidgets('the arrows step without taking the focus from a text field '
      'outside the bar, nor from the search field', (tester) async {
    final steps = <int>[];
    final box = FocusNode();
    addTearDown(box.dispose);
    final query = TextEditingController(text: 'apple');
    addTearDown(query.dispose);
    await tester.pumpWidget(
      l10nHost(
        MobileKeyboardDismissScope(
          child: Scaffold(
            body: Column(
              children: [
                FindBar(
                  controller: query,
                  total: 2,
                  current: 0,
                  onChanged: (_) {},
                  onStep: steps.add,
                  onClose: () {},
                ),
                const Spacer(),
                TextField(focusNode: box),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final search = tester.widget<TextField>(_searchField);
    expect(search.autofocus, isTrue);

    await tester.tap(find.byType(TextField).last);
    await tester.pumpAndSettle();
    expect(box.hasFocus, isTrue);
    await tester.tap(_next);
    await tester.pumpAndSettle();
    await tester.tap(_previous);
    await tester.pumpAndSettle();
    expect(steps, [1, -1]);
    expect(box.hasFocus, isTrue);

    await tester.tap(_searchField);
    await tester.pumpAndSettle();
    await tester.tap(_next);
    await tester.pumpAndSettle();
    expect(steps, [1, -1, 1]);
    bool searchHasFocus() =>
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<FindBar>() !=
        null;
    expect(searchHasFocus(), isTrue);

    // A tap elsewhere still closes the keyboard, as everywhere in the app.
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();
    expect(searchHasFocus(), isFalse);
    expect(box.hasFocus, isFalse);
  });

  group('the Workshop', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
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

    for (final size in const [Size(320, 568), Size(411, 914)]) {
      testWidgets('at ${size.width.toInt()}x${size.height.toInt()}, Search\'s '
          'arrows keep the message box\'s focus and keyboard', (tester) async {
        await tester.runAsync(() async {
          final sessions = c.read(sessionRepoProvider);
          await sessions.upsertSession(
            const SessionRow(
              id: 'w1',
              kind: SessionKind.workshop,
              title: 'Coach',
              defaultModelRef: 'p1/m1',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          for (final (i, role, text) in const [
            (1, Role.user, 'First message about an apple'),
            (2, Role.assistant, 'Noted.'),
            (3, Role.user, 'Second message about apple pie'),
            (4, Role.assistant, 'Noted again.'),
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
          await c.read(providersControllerProvider.future);
          await c.read(agentRegistryProvider.future);
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24);
        addTearDown(tester.view.reset);
        // Under the app's tap-outside rule, as in BuddyApp.
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const MobileKeyboardDismissScope(
              child: WorkshopScreen(sessionId: 'w1'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await searchThenFocusBox(tester, 'apple');
        await tester.enterText(_box, 'my draft text');
        await tester.pumpAndSettle();

        await stepKeepsBox(tester, _next);
        await stepKeepsBox(tester, _previous);
        expect(
          tester.widget<TextField>(_box).controller!.text,
          'my draft text',
        );
      });
    }
  });

  testWidgets('in Chat, Search\'s arrows keep the message box\'s focus and '
      'keyboard', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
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
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    for (final text in ['First: are apples sweet?', 'Second: and pears?']) {
      await tester.enterText(_box, text);
      await tester.pumpAndSettle();
      final send = findTooltip(_en.actionSend);
      await tester.ensureVisible(send);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 15));
      }
      await tester.pumpAndSettle();
    }
    await searchThenFocusBox(tester, 'apples');

    await stepKeepsBox(tester, _next);
    await stepKeepsBox(tester, _previous);
  });
}
