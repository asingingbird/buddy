import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A Workshop reply cut off shows Chat's gray "Stopped" line under it, as a
/// Chat reply does (owner, 2026-11-11, AGT-33.8 B): whoever cut it off (the
/// user's Stop, or Buddy being ended after going to the background saved it
/// as it stood), also after the session is reopened by a fresh Buddy. A
/// reply that finished shows none, and one that failed shows its error alone.

/// The helper's turns answer only as the test says; Stop ends a turn as the
/// real service does. An automatic title is answered at once.
class _HeldLlm extends Fake implements LlmService {
  final turns = <_Turn>[];
  final _tokens = <String, Set<LlmCancelToken>>{};

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.extraTools.isEmpty) {
      return Stream.fromIterable(const [
        TextDelta('A title'),
        StreamDone(FinishReason.stop),
      ]);
    }
    final turn = _Turn();
    turns.add(turn);
    if (cancel != null) _tokens.putIfAbsent(req.modelRef, () => {}).add(cancel);
    unawaited(
      cancel?.dioToken.whenCancel.then((_) {
        if (!turn.events.isClosed) unawaited(turn.end());
      }),
    );
    return turn.events.stream;
  }

  /// As the real service does when a provider or model is removed
  /// (ProvidersController.deleteModel and deleteProvider): the requests to
  /// that model are cancelled.
  @override
  void cancelRequestsFor(String modelRef) {
    for (final token in _tokens[modelRef] ?? const <LlmCancelToken>{}) {
      token.cancel();
    }
  }
}

class _Turn {
  final events = StreamController<LlmStreamEvent>();

  void say(String text) => events.add(TextDelta(text));

  Future<void> end([FinishReason reason = FinishReason.stop]) async {
    events.add(StreamDone(reason));
    await events.close();
  }

  Future<void> fail() async {
    events.add(const StreamError(LlmError(LlmErrorKind.server, 'Overloaded')));
    await end(FinishReason.error);
  }
}

/// The phone's background signals, fired by the test.
class _Background implements StreamBackgroundCoordinator {
  final pauses = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get backgrounded => pauses.stream;
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(StreamSource source, int count) async {}
  @override
  Future<void> dispose() async => pauses.close();
}

void main() {
  late AppDatabase db;
  late _HeldLlm llm;
  late _Background background;
  final containers = <ProviderContainer>[];

  /// A Buddy on the same database: a fresh one stands for Buddy started
  /// again after it was ended.
  ProviderContainer buddy() {
    llm = _HeldLlm();
    background = _Background();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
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

  /// Sends [text] and lets the helper start its reply with [reply].
  Future<_Turn> send(
    WidgetTester tester,
    AppLocalizations l10n,
    String text,
    String reply,
  ) async {
    final asked = llm.turns.length;
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(TextField),
      ),
      text,
    );
    await tester.pump();
    await tester.tap(findTooltip(l10n.actionSend));
    for (var i = 0; i < 20 && llm.turns.length == asked; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final turn = llm.turns.last;
    turn.say(reply);
    await settle(tester);
    expect(find.textContaining(reply), findsOneWidget);
    return turn;
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.tap(find.byType(CircleStopButton));
    await settle(tester);
  }

  /// Saves the replies still arriving as they stand, as going to the
  /// background on a phone does.
  Future<void> goToBackground(WidgetTester tester) async {
    background.pauses.add(null);
    await settle(tester);
  }

  /// The y of [finder]'s top, to tell which reply a line is under.
  double top(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dy;

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final stopped = find.text(l10n.chatStopped);

    group(locale.languageCode, () {
      testWidgets('AGT-33.8 a reply saved by going to the background and cut '
          'off by Buddy being ended reopens marked Stopped', (tester) async {
        final first = buddy();
        await open(tester, first, locale);
        await send(tester, l10n, 'Make an interview coach', 'Half a coach');
        await goToBackground(tester);
        expect(stopped, findsNothing, reason: 'it is still arriving');

        // Buddy is ended: nothing more of the first Buddy runs, and a fresh
        // one opens the session from the database.
        await open(tester, buddy(), locale);
        expect(find.text('Half a coach'), findsOneWidget);
        expect(stopped, findsOneWidget);
        expect(
          top(tester, stopped),
          greaterThan(top(tester, find.text('Half a coach'))),
        );
      });

      testWidgets('AGT-33.8 the Workshop\'s Stop marks the reply Stopped, '
          'also after reopening', (tester) async {
        await open(tester, buddy(), locale);
        await send(tester, l10n, 'Make an interview coach', 'Half a coach');
        await stop(tester);
        expect(find.byType(CircleStopButton), findsNothing);
        expect(stopped, findsOneWidget);

        await open(tester, buddy(), locale);
        expect(find.text('Half a coach'), findsOneWidget);
        expect(stopped, findsOneWidget);
      });

      testWidgets('AGT-38.1 a reply cut off by removing its model is marked '
          'Stopped, also after reopening', (tester) async {
        await open(tester, buddy(), locale);
        await send(tester, l10n, 'Make an interview coach', 'Half a coach');
        // Settings → Providers removes the model while the reply arrives.
        llm.cancelRequestsFor('p1/m1');
        await settle(tester);
        expect(find.byType(CircleStopButton), findsNothing);
        expect(find.text('Half a coach'), findsOneWidget);
        expect(stopped, findsOneWidget);

        // A fresh Buddy reads it from the database.
        await open(tester, buddy(), locale);
        expect(find.text('Half a coach'), findsOneWidget);
        expect(stopped, findsOneWidget);
      });

      testWidgets('AGT-33.8 a reply that finishes shows no Stopped, also when '
          'going to the background saved it while it arrived', (tester) async {
        await open(tester, buddy(), locale);
        await send(tester, l10n, 'Make an interview coach', 'Half a coach');
        await stop(tester);
        final turn = await send(tester, l10n, 'Go on', 'The whole');
        await goToBackground(tester);
        turn.say(' coach.');
        await turn.end();
        await settle(tester);

        // Only the first reply, which was stopped, is marked.
        void markedOnce() {
          expect(find.text('The whole coach.'), findsOneWidget);
          expect(stopped, findsOneWidget);
          expect(
            top(tester, stopped),
            lessThan(top(tester, find.text('The whole coach.'))),
          );
        }

        markedOnce();
        await open(tester, buddy(), locale);
        markedOnce();
      });

      testWidgets('AGT-33.8 a reply that failed shows its error alone, '
          'also after reopening', (tester) async {
        await open(tester, buddy(), locale);
        await send(tester, l10n, 'Make an interview coach', 'Half a coach');
        await stop(tester);
        final turn = await send(tester, l10n, 'Go on', 'The whole');
        await goToBackground(tester);
        await turn.fail();
        await settle(tester);

        final saved = await tester.runAsync(
          () => SessionRepo(db).messagesFor('w1'),
        );
        final error = presentWorkshopError(
          l10n,
          saved!.last.versions!.single.error,
        )!;

        // The failed reply shows its error and no Stopped; the stopped one
        // above it keeps its mark.
        void errorAlone() {
          expect(find.text(error), findsOneWidget);
          expect(stopped, findsOneWidget);
          expect(top(tester, stopped), lessThan(top(tester, find.text(error))));
          expect(
            top(tester, stopped),
            lessThan(top(tester, find.text('The whole'))),
          );
        }

        errorAlone();
        await open(tester, buddy(), locale);
        errorAlone();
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
