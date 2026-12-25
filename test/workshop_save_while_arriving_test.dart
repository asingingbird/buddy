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

/// A Workshop reply is saved as it arrives, at most once a second, marked
/// cut off until its last save, as Chat's is (owner, 2026-11-11, AGT-38.2
/// A): quitting Buddy on a computer mid-reply, or a crash, keeps all but its
/// last second, and the session reopens with it marked Stopped, with Copy and
/// Report. A reply that finishes is saved whole, without the mark.

/// The helper's turns answer only as the test says; an automatic title is
/// answered at once.
class _HeldLlm extends Fake implements LlmService {
  final turns = <StreamController<LlmStreamEvent>>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.extraTools.isEmpty) {
      return Stream.fromIterable(const [
        TextDelta('A title'),
        StreamDone(FinishReason.stop),
      ]);
    }
    final turn = StreamController<LlmStreamEvent>();
    turns.add(turn);
    return turn.stream;
  }
}

/// A computer's: Buddy never goes to the background, so nothing but the
/// reply itself saves it while it arrives.
class _Desktop implements StreamBackgroundCoordinator {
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
  late _HeldLlm llm;
  final containers = <ProviderContainer>[];

  /// A Buddy on the same database: a fresh one stands for Buddy opened again
  /// after it was quit.
  ProviderContainer buddy() {
    llm = _HeldLlm();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Desktop()),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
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

  /// Opens session w1 in a Workshop of [container], in a computer's window.
  Future<void> open(
    WidgetTester tester,
    ProviderContainer container,
    Locale locale,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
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

  /// Sends [text] and lets the helper start its reply with [reply].
  Future<StreamController<LlmStreamEvent>> send(
    WidgetTester tester,
    AppLocalizations l10n,
    String text,
    String reply,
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
    for (var i = 0; i < 20 && llm.turns.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final turn = llm.turns.last;
    turn.add(TextDelta(reply));
    await settle(tester);
    expect(find.textContaining(reply), findsOneWidget);
    return turn;
  }

  /// More than the second between two saves, in real time.
  Future<void> aSecondLater(WidgetTester tester) => tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1100)),
  );

  Future<String> storedReply() async => (await SessionRepo(db).messagesFor(
    'w1',
  )).last.message.parts.whereType<TextPart>().map((p) => p.text).join();

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final stopped = find.text(l10n.chatStopped);

    group(locale.languageCode, () {
      testWidgets('AGT-38.2 quitting on a computer mid-reply keeps the reply '
          'as it was a second earlier, reopened marked Stopped with Copy and '
          'Report', (tester) async {
        await open(tester, buddy(), locale);
        final turn = await send(tester, l10n, 'Make a coach', 'Half a coach');
        await aSecondLater(tester);
        turn.add(const TextDelta(' for interviews'));
        await settle(tester);
        expect(stopped, findsNothing, reason: 'it is still arriving');

        // Buddy is quit: nothing more of the first Buddy runs, and a fresh
        // one opens the session from the database.
        await open(tester, buddy(), locale);
        const kept = 'Half a coach for interviews';
        expect(find.text(kept), findsOneWidget);
        expect(stopped, findsOneWidget);
        expect(
          tester.getTopLeft(stopped).dy,
          greaterThan(tester.getTopLeft(find.text(kept)).dy),
        );
        expect(findTooltip(l10n.actionReport), findsOneWidget);
        expect(findTooltip(l10n.actionCopy), findsWidgets);
      });

      testWidgets('AGT-38.2 a reply is saved at most once a second: what '
          'arrived within the second after a save is the part a quit loses', (
        tester,
      ) async {
        await open(tester, buddy(), locale);
        final turn = await send(tester, l10n, 'Make a coach', 'Half a coach');
        turn.add(const TextDelta(' for interviews'));
        await settle(tester);
        expect(find.text('Half a coach for interviews'), findsOneWidget);
        expect(await tester.runAsync(storedReply), 'Half a coach');

        await aSecondLater(tester);
        turn.add(const TextDelta('.'));
        await settle(tester);
        expect(
          await tester.runAsync(storedReply),
          'Half a coach for interviews.',
        );
      });

      testWidgets('AGT-38.2 a reply that finishes after being saved as it '
          'arrived reopens whole, without Stopped', (tester) async {
        await open(tester, buddy(), locale);
        final turn = await send(tester, l10n, 'Make a coach', 'Half a coach');
        await aSecondLater(tester);
        turn.add(const TextDelta(' for interviews.'));
        turn.add(const StreamDone(FinishReason.stop));
        await tester.runAsync(turn.close);
        await settle(tester);
        expect(stopped, findsNothing);

        await open(tester, buddy(), locale);
        expect(find.text('Half a coach for interviews.'), findsOneWidget);
        expect(stopped, findsNothing);
      });
    });
  }
}

/// Lets the reply's events, its saves (the database answers outside the
/// test's fake time) and the screen catch up.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 50));
  }
}
