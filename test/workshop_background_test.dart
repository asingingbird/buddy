import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// On a phone a Workshop reply keeps Buddy running in the background as a
/// Chat reply does (owner, 2026-11-10, AGT-33.2): Workshop replies count with
/// Chat's in Android's notification ("Buddy is still working" since
/// DRAW-48 A) and in iOS's background time, going to the background saves
/// each as it stands, and when that time runs out each is saved and stopped,
/// as Chat's are.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('buddy/stream_background');
  final messenger = binding.defaultBinaryMessenger;

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    group('on ${platform.name}', () {
      late AppDatabase db;
      late ProviderContainer c;
      late _HeldLlm llm;

      /// The reply counts Buddy's OS service or background task was given.
      late List<int> counts;

      setUp(() async {
        counts = [];
        messenger.setMockMethodCallHandler(channel, (call) async {
          counts.add((call.arguments as Map)['activeStreams'] as int);
          return null;
        });
        db = AppDatabase(NativeDatabase.memory());
        llm = _HeldLlm();
        c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(llm),
            streamBackgroundCoordinatorProvider.overrideWith(
              (ref) => createStreamBackgroundCoordinator(
                ref,
                targetPlatform: platform,
              ),
            ),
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
            displayName: 'M1',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });

      tearDown(() async {
        for (final turn in [...llm.chats, ...llm.workshop]) {
          if (!turn.events.isClosed) await turn.events.close();
        }
        await pumpEventQueue();
        c.dispose();
        await pumpEventQueue();
        await db.close();
        ActivityRegistry.instance.reset();
        messenger.setMockMethodCallHandler(channel, null);
      });

      WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
      WorkshopState st() => c.read(workshopControllerProvider);

      Future<List<StoredMessage>> stored(String session) =>
          c.read(sessionRepoProvider).messagesFor(session);

      Future<void> ready(List<_Turn> turns, int count) async {
        for (var i = 0; i < 100 && turns.length < count; i++) {
          await pumpEventQueue();
        }
        expect(turns, hasLength(count));
      }

      /// A Workshop request on a screen that then closes: its reply goes on
      /// with no screen (AGT-31.5), as when Buddy is left for another app.
      Future<(Future<void>, _Turn, String)> sendAndClose() async {
        final screen = c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        final sending = ctl().send('Make an interview coach');
        await ready(llm.workshop, 1);
        final turn = llm.workshop.single;
        turn.say('Half a coach');
        await pumpEventQueue();
        final session = st().sessionId!;
        screen.close();
        await pumpEventQueue();
        return (sending, turn, session);
      }

      test('AGT-33.2 a Workshop reply counts with Chat\'s', () async {
        final chat = c.read(chatControllerProvider.notifier)..setModel('p1/m1');
        final chatting = chat.send('Hello');
        await ready(llm.chats, 1);
        await pumpEventQueue();
        expect(counts.last, 1, reason: 'the Chat reply');

        c.listen(workshopControllerProvider, (_, _) {});
        ctl().start();
        final building = ctl().send('Make an interview coach');
        await ready(llm.workshop, 1);
        await pumpEventQueue();
        expect(counts.last, 2, reason: 'Chat\'s and the Workshop\'s');

        await llm.workshop.single.end('Here is your coach.');
        await building;
        await pumpEventQueue();
        expect(counts.last, 1, reason: 'the Chat reply is still arriving');

        await llm.chats.single.end('Hi.');
        await chatting;
        await pumpEventQueue();
        expect(counts.last, 0);
      });

      test('AGT-33.2 going to the background saves a Workshop reply as it '
          'stands, and it goes on', () async {
        final (sending, turn, session) = await sendAndClose();
        // Saved as it arrives at most once a second (owner, 2026-11-11,
        // AGT-38.2): what arrived within the second is not stored yet.
        turn.say(' for interviews');
        await pumpEventQueue();
        expect((await stored(session)).last.message.text, 'Half a coach');

        (c.read(streamBackgroundCoordinatorProvider)
                as MethodChannelStreamBackgroundCoordinator)
            .didChangeAppLifecycleState(AppLifecycleState.paused);
        await pumpEventQueue();
        final saved = await stored(session);
        expect(saved.map((m) => m.message.role), [Role.user, Role.assistant]);
        expect(saved.last.message.text, 'Half a coach for interviews');
        expect(turn.cancel.isCancelled, isFalse);

        turn.say(', and the rest.');
        await turn.end();
        await sending;
        expect(
          (await stored(session)).last.message.text,
          'Half a coach for interviews, and the rest.',
        );
      });

      test('AGT-33.2 when the background time runs out, a Workshop reply is '
          'saved as it stands and stopped, as a Chat reply is', () async {
        final (sending, turn, session) = await sendAndClose();

        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('expired'),
          ),
          (_) {},
        );
        await pumpEventQueue();
        expect(turn.cancel.isCancelled, isTrue);
        expect((await stored(session)).last.message.text, 'Half a coach');

        turn.say(' Late words.');
        await turn.end();
        await sending;
        await pumpEventQueue();
        expect((await stored(session)).last.message.text, 'Half a coach');
        expect(counts.last, 0);
      });
    });
  }
}

/// A model whose Chat and Workshop turns answer only as the test says; an
/// automatic title is answered at once.
class _HeldLlm implements LlmService {
  final chats = <_Turn>[];
  final workshop = <_Turn>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final turn = _Turn(cancel ?? LlmCancelToken());
    if (req.extraTools.isNotEmpty) {
      workshop.add(turn);
    } else if (req.reasoningEnabled) {
      chats.add(turn);
    } else {
      return Stream.fromIterable(const [
        TextDelta('A title'),
        StreamDone(FinishReason.stop),
      ]);
    }
    return turn.events.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Turn {
  _Turn(this.cancel);
  final LlmCancelToken cancel;
  final events = StreamController<LlmStreamEvent>();

  void say(String text) => events.add(TextDelta(text));

  Future<void> end([String? text]) async {
    if (text != null) say(text);
    events.add(const StreamDone(FinishReason.stop));
    await events.close();
  }
}
