import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A reply that finishes with nothing in it, no text, thinking, tool step
/// or search, failed: it shows "The model returned no reply." with Retry,
/// and is saved like any failed reply, so after a restart it is still there
/// with Retry (owner, 2026-11-30, CHAT-65.3 A).

class _Llm extends Fake implements LlmService {
  /// What the next reply streams before it finishes; none at first.
  List<LlmStreamEvent> events = const [];
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    // Titles run without reasoning and are not this test's.
    if (!req.reasoningEnabled) return;
    requests.add(req);
    yield* Stream.fromIterable(events);
    yield const StreamDone(FinishReason.stop);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(StreamSource s, int n) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  late AppDatabase db;
  late _Llm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
      ),
    );
  });

  tearDown(() => db.close());

  /// Chat on [db] as a fresh start of Buddy reads it; the caller disposes
  /// the container.
  Future<ProviderContainer> start(WidgetTester tester, String locale) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    await container.read(providersControllerProvider.future);
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const ChatScreen(), locale: Locale(locale)),
    );
    await tester.pumpAndSettle();
    return container;
  }

  for (final locale in ['en', 'zh']) {
    testWidgets('$locale: a reply with nothing in it says so with Retry, '
        'and is still there after a restart', (tester) async {
      final l10n = lookupAppLocalizations(Locale(locale));
      final first = await start(tester, locale);
      final chat = first.read(chatControllerProvider.notifier)
        ..setModel('p1/m1');
      final sending = chat.send('Hello?');
      await tester.pumpAndSettle();
      await sending;
      final id = chat.currentSessionId;

      expect(find.text(l10n.chatReplyEmpty), findsOneWidget);
      expect(findTooltip(l10n.actionRetry), findsOneWidget);
      expect(find.text(l10n.chatStopped), findsNothing);
      final reply = first.read(chatControllerProvider).messages.last;
      expect(reply.role, Role.assistant);
      expect(reply.error, chatEmptyReplyMarker);

      // A restart: Buddy opens the saved chat again.
      await tester.pumpWidget(const SizedBox());
      first.dispose();
      final second = await start(tester, locale);
      addTearDown(second.dispose);
      final opening = second
          .read(chatControllerProvider.notifier)
          .openSession(id);
      await tester.pumpAndSettle();
      await opening;
      expect(second.read(chatControllerProvider).messages.map((m) => m.role), [
        Role.user,
        Role.assistant,
      ]);
      expect(find.text(l10n.chatReplyEmpty), findsOneWidget);
      final retry = findTooltip(l10n.actionRetry);
      expect(retry, findsOneWidget);

      // Retry asks again; a reply with text has no error line.
      llm.events = const [TextDelta('Hello there.')];
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(llm.requests, hasLength(2));
      expect(find.text('Hello there.'), findsOneWidget);
      expect(find.text(l10n.chatReplyEmpty), findsNothing);
    });
  }

  // Only a reply with nothing at all in it: thinking alone, or a reply cut
  // at its output limit, keeps what it showed before.
  testWidgets('a reply with thinking alone shows no error', (tester) async {
    final container = await start(tester, 'en');
    addTearDown(container.dispose);
    final chat = container.read(chatControllerProvider.notifier)
      ..setModel('p1/m1');
    llm.events = const [ReasoningDelta('Thinking it over.')];
    final sending = chat.send('Hello?');
    await tester.pumpAndSettle();
    await sending;
    final reply = container.read(chatControllerProvider).messages.last;
    expect(reply.reasoning, 'Thinking it over.');
    expect(reply.error, isNull);
    expect(find.text('The model returned no reply.'), findsNothing);
  });
}
