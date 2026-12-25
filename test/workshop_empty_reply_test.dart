import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show chatEmptyReplyMarker;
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

/// A Workshop reply that finishes with nothing in it, no text, thinking or
/// tool step, failed, as a Chat reply does: it shows Chat's red line, "The
/// model returned no reply." / “模型没有返回任何回复。”, with Retry, and is
/// saved with it, so a fresh Buddy shows it too (owner, 2026-12-01,
/// BD-CHAT-65.3 B; Chat's CHAT-65.3 A).

/// The helper's turns stream what the test gave them, then finish. An
/// automatic title is answered at once.
class _Llm extends Fake implements LlmService {
  /// What the next helper turn streams before it finishes; none at first.
  List<LlmStreamEvent> events = const [];
  var turns = 0;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.extraTools.isEmpty) {
      return Stream.fromIterable(const [
        TextDelta('A title'),
        StreamDone(FinishReason.stop),
      ]);
    }
    turns++;
    return Stream.fromIterable([
      ...events,
      const StreamDone(FinishReason.stop),
    ]);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(StreamSource source, int count) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  late AppDatabase db;
  late _Llm llm;
  final containers = <ProviderContainer>[];

  /// A Buddy on the same database: a fresh one stands for Buddy started
  /// again.
  ProviderContainer buddy() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    await markWorkshopIntroSeen(db);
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
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  /// Lets the reply's events, its saves (the database answers outside the
  /// test's fake time) and the screen catch up.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens session w1 in a Workshop of [container].
  Future<void> open(
    WidgetTester tester,
    ProviderContainer container,
    Locale locale,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<void> send(
    WidgetTester tester,
    AppLocalizations l10n,
    String text,
  ) async {
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      ),
      text,
    );
    await tester.pump();
    await tester.tap(findTooltip(l10n.actionSend));
    await settle(tester);
  }

  /// The error saved with the session's last reply, as a fresh Buddy reads
  /// it.
  Future<String?> savedError(WidgetTester tester) async {
    final saved = await tester.runAsync(
      () => SessionRepo(db).messagesFor('w1'),
    );
    final reply = saved!.last;
    expect(reply.message.role, Role.assistant);
    return reply.versions!.last.error;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);

    testWidgets('${locale.languageCode}: a reply with nothing in it says so '
        'with Retry, and is still there after a restart', (tester) async {
      await open(tester, buddy(), locale);
      await send(tester, l10n, 'Make an interview coach');
      expect(llm.turns, 1);

      void saysSo() {
        expect(find.text(l10n.chatReplyEmpty), findsOneWidget);
        expect(findTooltip(l10n.actionRetry), findsOneWidget);
        expect(find.text(l10n.chatStopped), findsNothing);
      }

      saysSo();
      expect(
        l10n.chatReplyEmpty,
        locale.languageCode == 'zh'
            ? '模型没有返回任何回复。'
            : 'The model returned no reply.',
      );
      expect(await savedError(tester), chatEmptyReplyMarker);

      // A fresh Buddy opens the session from the database.
      await open(tester, buddy(), locale);
      saysSo();

      // Retry asks again; a reply with text has no red line.
      llm.events = const [TextDelta('Here is a coach.')];
      await tester.tap(findTooltip(l10n.actionRetry));
      await settle(tester);
      expect(llm.turns, 2);
      expect(find.text('Here is a coach.'), findsOneWidget);
      expect(find.text(l10n.chatReplyEmpty), findsNothing);
    });
  }

  // Only a reply with nothing at all in it: thinking alone, or a tool step
  // alone, keeps what it showed before.
  for (final (name, events) in [
    ('thinking', const [ReasoningDelta('Thinking it over.')]),
    (
      'a tool step',
      const [
        ToolRan(
          'agent_list',
          query: '',
          ok: true,
          engineId: '',
          detail: '{"agents": []}',
        ),
      ],
    ),
  ]) {
    testWidgets('a reply with $name alone shows no error', (tester) async {
      final l10n = lookupAppLocalizations(const Locale('en'));
      llm.events = events;
      await open(tester, buddy(), const Locale('en'));
      await send(tester, l10n, 'Make an interview coach');
      expect(llm.turns, 1);
      expect(find.text(l10n.chatReplyEmpty), findsNothing);
      expect(await savedError(tester), isNull);
    });
  }
}
