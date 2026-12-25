import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart' show ChatMessage;
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

/// A fake LlmService that ignores the network and just streams back a fixed
/// reply, so we test ONLY the chat UI rendering path.
class _FakeLlm implements LlmService {
  _FakeLlm({
    this.deltas = const ['Hello ', 'there!'],
    this.withReasoning = true,
  });

  final List<String> deltas;
  final bool withReasoning;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    // Stream asynchronously across frames, like a real provider — this is the
    // path where the assistant bubble starts empty (spinner) then fills.
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (withReasoning) {
      // Reasoning renders an ExpansionTile inside the decorated assistant
      // card, which previously tripped the "ListTile ink splashes may be
      // invisible" assertion (blanking the card in debug builds).
      yield const ReasoningDelta('thinking about it…');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    for (final d in deltas) {
      yield TextDelta(d);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Pumps BuddyApp with one seeded provider+model and the given fake LLM.
Future<void> _pumpChat(WidgetTester tester, _FakeLlm llm) async {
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

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(llm),
      ],
      child: const BuddyApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _sendPrompt(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).first, text);
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.arrow_upward));
  await tester.pump(); // user msg + assistant placeholder
  // Let the async stream drain across frames.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 15));
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('sending a message renders prompt + response cards', (
    tester,
  ) async {
    await _pumpChat(
      tester,
      _FakeLlm(
        deltas: const [
          'Hello ',
          'there! This is a longer reply meant to push the conversation taller '
              'so the list must actually scroll to keep the newest content '
              'visible at the bottom of the viewport.',
        ],
      ),
    );

    await _sendPrompt(tester, 'Hi buddy');

    // Both the user prompt and the assistant reply should be visible.
    expect(
      find.text('Hi buddy'),
      findsOneWidget,
      reason: 'user prompt card should render',
    );
    expect(
      find.textContaining('Hello there!'),
      findsOneWidget,
      reason: 'assistant response card should render',
    );
    // The reasoning block (ExpansionTile) lives inside the decorated card; it
    // must not trip the "ListTile ink splashes may be invisible" assertion.
    expect(
      find.text('Thinking'),
      findsOneWidget,
      reason: 'reasoning block should render inside the card',
    );
    expect(
      tester.takeException(),
      isNull,
      reason: 'no Flutter assertion should fire while rendering the card',
    );
  });

  testWidgets('auto-follow keeps the newest output pinned to the bottom', (
    tester,
  ) async {
    // Many short turns so the conversation overflows the viewport and the
    // newest message is its own small, hit-testable widget at the end. With
    // auto-follow on (re-armed on every prompt), the LATEST turn must be
    // visible after streaming.
    await _pumpChat(
      tester,
      _FakeLlm(withReasoning: false, deltas: const ['ok']),
    );

    for (var i = 0; i < 8; i++) {
      await _sendPrompt(
        tester,
        'prompt number $i with some words to add height',
      );
    }

    expect(tester.takeException(), isNull);
    // The first prompt has scrolled off the top...
    expect(
      find.text('prompt number 0 with some words to add height').hitTestable(),
      findsNothing,
      reason: 'earliest turn should be scrolled out of view',
    );
    // ...and the most recent prompt is pinned at the bottom, on-screen.
    expect(
      find.text('prompt number 7 with some words to add height').hitTestable(),
      findsOneWidget,
      reason: 'auto-follow should keep the newest turn visible',
    );
  });

  testWidgets('scrolling up stops auto-follow; new prompt re-arms it', (
    tester,
  ) async {
    await _pumpChat(
      tester,
      _FakeLlm(withReasoning: false, deltas: const ['ok']),
    );

    for (var i = 0; i < 8; i++) {
      await _sendPrompt(
        tester,
        'prompt number $i with some words to add height',
      );
    }
    // Newest is visible (auto-follow on).
    expect(
      find.text('prompt number 7 with some words to add height').hitTestable(),
      findsOneWidget,
    );

    // User drags DOWN (revealing earlier messages) — a user scroll gesture
    // that must turn auto-follow OFF.
    // Targets the FollowingListView's Scrollable: the transcript replaced its
    // ScrollablePositionedList with a plain ListView (see following_list_view.dart),
    // so finding it by that old type matched nothing and the drag threw.
    // Fling rather than drag, and far enough to move the newest turn off-screen.
    // The transcript's own Scrollable, found inside the transcript: the nav
    // rail scrolls too now (APP-04), so "the first Scrollable on screen" was
    // the rail and the fling moved nothing in the chat.
    await tester.fling(
      find
          .descendant(
            of: find.byType(FollowingListView<ChatMessage>),
            matching: find.byType(Scrollable),
          )
          .first,
      const Offset(0, 2000),
      3000,
    );
    await tester.pumpAndSettle();

    // The newest turn is now scrolled away and must NOT be yanked back, even
    // though the controller would emit changes on a stream. Confirm we stayed
    // scrolled up: an earlier message is visible, newest is not.
    expect(
      find.text('prompt number 7 with some words to add height').hitTestable(),
      findsNothing,
      reason: 'after scrolling up, view should stay put (no force-follow)',
    );

    // Entering a new prompt re-arms auto-follow and snaps to the bottom.
    await _sendPrompt(tester, 'prompt number 99 brand new turn here now');
    expect(
      find.text('prompt number 99 brand new turn here now').hitTestable(),
      findsOneWidget,
      reason: 'a new prompt should re-enable auto-follow and show the latest',
    );
  });
}
