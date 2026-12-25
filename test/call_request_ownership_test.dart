import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

String promptOf(ChatTurnRequest request) => request.messages
    .expand((message) => message.parts)
    .whereType<TextPart>()
    .map((part) => part.text)
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CallHarness h;
  WidgetTester? widgetTester;
  setUp(() {
    h = CallHarness();
    widgetTester = null;
  });
  tearDown(() async {
    final tester = widgetTester;
    if (tester == null) {
      await h.dispose();
    } else {
      // The widget body drains controls; only real I/O remains in teardown.
      // Not h.dispose: a pause in the body saves the call (REG-215) in the
      // test's fake zone, and ending the call here would chain on that save,
      // whose futures never complete outside it.
      await tester.runAsync(() async {
        h.container.dispose();
        await h.speech.events.close();
        await h.db.close();
      });
    }
  });

  test('quick Unmute preserves the capture awaiting its final', () async {
    await h.ctl.start();
    await pumpEventQueue();
    final listens = h.speech.listens;
    h.speech.events.add(const SttPartial('My complete utterance'));
    await pumpEventQueue();
    h.ctl.mute();
    h.ctl.unmute();
    expect(h.speech.listens, listens);
    h.speech.events.add(const SttFinal('My complete utterance'));
    await pumpEventQueue();
    expect(
      h.state.turns.any(
        (turn) =>
            turn.role == Role.user && turn.text == 'My complete utterance',
      ),
      isTrue,
    );
  });
  test('paused partial tutor reply is finalized and saved by End', () async {
    final reply = StreamController<LlmStreamEvent>();
    h.llm.heldReply = reply.stream;
    await h.ctl.start();
    await pumpEventQueue();
    h.speech.events.add(const SttFinal('My question'));
    await pumpEventQueue();
    reply.add(const TextDelta('Visible partial'));
    await pumpEventQueue();
    expect(h.state.turns.last.streaming, isTrue);
    h.ctl.pause();
    expect(h.state.turns.last.streaming, isFalse);
    await h.ctl.endCall();
    final saved = await h.container
        .read(callRepoProvider)
        .loadTurns(h.ctl.currentSessionId!);
    expect(saved.any((turn) => turn.text == 'Visible partial'), isTrue);
  });

  test(
    'interrupted grammar resumes automatically and End completes review',
    () async {
      h.llm.grammarGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('I enjoy quiet weekends'));
      await pumpEventQueue();
      h.ctl.pause();
      h.llm.grammarGate!.complete();
      await pumpEventQueue();
      h.llm.grammarGate = null;
      h.ctl.resume();
      await pumpEventQueue();
      await h.ctl.endCall();
      expect(
        h.state.turns.firstWhere((turn) => turn.role == Role.user).reviewed,
        isTrue,
      );
      expect(
        h.llm.calls.where((call) => call.request.modelRef == 'test/grammar'),
        hasLength(2),
      );
    },
  );
  test(
    'Stop cancels parallel reply and grammar without accepting late events',
    () async {
      final reply = StreamController<LlmStreamEvent>();
      h.llm.heldReply = reply.stream;
      h.llm.grammarGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('I enjoy quiet weekends'));
      await pumpEventQueue();
      final replyCall = h.llm.calls.singleWhere(
        (call) =>
            call.request.modelRef == 'test/reply' &&
            call.request.messages.any((message) => message.role == Role.system),
      );
      final grammarCall = h.llm.calls.singleWhere(
        (call) => call.request.modelRef == 'test/grammar',
      );
      expect(replyCall.cancel?.isCancelled, isFalse);
      expect(grammarCall.cancel?.isCancelled, isFalse);
      expect(h.state.requestPending, isTrue);
      reply.add(const TextDelta('A partial answer'));
      await pumpEventQueue();

      h.ctl.pause();

      expect(replyCall.cancel?.isCancelled, isTrue);
      expect(grammarCall.cancel?.isCancelled, isTrue);
      expect(h.state.phase, CallPhase.paused);
      expect(h.state.requestPending, isFalse);
      expect(
        h.state.turns.any((turn) => turn.streaming || turn.grammarPending),
        isFalse,
      );
      reply.add(const TextDelta(' that arrived after Stop'));
      reply.add(
        const StreamError(LlmError(LlmErrorKind.authInvalid, 'late secret')),
      );
      await reply.close();
      h.llm.grammarGate!.complete();
      await pumpEventQueue();
      expect(h.state.error, isNull);
      expect(h.state.turns.last.text, 'A partial answer');
      expect(
        h.state.turns.firstWhere((turn) => turn.role == Role.user).reviewed,
        isFalse,
      );
      expect(h.speech.globalSpeechStops, 0);
    },
  );

  test(
    'Redo cancels only the latest grammar key, not independent earlier work',
    () async {
      h.llm.grammarGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      for (var i = 0; i < 2; i++) {
        h.speech.events.add(SttFinal('utterance $i'));
        await pumpEventQueue();
      }
      final grammar = h.llm.calls
          .where((call) => call.request.modelRef == 'test/grammar')
          .toList();
      expect(grammar, hasLength(2));

      h.ctl.cancelLastExchange();

      expect(grammar.first.cancel?.isCancelled, isFalse);
      expect(grammar.last.cancel?.isCancelled, isTrue);
      expect(h.state.requestPending, isTrue);
      h.llm.grammarGate!.complete();
      await pumpEventQueue();
      final users = h.state.turns
          .where((turn) => turn.role == Role.user)
          .toList();
      expect(users.first.reviewed, isTrue);
      expect(users.last.cancelled, isTrue);
      expect(users.last.reviewed, isFalse);
      expect(users.last.grammarPending, isFalse);
    },
  );

  test(
    'Stop of idle History review cancels the pass before its next turn',
    () async {
      await h.container
          .read(callRepoProvider)
          .saveSession(
            sessionId: 'review',
            language: 'en',
            turns: const [
              CallTurn(id: 'first', role: Role.user, text: 'First sentence'),
              CallTurn(id: 'second', role: Role.user, text: 'Second sentence'),
            ],
          );
      h.llm.grammarGate = Completer<void>();
      await h.ctl.loadSession('review');
      await pumpEventQueue();
      expect(h.state.reviewing, isTrue);
      expect(h.llm.grammarRequests, 1);
      h.ctl.pause();
      expect(h.state.reviewing, isFalse);
      expect(h.state.requestPending, isFalse);
      h.llm.grammarGate!.complete();
      await pumpEventQueue();
      expect(h.llm.grammarRequests, 1);
      expect(h.state.turns.every((turn) => turn.grammarAttempts == 0), isTrue);
      expect(h.state.turns.any((turn) => turn.grammarPending), isFalse);
    },
  );

  test('superseded capture readiness cannot reopen the microphone', () async {
    await h.ctl.start();
    await pumpEventQueue();
    h.ctl.pause();
    final before = h.speech.listens;
    h.speech.liveAvailabilityGate = Completer<void>();
    h.ctl.resume();
    await pumpEventQueue();
    h.ctl.pause();
    h.ctl.resume();
    await pumpEventQueue();
    h.speech.liveAvailabilityGate!.complete();
    await pumpEventQueue();
    expect(h.speech.listens, before + 1);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.cancelledInputs, greaterThan(0));
  });

  test(
    'Call TTS cancellation owns its subscription, never the global backend',
    () async {
      final voice = StreamController<TtsEvent>();
      var cancelled = false;
      voice.onCancel = () {
        cancelled = true;
      };
      h.speech.heldSpeech = voice.stream;
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.speaking);
      h.ctl.pause();
      await pumpEventQueue();
      expect(cancelled, isTrue);
      expect(h.speech.globalSpeechStops, 0);
      await voice.close();
    },
  );

  test(
    'a typed topic failure uses shared localized advice rather than provider text',
    () async {
      h.llm.replyException = const LlmError(
        LlmErrorKind.authInvalid,
        'private provider JSON',
      );
      await h.ctl.start();
      await pumpEventQueue();
      final l10n = h.container.read(appLocalizationsProvider);
      final notices = h.container.read(notificationServiceProvider);
      expect(notices.any((notice) => notice.message == l10n.errorAuth), isTrue);
      expect(
        notices.any(
          (notice) => notice.message.contains('private provider JSON'),
        ),
        isFalse,
      );
    },
  );

  test('Call STT error events preserve typed provider advice', () async {
    await h.ctl.start();
    await pumpEventQueue();
    h.speech.events.add(
      const SttError(
        'private speech provider JSON',
        permanent: true,
        cause: LlmError(LlmErrorKind.authInvalid, 'private key detail'),
      ),
    );
    await pumpEventQueue();
    final l10n = h.container.read(appLocalizationsProvider);
    expect(h.state.error, l10n.errorAuth);
    expect(h.state.phase, CallPhase.idle);
    expect(
      h.container
          .read(notificationServiceProvider)
          .any((notice) => notice.message.contains('private')),
      isFalse,
    );
  });

  test('Call TTS error events preserve typed provider advice', () async {
    final voice = StreamController<TtsEvent>();
    h.speech.heldSpeech = voice.stream;
    await h.ctl.start();
    await pumpEventQueue();
    voice.add(
      const TtsError(
        'private speech provider JSON',
        cause: LlmError(LlmErrorKind.quotaExceeded, 'private quota detail'),
      ),
    );
    await pumpEventQueue();
    final l10n = h.container.read(appLocalizationsProvider);
    expect(h.state.error, l10n.callErrorTtsFailed(l10n.errorQuota));
    expect(
      h.container
          .read(notificationServiceProvider)
          .any((notice) => notice.message.contains('private')),
      isFalse,
    );
    h.ctl.pause();
    await voice.close();
  });

  Future<void> pumpCall(WidgetTester tester, {bool visible = true}) async {
    widgetTester = tester;
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        TickerMode(enabled: visible, child: const CallScreen()),
      ),
    );
    await tester.pump();
  }

  /// Unmounts the screen. Leaving it pauses the call, and a pause saves the
  /// call (REG-215); the save does real I/O, so it lands here rather than
  /// under the teardown that ends the call.
  Future<void> leaveCall(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    bool saving() => ActivityRegistry.instance.running.contains(Activity.call);
    for (var i = 0; i < 20 && saving(); i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
    }
  }

  /// No Stop of any kind on the screen. Call's aids (topics, tips, the
  /// grammar check) have no Stop since 0a561739 dropped Stop aids; every
  /// Stop now takes the place of the action it stops (a Read or Replay chip,
  /// drawn with the stop icon and the Stop label), and none of those runs
  /// in these cases, so a Stop shown here is one for the pending aids.
  void expectNoStop() {
    final l10n = h.container.read(appLocalizationsProvider);
    expect(find.byType(CircleStopButton), findsNothing);
    expect(find.byIcon(AppIcons.stop), findsNothing);
    expect(find.text(l10n.actionStop), findsNothing);
  }

  testWidgets('background topics show no Stop', (tester) async {
    h.llm.topicGate = Completer<void>();
    await tester.runAsync(() async {
      await h.ctl.start();
      await pumpEventQueue();
    });
    await pumpCall(tester);
    expect(h.state.requestPending, isTrue);
    expectNoStop();
    final topicCall = h.llm.calls.singleWhere(
      (call) => promptOf(call.request).contains('TOPIC:'),
    );
    expect(topicCall.cancel?.isCancelled, isFalse);
    h.llm.topicGate!.complete();
    await leaveCall(tester);
  });

  testWidgets(
    'explicit tips stay bounded without a Stop or interrupting capture',
    (tester) async {
      // The tips' 35-second limit, made short so it is passed in a second.
      await tester.runAsync(h.dispose);
      h = CallHarness(
        overrides: [
          callHintTimeoutProvider.overrideWithValue(
            const Duration(milliseconds: 500),
          ),
        ],
      );
      h.llm.hintGate = Completer<void>();
      h.llm.grammarGate = Completer<void>();
      await tester.runAsync(() async {
        await h.ctl.start();
        await pumpEventQueue();
        h.speech.events.add(const SttFinal('I enjoy quiet weekends'));
        await pumpEventQueue();
        h.ctl.requestHints();
        await pumpEventQueue();
      });
      await pumpCall(tester);
      expect(h.state.requestPending, isTrue);
      expectNoStop();
      final phase = h.state.phase;
      final cancelledInputs = h.speech.cancelledInputs;
      final hint = h.llm.calls.lastWhere(
        (call) => promptOf(call.request).contains('has gone quiet'),
      );
      final grammar = h.llm.calls.singleWhere(
        (call) => call.request.modelRef == 'test/grammar',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 1)),
      );
      await tester.pump();
      expect(hint.cancel?.isCancelled, isTrue);
      expect(grammar.cancel?.isCancelled, isFalse);
      expect(h.state.phase, phase);
      expect(h.speech.cancelledInputs, cancelledInputs);
      expect(h.state.requestPending, isTrue);
      expect(h.container.read(notificationServiceProvider), isEmpty);
      h.llm.hintGate!.complete();
      h.llm.grammarGate!.complete();
      await leaveCall(tester);
    },
  );

  test('speaking cancels stale explicit tips before automatic hints', () async {
    h.llm.hintGate = Completer<void>();
    await h.ctl.start();
    await pumpEventQueue();
    h.ctl.requestHints();
    await pumpEventQueue();
    h.speech.events.add(const SttFinal('A new question'));
    await pumpEventQueue();
    expect(h.state.requestPending, isTrue);
    h.llm.hintGate!.complete();
    await pumpEventQueue();
  });

  testWidgets('hiding the Call tab pauses requests and its own input', (
    tester,
  ) async {
    h.llm.topicGate = Completer<void>();
    await tester.runAsync(() async {
      await h.ctl.start();
      await pumpEventQueue();
    });
    await pumpCall(tester);
    final topicCall = h.llm.calls.singleWhere(
      (call) => promptOf(call.request).contains('TOPIC:'),
    );
    final cancelledBefore = h.speech.cancelledInputs;

    await pumpCall(tester, visible: false);

    expect(h.state.phase, CallPhase.paused);
    expect(topicCall.cancel?.isCancelled, isTrue);
    expect(h.speech.cancelledInputs, greaterThan(cancelledBefore));
    h.llm.topicGate!.complete();
    await tester.pump();
    expect(h.state.topics, isEmpty);
    await leaveCall(tester);
  });

  Future<void> pumpRead(WidgetTester tester, {bool visible = true}) async {
    widgetTester = tester;
    await tester.runAsync(() async {
      h.container.read(callProvider);
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        h.container,
        TickerMode(
          enabled: visible,
          child: const CallBubble(
            turn: CallTurn(
              id: 'read',
              role: Role.assistant,
              text: 'A tutor sentence.',
            ),
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pump();
  }

  Future<void> closeVoice(
    WidgetTester tester,
    StreamController<TtsEvent> voice,
  ) async {
    final closed = voice.close();
    await tester.pump();
    await tester.runAsync(() async => await closed);
    expect(voice.isClosed, isTrue);
    expect(voice.hasListener, isFalse);
  }

  testWidgets(
    'Read preserves typed TTS causes without exposing provider text',
    (tester) async {
      final voice = StreamController<TtsEvent>();
      h.speech.heldSpeech = voice.stream;
      await pumpRead(tester);
      final l10n = h.container.read(appLocalizationsProvider);
      await tester.tap(find.text(l10n.callHearAgain));
      await tester.pump();
      voice.add(
        const TtsError(
          'private speech provider JSON',
          cause: LlmError(LlmErrorKind.authInvalid, 'private key detail'),
        ),
      );
      await tester.pump();
      final notices = h.container.read(notificationServiceProvider);
      expect(
        notices.any(
          (notice) =>
              notice.message == l10n.callErrorReadAloudFailed(l10n.errorAuth),
        ),
        isTrue,
      );
      expect(
        notices.any((notice) => notice.message.contains('private')),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await closeVoice(tester, voice);
    },
  );

  testWidgets(
    'Read swaps to an equal-sized Stop during readiness and restores on cancel',
    (tester) async {
      h.speech.readAvailabilityGate = Completer<void>();
      await pumpRead(tester);
      final l10n = h.container.read(appLocalizationsProvider);
      final read = find.ancestor(
        of: find.text(l10n.callHearAgain),
        matching: find.byType(InkWell),
      );
      final idleRect = tester.getRect(read);
      await tester.tap(read);
      await tester.pump();
      final stop = find.ancestor(
        of: find.text(l10n.actionStop),
        matching: find.byType(InkWell),
      );
      expect(stop, findsOneWidget);
      expect(tester.getRect(stop), idleRect);
      expect(find.text(l10n.callHearAgain).hitTestable(), findsNothing);
      await tester.tap(stop);
      await tester.pump();
      h.speech.readAvailabilityGate!.complete();
      await tester.pump();
      expect(find.text(l10n.callHearAgain), findsOneWidget);
      expect(tester.getRect(read), idleRect);
      expect(find.text(l10n.actionStop), findsNothing);
      expect(h.speech.spoken, 0);
      expect(h.speech.globalSpeechStops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('hidden Read cancels preparation and playback', (tester) async {
    h.speech.readAvailabilityGate = Completer<void>();
    final voice = StreamController<TtsEvent>();
    var cancelled = false;
    voice.onCancel = () {
      cancelled = true;
    };
    h.speech.heldSpeech = voice.stream;
    await pumpRead(tester);
    final l10n = h.container.read(appLocalizationsProvider);
    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    await pumpRead(tester, visible: false);
    h.speech.readAvailabilityGate!.complete();
    await tester.pump();
    expect(
      h.speech.spoken,
      0,
      reason: 'hidden preparation must not start speech',
    );
    expect(cancelled, isFalse, reason: 'the utterance has not been subscribed');
    expect(h.speech.globalSpeechStops, 0);
    await pumpRead(tester);
    expect(find.text(l10n.callHearAgain), findsOneWidget);
    await tester.tap(find.text(l10n.callHearAgain));
    await tester.pump();
    expect(h.speech.spoken, 1);
    await pumpRead(tester, visible: false);
    expect(
      cancelled,
      isTrue,
      reason: 'hiding active playback cancels its utterance',
    );
    expect(h.speech.globalSpeechStops, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await closeVoice(tester, voice);
  });

  testWidgets(
    'disposing Read cancels its utterance without stopping another Call utterance',
    (tester) async {
      final read = StreamController<TtsEvent>();
      var readCancelled = false;
      read.onCancel = () {
        readCancelled = true;
      };
      h.speech.heldSpeech = read.stream;
      await pumpRead(tester);
      final l10n = h.container.read(appLocalizationsProvider);
      await tester.tap(find.text(l10n.callHearAgain));
      await tester.pump();
      final callVoice = StreamController<TtsEvent>();
      var callCancelled = false;
      callVoice.onCancel = () {
        callCancelled = true;
      };
      h.speech.heldSpeech = callVoice.stream;
      await tester.runAsync(() async {
        await h.ctl.start();
        await pumpEventQueue();
      });
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());

      expect(readCancelled, isTrue);
      expect(callCancelled, isFalse);
      expect(h.speech.globalSpeechStops, 0);
      h.ctl.pause();
      await tester.pump();
      await closeVoice(tester, read);
      await closeVoice(tester, callVoice);
    },
  );
}
