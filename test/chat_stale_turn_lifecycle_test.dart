import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

/// A reply that arrives after the user has moved on must not land in the
/// conversation they moved on TO.
///
/// This is the failure the session epoch exists to prevent, and it had never
/// been pinned: opening a saved session while a reply was still streaming, or
/// starting a new one, left the in-flight turn writing its deltas into the
/// freshly-loaded messages — visibly, as text appearing under someone else's
/// prompt. It reproduces only when the stream resumes AFTER the switch, which is
/// exactly the interleaving real timing makes unreliable, so every test here
/// drives the stream by hand through [ScriptedStream] / [Gate].
///
/// The controller now expresses the guard through `OperationOwner`; these tests
/// are written against the controller's OBSERVABLE behaviour, so they hold
/// whichever way the guard is spelled.
void main() {
  late AppDatabase db;
  late _ScriptedLlm llm;
  late ProviderContainer container;

  /// True once a test disposed the container itself (the disposal test does), so
  /// teardown does not dispose it twice.
  var disposed = false;

  setUp(() {
    disposed = false;
    db = AppDatabase(NativeDatabase.memory());
    llm = _ScriptedLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
  });

  tearDown(() async {
    // `build()` kicks off a fire-and-forget settings load. Disposing while it is
    // still in flight makes it touch a dead `ref` — a pre-existing property of
    // the controller, and noise that would look like a failure of the lifecycle
    // under test. Let it finish first.
    await pumpMicrotasks();
    if (!disposed) container.dispose();
    await db.close();
  });

  ChatController controller() =>
      container.read(chatControllerProvider.notifier);
  ChatState state() => container.read(chatControllerProvider);

  /// Seeds a saved session with one stored user message, so `openSession` has
  /// something recognisable to load.
  Future<void> seedSession(String id, String text) async {
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(id: id, title: text, createdAt: 1, updatedAt: 1),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '${id}_u1',
        sessionId: id,
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart(text)]),
      ),
    );
  }

  /// Starts a turn and parks it just after the model produced [firstDelta].
  ///
  /// Returns the un-awaited `send` future so a test can settle it AFTER driving
  /// the interleaving it cares about.
  Future<Future<void>> startParkedTurn({String firstDelta = 'partial'}) async {
    final ctl = controller();
    ctl.setModel('p1/m1');
    final sending = ctl.send('a question');
    await llm.script.listened;
    await llm.script.emit(TextDelta(firstDelta));
    return Future.value(sending);
  }

  group('a turn superseded by a session switch', () {
    test('stops writing its deltas into the newly opened session', () async {
      await seedSession('saved', 'an older conversation');
      final sending = await startParkedTurn();
      expect(
        state().messages.last.text,
        'partial',
        reason: 'the first delta landed while the turn was still current',
      );

      // The user opens history mid-reply.
      await controller().openSession('saved');
      expect(state().messages.single.text, 'an older conversation');

      // The abandoned stream resumes and finishes.
      await llm.script.emit(const TextDelta(' MORE'));
      await llm.script.emit(const StreamDone(FinishReason.stop));
      await llm.script.close();
      await sending;

      final texts = state().messages.map((m) => m.text).toList();
      expect(
        texts,
        ['an older conversation'],
        reason:
            'a stale delta must not appear under the loaded conversation — '
            'that is the bug users saw as text writing itself',
      );
      expect(texts.join(), isNot(contains('MORE')));
    });

    test('stops writing when the user starts a NEW session instead', () async {
      final sending = await startParkedTurn();

      controller().newSession();
      expect(state().messages, isEmpty);

      await llm.script.emit(const TextDelta(' MORE'));
      await llm.script.emit(const StreamDone(FinishReason.stop));
      await llm.script.close();
      await sending;

      expect(
        state().messages,
        isEmpty,
        reason: 'the fresh canvas must stay empty',
      );
    });

    test(
      'continues streaming after navigation and saves its full reply',
      () async {
        final sending = await startParkedTurn();
        expect(llm.lastCancel, isNotNull);
        expect(llm.lastCancel!.isCancelled, isFalse);

        controller().newSession();

        expect(
          llm.lastCancel!.isCancelled,
          isFalse,
          reason: 'navigation must not cancel the reply',
        );
        await llm.script.emit(const TextDelta(' complete'));
        await llm.script.emit(const StreamDone(FinishReason.stop));
        await llm.script.close();
        await sending;
        final sessions = await container
            .read(sessionRepoProvider)
            .allSessions();
        final stored = await container
            .read(sessionRepoProvider)
            .messagesFor(sessions.single.id);
        expect(stored.map((m) => m.message.text), [
          'a question',
          'partial complete',
        ]);
        expect(stored.last.incomplete, isFalse);
      },
    );

    test('leaves the loaded session settled, not stuck sending', () async {
      // `sending` belongs to whatever is on screen. A stale turn finishing must
      // not reach in and flip the loaded session's state — that left the
      // composer disabled with nothing generating.
      final sending = await startParkedTurn();
      await seedSession('saved', 'an older conversation');
      await controller().openSession('saved');

      await llm.script.emit(const StreamDone(FinishReason.stop));
      await llm.script.close();
      await sending;

      expect(state().messages.single.text, 'an older conversation');
      expect(
        state().messages.single.streaming,
        isFalse,
        reason: 'the loaded message was never streaming',
      );
    });

    test('a stale error is not shown over the loaded conversation', () async {
      // The failure path of the same race: a superseded turn erroring used to
      // paint its error banner onto whatever was on screen.
      await seedSession('saved', 'an older conversation');
      final sending = await startParkedTurn();
      await controller().openSession('saved');

      await llm.script.emitError(const InjectedFault('provider exploded'));
      await llm.script.close();
      await sending;

      expect(state().messages.single.error, isNull);
      expect(state().messages, hasLength(1));
    });
  });

  group('a session load superseded by another', () {
    test('the slower load does not overwrite the newer one', () async {
      // Two taps in history: the first read is slow, the second fast. Whichever
      // finishes last used to win, so the panel showed the session the user did
      // not pick. The first session's messages are held on a gate until the
      // second open has finished: one in-memory database answers in the order
      // it was asked, so without the gate the first load is never the slower.
      container.dispose();
      final sessions = _GatedSessions(db);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          sessionRepoProvider.overrideWithValue(sessions),
        ],
      );
      await seedSession('first', 'the first conversation');
      await seedSession('second', 'the second conversation');
      final firstRead = sessions.hold('first');

      final ctl = controller();
      final slow = ctl.openSession('first');
      await firstRead.pending;
      await ctl.openSession('second');
      expect(state().messages.single.text, 'the second conversation');

      firstRead.complete(null);
      await slow;

      expect(
        state().messages.single.text,
        'the second conversation',
        reason: 'the session the user picked last is the one that must show',
      );
      expect(ctl.currentSessionId, 'second');
    });

    test('re-opening the same session repeatedly settles correctly', () async {
      await seedSession('saved', 'an older conversation');
      final ctl = controller();
      final loads = [for (var i = 0; i < 4; i++) ctl.openSession('saved')];
      await Future.wait(loads);

      expect(state().messages, hasLength(1));
      expect(ctl.currentSessionId, 'saved');
    });
  });

  group('stop()', () {
    test('cancels the live turn and marks the reply incomplete', () async {
      final sending = await startParkedTurn();

      controller().stop();

      expect(llm.lastCancel!.isCancelled, isTrue);
      expect(state().sending, isFalse);
      expect(state().messages.last.incomplete, isTrue);
      // The cancelled turn keeps what it had produced — a stop is not an undo.
      expect(state().messages.last.text, 'partial');

      await llm.script.close();
      await sending;
    });

    test('after the turn finished, stop() has nothing to cancel', () async {
      // Releasing the handle when the turn ends is what stops a later `stop()`
      // from "cancelling" a completed stream (and, before, from cancelling a
      // token that a NEWER turn was relying on).
      final sending = await startParkedTurn();
      await llm.script.emit(const StreamDone(FinishReason.stop));
      await llm.script.close();
      await sending;
      final finished = llm.lastCancel!;
      expect(finished.isCancelled, isFalse);

      controller().stop();

      expect(
        finished.isCancelled,
        isFalse,
        reason: 'a finished turn is not cancellable',
      );
    });

    test('stop() on an idle controller is harmless', () {
      expect(controller().stop, returnsNormally);
      expect(state().sending, isFalse);
    });
  });

  group('disposal', () {
    test('disposing cancels the turn still in flight', () async {
      final sending = await startParkedTurn();
      final cancel = llm.lastCancel!;

      // Settle the controller's own fire-and-forget settings load first, so the
      // disposal under test is the only thing racing.
      await pumpMicrotasks();
      container.dispose();
      disposed = true;

      expect(cancel.isCancelled, isTrue);
      // A real provider stream ends when its token is cancelled; the scripted
      // one is closed here to stand in for that.
      await llm.script.close();
      await sending;
    });
  });
}

/// An [LlmService] whose reply stream the TEST emits, event by event.
///
/// The only fake in this file, and it deliberately does nothing clever: the
/// point is that the controller's lifecycle is the sole variable, and that the
/// exact interleaving of "user acts" and "model responds" is chosen by the test
/// rather than by the scheduler.
class _ScriptedLlm implements LlmService {
  final ScriptedStream<LlmStreamEvent> script = ScriptedStream();

  /// The cancel token of the most recent turn, so a test can assert the
  /// abandoned request was actually stopped.
  LlmCancelToken? lastCancel;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (!req.reasoningEnabled) return const Stream.empty();
    lastCancel = cancel;
    return script.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The app's session repo, but the messages of a session the test holds are
/// read only once the test opens its [Gate].
class _GatedSessions extends SessionRepo {
  _GatedSessions(super.db);

  final _gates = <String, Gate<void>>{};

  Gate<void> hold(String sessionId) => _gates[sessionId] = Gate<void>();

  @override
  Future<List<StoredMessage>> messagesFor(String sessionId) async {
    await _gates[sessionId]?.future;
    return super.messagesFor(sessionId);
  }
}
