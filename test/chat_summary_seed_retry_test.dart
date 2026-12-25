import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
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

/// Continue in a new chat with a summary starts the new chat with the
/// summary itself, a reply with no prompt before it. There is nothing to ask
/// again, so it draws no Retry, and the row keeps no room for one; every
/// other reply keeps Retry (owner, 2026-11-28, CHAT-57.5 A).

class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const TextDelta('Another answer.');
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
  late ProviderContainer container;
  late _Llm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// A chat stored as Continue in a new chat with a summary saves it: the
  /// summary first, then [then] (prompt, reply) pairs.
  Future<void> open(
    WidgetTester tester,
    String locale, {
    List<(String, String)> then = const [],
  }) async {
    final l10n = lookupAppLocalizations(Locale(locale));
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
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: 's2',
        title: l10n.chatSummarySeed,
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await sessions.insertAssistantMessage(
      StoredMessage(
        id: 'a_seed',
        sessionId: 's2',
        createdAt: 1,
        message: Message(
          role: Role.assistant,
          parts: [TextPart('${l10n.chatSummarySeed}\n\nThe user likes tea.')],
          modelRef: 'p1/m1',
        ),
      ),
    );
    var at = 2;
    for (final (prompt, reply) in then) {
      await sessions.insertMessage(
        StoredMessage(
          id: 'u$at',
          sessionId: 's2',
          createdAt: at,
          message: Message(role: Role.user, parts: [TextPart(prompt)]),
        ),
      );
      await sessions.insertAssistantMessage(
        StoredMessage(
          id: 'a$at',
          sessionId: 's2',
          createdAt: at + 1,
          message: Message(
            role: Role.assistant,
            parts: [TextPart(reply)],
            modelRef: 'p1/m1',
          ),
        ),
      );
      at += 2;
    }
    await container.read(providersControllerProvider.future);
    await container.read(chatControllerProvider.notifier).openSession('s2');
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const ChatScreen(), locale: Locale(locale)),
    );
    await tester.pumpAndSettle();
  }

  for (final locale in ['en', 'zh']) {
    testWidgets('$locale: the summary draws no Retry, and keeps Copy, Read, '
        'Share and Report', (tester) async {
      await open(tester, locale);
      final l10n = lookupAppLocalizations(Locale(locale));
      expect(findTooltip(l10n.actionRetry), findsNothing);
      for (final label in [
        l10n.actionCopy,
        l10n.voiceReadAloudStart,
        l10n.actionShare,
        l10n.actionReport,
      ]) {
        expect(findTooltip(label), findsOneWidget, reason: label);
      }
      // The row keeps the room of what it shows, no empty slot for Retry,
      // so nothing moves between idle and replying.
      final stack = tester.widget<Stack>(
        find
            .ancestor(
              of: findTooltip(l10n.actionCopy),
              matching: find.byType(Stack),
            )
            .first,
      );
      expect(
        tester.getSize(find.byWidget(stack.children.first)).width,
        tester.getSize(find.byWidget(stack.children.last)).width,
      );
    });
  }

  testWidgets('a reply to a prompt after the summary keeps Retry, which '
      'writes a second version', (tester) async {
    await open(tester, 'en', then: [('What do I like?', 'Tea.')]);
    final retry = findTooltip('Retry');
    expect(retry, findsOneWidget);
    expect(findTooltip('Copy'), findsNWidgets(3));
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(llm.requests, hasLength(1));
    final reply = container
        .read(chatControllerProvider)
        .messages
        .firstWhere((m) => m.id == 'a2');
    expect(reply.versions, hasLength(2));
    expect(reply.text, 'Another answer.');
  });
}
