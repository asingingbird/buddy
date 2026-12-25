import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as entities;
import 'package:buddy/domain/entities/provider.dart' show ModelCapabilities;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

class _Llm implements LlmService {
  final requests = <ChatTurnRequest>[];
  bool autoSummary = false;
  bool holdTitles = false;
  final titleCancels = <LlmCancelToken?>[];
  final titleScripts = <ScriptedStream<LlmStreamEvent>>[];
  final cancels = <LlmCancelToken?>[];
  final scripts = <ScriptedStream<LlmStreamEvent>>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (!req.reasoningEnabled) {
      if (!holdTitles) return const Stream.empty();
      titleCancels.add(cancel);
      final script = ScriptedStream<LlmStreamEvent>();
      titleScripts.add(script);
      return script.stream;
    }
    requests.add(req);
    cancels.add(cancel);
    if (autoSummary && req.messages.first.text.startsWith('Summarize')) {
      return Stream.fromIterable(const [
        TextDelta('bounded summary'),
        StreamDone(FinishReason.stop),
      ]);
    }
    final script = ScriptedStream<LlmStreamEvent>();
    scripts.add(script);
    return script.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RetryAdapter implements APIClient {
  _RetryAdapter({required this.partial});
  final bool partial;
  int calls = 0;
  @override
  ProviderKind get kind => ProviderKind.openai;
  @override
  bool preservesTextFileAttachments(String modelApiName) => false;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials credentials, {
    required CancelToken cancelToken,
  }) async* {
    if (!request.reasoningEnabled) return;
    calls++;
    if (calls == 1) {
      if (partial) yield const TextDelta('partial');
      yield const StreamError(
        LlmError(
          LlmErrorKind.rateLimited,
          'rate limited',
          httpStatus: 429,
          retryAfter: Duration.zero,
        ),
      );
      yield const StreamDone(FinishReason.error);
    } else {
      yield const TextDelta('full reply');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Background implements StreamBackgroundCoordinator {
  final counts = <int>[];
  final pauses = StreamController<void>.broadcast(sync: true);
  final expirations = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get backgrounded => pauses.stream;
  @override
  Stream<void> get expired => expirations.stream;
  @override
  Future<void> updateActiveStreams(StreamSource source, int count) async =>
      counts.add(count);
  @override
  Future<void> dispose() async {
    await pauses.close();
    await expirations.close();
  }
}

class _HeldFinalRepo extends SessionRepo {
  _HeldFinalRepo(super.db);
  bool holdFinal = false;
  bool failOpen = false;
  Completer<void>? openGate;
  final openStarted = Completer<void>();
  @override
  Future<SessionRow?> sessionById(String id) async {
    if (openGate != null && id == 'broken') {
      openStarted.complete();
      await openGate!.future;
    }
    if (failOpen && (openGate == null || id == 'broken')) {
      throw StateError('injected history read failure');
    }
    return super.sessionById(id);
  }

  final finalStarted = Completer<void>();
  final releaseFinal = Completer<void>();
  final writes = <bool>[];

  /// When set, holds every save of a reply still streaming until completed.
  Completer<void>? holdStreaming;

  /// Makes the next save of a reply still streaming fail (after any hold),
  /// as a full disk would.
  bool failStreaming = false;

  @override
  Future<void> insertAssistantMessage(StoredMessage message) async {
    writes.add(message.incomplete);
    if (holdFinal && !message.incomplete) {
      finalStarted.complete();
      await releaseFinal.future;
    }
    if (message.incomplete) {
      await holdStreaming?.future;
      if (failStreaming) {
        failStreaming = false;
        throw StateError('injected streaming save failure');
      }
    }
    await super.insertAssistantMessage(message);
  }
}

/// Keeps every reference release's future, so a test can wait for the
/// unawaited release `newSession` starts, file delete included, before its
/// temp folder goes (IMP-09).
class _ReleaseRecordingStore extends AttachmentStore {
  _ReleaseRecordingStore(super.db);
  final releases = <Future<void>>[];

  @override
  Future<void> decRef(String id) {
    final release = super.decRef(id);
    releases.add(release);
    return release;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _HeldFinalRepo repo;
  late _Llm llm;
  late _Background background;
  late ProviderContainer container;
  late _ReleaseRecordingStore attachments;
  ChatController chat() => container.read(chatControllerProvider.notifier);
  ChatState state() => container.read(chatControllerProvider);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = _HeldFinalRepo(db);
    attachments = _ReleaseRecordingStore(db);
    llm = _Llm();
    background = _Background();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionRepoProvider.overrideWithValue(repo),
        attachmentStoreProvider.overrideWithValue(attachments),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
    chat().setModel('p/m');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await background.dispose();
    await db.close();
  });

  Future<void> ready(int index) async {
    for (
      var attempt = 0;
      attempt < 100 && llm.scripts.length <= index;
      attempt++
    ) {
      await pumpMicrotasks();
    }
    expect(llm.scripts.length, greaterThan(index));
    await llm.scripts[index].listened;
  }

  Future<void> finish(int index, String tail) async {
    await llm.scripts[index].emit(TextDelta(tail));
    await llm.scripts[index].emit(const StreamDone(FinishReason.stop));
    await llm.scripts[index].close();
  }

  test(
    'Chat deletion cancels its owned background title and ignores late text',
    () async {
      llm.holdTitles = true;
      final id = chat().currentSessionId;
      final sending = chat().send('provisional title');
      await ready(0);
      await finish(0, 'answer');
      await sending;
      for (var i = 0; i < 100 && llm.titleScripts.isEmpty; i++) {
        await pumpMicrotasks();
      }
      expect(llm.titleScripts, hasLength(1));
      await llm.titleScripts.single.listened;
      await chat().detachSessionForDeletion(id);
      expect(llm.titleCancels.single!.isCancelled, isTrue);
      await llm.titleScripts.single.emit(const TextDelta('late title'));
      await llm.titleScripts.single.close();
      await pumpMicrotasks();
      final row = await container.read(sessionRepoProvider).sessionById(id);
      expect(row!.title, 'provisional title');
    },
  );

  test(
    'background Chat title failure keeps provisional title without a toast',
    () async {
      llm.holdTitles = true;
      final id = chat().currentSessionId;
      final sending = chat().send('provisional title');
      await ready(0);
      await finish(0, 'answer');
      await sending;
      for (var i = 0; i < 100 && llm.titleScripts.isEmpty; i++) {
        await pumpMicrotasks();
      }
      expect(llm.titleScripts, hasLength(1));
      await llm.titleScripts.single.listened;
      await llm.titleScripts.single.emit(
        const StreamError(LlmError(LlmErrorKind.badRequest, 'provider detail')),
      );
      await llm.titleScripts.single.close();
      await pumpMicrotasks();
      expect(
        (await container.read(sessionRepoProvider).sessionById(id))!.title,
        'provisional title',
      );
      expect(container.read(notificationServiceProvider), isEmpty);
    },
  );

  test(
    'two chats stream independently, reopening restores live reply',
    () async {
      final a = chat().currentSessionId;
      final first = chat().send('prompt A');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('A first'));
      chat().newSession();
      final b = chat().currentSessionId;
      final second = chat().send('prompt B');
      await ready(1);
      await llm.scripts[1].emit(const TextDelta('B first'));
      await chat().openSession(a);
      expect(state().sending, isTrue);
      expect(state().messages.last.streaming, isTrue);
      expect(state().messages.last.text, 'A first');
      await finish(0, ' A end');
      await first;
      expect(state().messages.last.text, 'A first A end');
      await finish(1, ' B end');
      await second;
      final sessions = container.read(sessionRepoProvider);
      final storedA = await sessions.messagesFor(a);
      final storedB = await sessions.messagesFor(b);
      expect(storedA.map((m) => m.message.text), ['prompt A', 'A first A end']);
      expect(storedB.map((m) => m.message.text), ['prompt B', 'B first B end']);
      expect(storedA.last.incomplete, isFalse);
      expect(storedB.last.incomplete, isFalse);
      expect(background.counts, contains(2));
      expect(background.counts.last, 0);
    },
  );

  // The once-a-second save of a streaming reply was awaited inside the
  // stream's loop, so every event waited for it, and a reply carrying many
  // tool-step pictures writes megabytes each time (CHAT-65 line 4).
  test('a reply streams on while its once-a-second save is slow, one save '
      'at a time', () async {
    final hold = repo.holdStreaming = Completer<void>();
    final id = chat().currentSessionId;
    final sending = chat().send('question');
    await ready(0);
    String shown() => state().messages.last.text;
    Future<void> streamOn(String text) async {
      // Past the second between saves.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await llm.scripts[0].emit(TextDelta(text));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    await llm.scripts[0].emit(const TextDelta('a'));
    await pumpMicrotasks();
    expect(repo.writes, [true]);
    await streamOn('b');
    expect(shown(), 'ab');
    await streamOn('c');
    expect(shown(), 'abc');

    hold.complete();
    await pumpMicrotasks(turns: 50);
    // No save waited behind the held one.
    expect(repo.writes, [true]);
    await finish(0, 'd');
    await sending;
    expect(
      [for (final m in await repo.messagesFor(id)) m.message.text],
      ['question', 'abcd'],
    );
  });

  // A save that fails still ends the reply as when each save was awaited:
  // at the next event, or as it ends when the save fails after its last.
  test(
    'a reply whose save fails as it streams ends at its next event',
    () async {
      repo.failStreaming = true;
      final sending = chat().send('question');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('a'));
      await pumpMicrotasks();
      await llm.scripts[0].emit(const TextDelta('b'));
      // Ended with no StreamDone.
      await sending.timeout(const Duration(seconds: 5));
      final reply = state().messages.last;
      expect((reply.text, reply.incomplete), ('ab', true));
      expect(reply.error, isNotNull);
    },
  );

  test('a reply whose save fails after its last event ends failed', () async {
    final hold = repo.holdStreaming = Completer<void>();
    repo.failStreaming = true;
    final sending = chat().send('question');
    await ready(0);
    await llm.scripts[0].emit(const TextDelta('a'));
    final finishing = finish(0, 'b');
    await pumpMicrotasks(turns: 20);
    hold.complete();
    await finishing;
    await sending;
    final reply = state().messages.last;
    expect((reply.text, reply.incomplete), ('ab', true));
    expect(reply.error, isNotNull);
  });

  test('Stop cancels the open chat, not a background chat', () async {
    final a = chat().currentSessionId;
    final first = chat().send('A');
    await ready(0);
    await llm.scripts[0].emit(const TextDelta('partial A'));
    chat().newSession();
    final second = chat().send('B');
    await ready(1);
    await llm.scripts[1].emit(const TextDelta('partial B'));
    chat().stop();
    expect(llm.cancels[0]!.isCancelled, isFalse);
    expect(llm.cancels[1]!.isCancelled, isTrue);
    await llm.scripts[1].close();
    await second;
    await finish(0, ' complete');
    await first;
    expect(
      (await container.read(sessionRepoProvider).messagesFor(a))
          .last
          .message
          .text,
      'partial A complete',
    );
  });

  test(
    'REG-121.1 pause during final save cannot overwrite completion',
    () async {
      repo.holdFinal = true;
      final id = chat().currentSessionId;
      final sending = chat().send('complete reply');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('answer'));
      await finish(0, ' complete');
      await repo.finalStarted.future;
      background.pauses.add(null);
      await pumpMicrotasks();
      repo.releaseFinal.complete();
      await sending;
      await pumpMicrotasks();
      expect(repo.writes.last, isFalse);
      expect((await repo.messagesFor(id)).last.incomplete, isFalse);
      expect(state().messages.last.incomplete, isFalse);
    },
  );

  test('CHAT26 disposal during final save resolves Send safely', () async {
    repo.holdFinal = true;
    final id = chat().currentSessionId;
    final sending = chat().send('save before disposal');
    await ready(0);
    await finish(0, 'answer');
    await repo.finalStarted.future;
    container.dispose();
    repo.releaseFinal.complete();
    await sending;
    expect((await repo.messagesFor(id)).last.message.text, 'answer');
  });

  test('REG113 leaving incognito cancels its invisible stream', () async {
    chat().setIncognito(true);
    final sending = chat().send('private');
    await ready(0);
    chat().newSession();
    expect(llm.cancels.single!.isCancelled, isTrue);
    await llm.scripts.single.close();
    await sending;
    expect(state().messages, isEmpty);
    expect(background.counts.last, 0);
  });

  for (final history in [false, true]) {
    for (final private in [false, true]) {
      test(
        'REG124 turn privacy owns leave (history=$history private=$private)',
        () async {
          await repo.upsertSession(
            const SessionRow(
              id: 'other',
              title: 'Other',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          chat().setIncognito(private);
          final source = chat().currentSessionId;
          final sending = chat().send('prompt');
          await ready(0);
          await llm.scripts[0].emit(const TextDelta('first'));
          chat().setIncognito(!private);
          if (history) {
            await chat().openSession('other');
          } else {
            chat().newSession();
          }
          expect(llm.cancels.single!.isCancelled, private);
          await finish(0, ' end');
          await sending;
          expect(background.counts.last, 0);
          final stored = await repo.messagesFor(source);
          if (private) {
            expect(stored, isEmpty);
          } else {
            expect(stored.last.message.text, 'first end');
            expect(stored.last.incomplete, isFalse);
          }
        },
      );
    }
  }

  test(
    'REG143 failed open resyncs finished reply and preserves options',
    () async {
      final source = chat().currentSessionId;
      final sending = chat().send('prompt');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('partial'));
      repo.openGate = Completer<void>();
      repo.failOpen = true;
      final opening = chat().openSession('broken');
      final failure = expectLater(opening, throwsStateError);
      await repo.openStarted.future;
      chat().setTemperature(0.2);
      chat().setWebEnabled(false);
      await finish(0, ' done');
      await sending;
      repo.openGate!.complete();
      await failure;
      repo.openGate = null;
      repo.failOpen = false;
      expect(chat().currentSessionId, source);
      expect(state().sending, isFalse);
      expect(state().messages.last.streaming, isFalse);
      expect(state().messages.last.text, 'partial done');
      expect(state().temperature, 0.2);
      expect(state().webEnabled, isFalse);
      final next = chat().send('next');
      await ready(1);
      await finish(1, 'next answer');
      await next;
    },
  );

  test(
    'REG103 live reopen keeps global options and validates removed model',
    () async {
      await pumpMicrotasks();
      chat().setWebEnabled(true);
      final id = chat().currentSessionId;
      final sending = chat().send('saved');
      await ready(0);
      chat().newSession();
      chat().setWebEnabled(false);
      chat().setTemperature(0.2);
      chat().setKeepContext(false);
      chat().setIncognito(true);
      await chat().openSession(id);
      expect(state().webEnabled, isFalse);
      expect(state().temperature, 0.2);
      expect(state().keepContext, isFalse);
      expect(state().incognito, isFalse);
      expect(state().modelRef, isNull);
      await finish(0, 'answer');
      await sending;
    },
  );

  test('CHAT26 whitespace assistant never enters the next request', () async {
    final sending = chat().send('first');
    await ready(0);
    await finish(0, '\n\n');
    await sending;
    final next = chat().send('second');
    await ready(1);
    expect(
      llm.requests.last.messages.where((m) => m.role == Role.assistant),
      isEmpty,
    );
    await finish(1, 'answer');
    await next;
  });

  test(
    'REG95 native message phase persists and replays after reload',
    () async {
      const item = <String, dynamic>{
        'type': 'message',
        'id': 'msg_1',
        'role': 'assistant',
        'status': 'completed',
        'phase': 'final_answer',
        'content': [
          {
            'type': 'output_text',
            'text': 'answer',
            'annotations': <Map<String, dynamic>>[],
          },
        ],
      };
      final id = chat().currentSessionId;
      final sending = chat().send('first');
      await ready(0);
      await llm.scripts[0].emit(const OpenAiOutputDone([item]));
      await finish(0, 'answer');
      await sending;
      await chat().openSession(id);
      chat().setModel('p/m');
      final next = chat().send('second');
      await ready(1);
      expect(
        llm.requests.last.messages
            .where((m) => m.role == Role.assistant)
            .single
            .parts
            .whereType<TextPart>()
            .single
            .responsesItem,
        item,
      );
      await finish(1, 'second answer');
      await next;
    },
  );

  test(
    'REG182 a completed tool turn replays both native items after its break',
    () async {
      const preamble = <String, dynamic>{
        'type': 'message',
        'id': 'msg_1',
        'role': 'assistant',
        'status': 'completed',
        'phase': 'commentary',
        'content': [
          {'type': 'output_text', 'text': 'Let me check.'},
        ],
      };
      const answer = <String, dynamic>{
        'type': 'message',
        'id': 'msg_2',
        'role': 'assistant',
        'status': 'completed',
        'phase': 'final_answer',
        'content': [
          {'type': 'output_text', 'text': 'The answer is 42.'},
        ],
      };
      final sending = chat().send('first');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('Let me check.'));
      await llm.scripts[0].emit(const OpenAiOutputDone([preamble]));
      // LlmService's paragraph break after a tool round, not model output.
      await llm.scripts[0].emit(const TextDelta('\n\n'));
      await llm.scripts[0].emit(const TextDelta('The answer is 42.'));
      await llm.scripts[0].emit(const OpenAiOutputDone([answer]));
      await finish(0, '');
      await sending;
      expect(state().messages.last.text, 'Let me check.\n\nThe answer is 42.');
      final next = chat().send('second');
      await ready(1);
      final parts = llm.requests.last.messages
          .singleWhere((m) => m.role == Role.assistant)
          .parts
          .whereType<TextPart>();
      expect(parts.map((p) => p.responsesItem), [preamble, answer]);
      await finish(1, 'second answer');
      await next;
    },
  );

  for (final cutoff in ['stop', 'expiry', 'disconnect']) {
    test(
      'REG126 $cutoff tool-turn tail replays in Continue and follow-up',
      () async {
        const preamble = <String, dynamic>{
          'type': 'message',
          'role': 'assistant',
          'status': 'completed',
          'phase': 'commentary',
          'content': [
            {'type': 'output_text', 'text': 'Let me check.'},
          ],
        };
        final sending = chat().send('first');
        await ready(0);
        await llm.scripts[0].emit(const TextDelta('Let me check.'));
        await llm.scripts[0].emit(const OpenAiOutputDone([preamble]));
        await llm.scripts[0].emit(const TextDelta(' The answer is 42 because'));
        if (cutoff == 'stop') chat().stop();
        if (cutoff == 'expiry') background.expirations.add(null);
        if (cutoff == 'disconnect') {
          await llm.scripts[0].emit(const StreamDone(FinishReason.error));
        }
        await llm.scripts[0].close();
        await sending;
        final id = chat().currentSessionId;
        await chat().openSession(id);
        chat().setModel('p/m');
        final continuing = chat().continueReply(state().messages.last.id);
        await ready(1);
        final assistant = llm.requests.last.messages.singleWhere(
          (m) => m.role == Role.assistant,
        );
        expect(
          assistant.parts.whereType<TextPart>().map((p) => p.text).join(),
          'Let me check. The answer is 42 because',
        );
        expect(
          assistant.parts.whereType<TextPart>().first.responsesItem,
          preamble,
        );
        await finish(1, ' it is the result.');
        await continuing;
        final next = chat().send('second');
        await ready(2);
        expect(
          llm.requests.last.messages
              .singleWhere((m) => m.role == Role.assistant)
              .parts
              .whereType<TextPart>()
              .map((p) => p.text)
              .join(),
          'Let me check. The answer is 42 because it is the result.',
        );
        await finish(2, 'next');
        await next;
      },
    );
  }

  test(
    'backgrounding checkpoints without cancelling; expiry permits continuation',
    () async {
      final id = chat().currentSessionId;
      final sending = chat().send('single prompt');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('first half'));
      background.pauses.add(null);
      await pumpMicrotasks();
      expect(llm.cancels[0]!.isCancelled, isFalse);
      expect(
        (await container.read(sessionRepoProvider).messagesFor(id))
            .last
            .incomplete,
        isTrue,
      );
      background.expirations.add(null);
      await pumpMicrotasks();
      expect(llm.cancels[0]!.isCancelled, isTrue);
      await llm.scripts[0].close();
      await sending;
      final continuing = chat().continueReply(state().messages.last.id);
      await ready(1);
      expect(
        llm.requests[1].messages.where((m) => m.text == 'single prompt'),
        hasLength(1),
      );
      expect(
        llm.requests[1].messages.any(
          (m) => m.role == Role.assistant && m.text == 'first half',
        ),
        isTrue,
      );
      expect(
        llm.requests[1].messages.last.text,
        contains('Continue the interrupted'),
      );
      await finish(1, ' second half');
      await continuing;
      final stored = await container.read(sessionRepoProvider).messagesFor(id);
      expect(stored.map((m) => m.message.text), [
        'single prompt',
        'first half second half',
      ]);
      expect(stored.last.incomplete, isFalse);
    },
  );

  test(
    'deleting background chat cancels it and late events cannot recreate it',
    () async {
      final id = chat().currentSessionId;
      final sending = chat().send('delete me');
      await ready(0);
      await llm.scripts[0].emit(const TextDelta('partial'));
      chat().newSession();
      await container.read(sessionsControllerProvider.future);
      await container.read(sessionsControllerProvider.notifier).delete(id);
      expect(llm.cancels[0]!.isCancelled, isTrue);
      await finish(0, ' late');
      await sending;
      expect(await container.read(sessionRepoProvider).sessionById(id), isNull);
      expect(
        await container.read(sessionRepoProvider).messagesFor(id),
        isEmpty,
      );
    },
  );
  test(
    'desktop lifecycle pause/resume never cancels the network turn',
    () async {
      final sending = chat().send('desktop prompt');
      await ready(0);
      final binding = WidgetsBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(llm.cancels[0]!.isCancelled, isFalse);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await finish(0, 'complete while unfocused');
      await sending;
      expect(state().messages.last.incomplete, isFalse);
    },
  );

  test('Retrying state appears until reply content arrives', () async {
    final sending = chat().send('retry prompt');
    await ready(0);
    await llm.scripts[0].emit(const StreamRetrying(Duration(seconds: 1)));
    expect(state().messages.last.retrying, isTrue);
    expect(state().sending, isTrue);
    await finish(0, 'recovered');
    await sending;
    expect(state().messages.last.retrying, isFalse);
    expect(state().messages.last.incomplete, isFalse);
  });

  test(
    'overflow action creates summary chat with same model, original untouched',
    () async {
      final originalId = chat().currentSessionId;
      final sending = chat().send('facts worth preserving');
      await ready(0);
      await llm.scripts[0].emit(
        const StreamError(
          LlmError(LlmErrorKind.contextLengthExceeded, 'too long'),
        ),
      );
      await llm.scripts[0].emit(const StreamDone(FinishReason.error));
      await llm.scripts[0].close();
      await sending;
      expect(state().messages.last.error, chatContextOverflowMarker);
      final sessions = container.read(sessionRepoProvider);
      final before = await sessions.messagesFor(originalId);
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      expect(llm.requests[1].modelRef, 'p/m');
      expect(
        llm.requests[1].messages.last.text,
        contains('facts worth preserving'),
      );
      await finish(1, 'All essential facts and open questions.');
      await recovery;
      expect(chat().currentSessionId, isNot(originalId));
      expect(state().messages.single.text, contains('All essential facts'));
      final after = await sessions.messagesFor(originalId);
      expect(
        after.map((m) => m.message.text),
        before.map((m) => m.message.text),
      );
      expect(after.map((m) => m.incomplete), before.map((m) => m.incomplete));
      final seeded = await sessions.messagesFor(chat().currentSessionId);
      expect(seeded, hasLength(1));
      expect(seeded.single.message.modelRef, 'p/m');
    },
  );
  for (final partial in [false, true]) {
    test('controller HTTP 429 recovery (partial content: $partial)', () async {
      await pumpMicrotasks();
      container.dispose();
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const entities.Provider(
          id: 'p',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: 'key',
        ),
      );
      await providers.upsertModel(
        const entities.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'Model',
        ),
      );
      FlutterSecureStorage.setMockInitialValues({});
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'secret');
      final adapter = _RetryAdapter(partial: partial);
      final service = LlmService(
        adapters: {ProviderKind.openai: adapter},
        providers: providers,
        keys: keys,
        attachments: AttachmentStore(db),
      );
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(service),
          streamBackgroundCoordinatorProvider.overrideWithValue(background),
        ],
      );
      chat().setModel('p/m');
      var sawRetrying = false;
      final subscription = container.listen(chatControllerProvider, (_, next) {
        sawRetrying |= next.messages.any((m) => m.retrying);
      });
      await chat().send('retry integration prompt');
      expect(adapter.calls, partial ? 1 : 2);
      expect(sawRetrying, !partial);
      expect(state().messages.last.text, partial ? 'partial' : 'full reply');
      expect(state().messages.last.incomplete, partial);
      subscription.close();
    });
  }
  Future<String> overflow({
    List<DocAttachment> docs = const [],
    String text = 'facts to preserve',
  }) async {
    final source = chat().currentSessionId;
    final sending = chat().send(text, docFiles: docs);
    await ready(0);
    await llm.scripts[0].emit(
      const StreamError(
        LlmError(LlmErrorKind.contextLengthExceeded, 'prompt is too long'),
      ),
    );
    await llm.scripts[0].emit(const StreamDone(FinishReason.error));
    await llm.scripts[0].close();
    await sending;
    return source;
  }

  test(
    'REG158 summary reopen restores progress and completion keeps current options',
    () async {
      final source = await overflow();
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      expect(state().summaryBatches, 0);
      chat().newSession();
      await chat().openSession(source);
      expect(state().sending, isTrue);
      expect(state().summaryBatches, 0);
      await finish(1, 'summary');
      await recovery;
      expect(state().sending, isFalse);
    },
  );

  test(
    'REG158 summary new chat preserves options changed during its run',
    () async {
      await overflow();
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      chat().setTemperature(0.2);
      chat().setWebEnabled(false);
      chat().setKeepContext(false);
      await finish(1, 'summary');
      await recovery;
      expect(state().messages.single.text, contains('summary'));
      expect(state().temperature, 0.2);
      expect(state().webEnabled, isFalse);
      expect(state().keepContext, isFalse);
      chat().newSession();
      expect(state().webEnabled, isFalse);
      expect(state().temperature, 0.2);
    },
  );

  test('summary finishing offscreen clears source busy state', () async {
    final source = await overflow();
    final recovery = chat().continueInNewChatWithSummary();
    await ready(1);
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(id: 'other', title: 'Other', createdAt: 1, updatedAt: 1),
    );
    await chat().openSession('other');
    await finish(1, 'finished summary');
    await recovery;
    await chat().openSession(source);
    expect(state().sending, isFalse);
  });

  test('cancelled summary cleanup cannot overwrite a newer send', () async {
    await overflow();
    final recovery = chat().continueInNewChatWithSummary();
    await ready(1);
    chat().stop();
    final sending = chat().send('new prompt');
    await ready(2);
    await llm.scripts[2].emit(const TextDelta('new answer'));
    await finish(1, 'late cancelled summary');
    await recovery;
    final visible = state().messages.map((m) => m.text).toList();
    await finish(2, ' complete');
    await sending;
    expect(visible, contains('new prompt'));
    expect(visible, contains('new answer'));
  });

  Future<DocAttachment> attachment(
    String name,
    String mime,
    String text,
  ) async {
    final root = await Directory.systemTemp.createTemp('chat-summary-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/$name');
    await file.writeAsString(text);
    await db
        .into(db.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: name,
            path: file.path,
            mime: mime,
            bytes: utf8.encode(text).length,
            createdAt: 1,
          ),
        );
    return DocAttachment(name, mime, name);
  }

  test('CHAT26 summary batches short messages with bounded progress', () async {
    final id = chat().currentSessionId;
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(id: id, title: 'many', createdAt: 1, updatedAt: 1),
    );
    for (var i = 0; i < 25; i++) {
      await sessions.insertMessage(
        StoredMessage(
          id: 'short-$i',
          sessionId: id,
          createdAt: i,
          message: Message(role: Role.user, parts: [TextPart('fact $i')]),
        ),
      );
    }
    await chat().openSession(id);
    chat().setModel('p/m');
    final recovery = chat().continueInNewChatWithSummary();
    await ready(0);
    expect(state().summaryBatches, 0);
    expect(llm.requests.single.messages.last.text, contains('fact 24'));
    await finish(0, 'summary');
    await recovery;
    expect(llm.requests, hasLength(1));
    expect(state().summaryBatches, isNull);
  });

  test('CHAT26 summary skips previously rejected attachments', () async {
    final doc = await attachment(
      'rejected.txt',
      'text/plain',
      'must never replay',
    );
    final sending = chat().send('keep prompt', docFiles: [doc]);
    await ready(0);
    await llm.scripts[0].emit(
      const StreamError(
        LlmError(LlmErrorKind.badRequest, 'too large', httpStatus: 413),
      ),
    );
    await llm.scripts[0].emit(const StreamDone(FinishReason.error));
    await llm.scripts[0].close();
    await sending;
    llm.autoSummary = true;
    await chat().continueInNewChatWithSummary();
    final request = llm.requests.last;
    expect(request.messages.last.text, contains('keep prompt'));
    expect(request.messages.last.text, isNot(contains('must never replay')));
    expect(
      request.messages.expand((m) => m.parts).whereType<InlineFilePart>(),
      isEmpty,
    );
  });

  test(
    'CHAT26 failed history open retains visible incognito attachment',
    () async {
      final doc = await attachment('private.txt', 'text/plain', 'private');
      chat().setIncognito(true);
      final id = chat().currentSessionId;
      final sending = chat().send('private prompt', docFiles: [doc]);
      await ready(0);
      await finish(0, 'answer');
      await sending;
      repo.failOpen = true;
      await expectLater(chat().openSession('other'), throwsStateError);
      repo.failOpen = false;
      expect(chat().currentSessionId, id);
      expect(state().messages.first.docFiles.single.fileId, doc.fileId);
      expect(await AttachmentStore(db).metadata(doc.fileId), isNotNull);
      chat().newSession();
      // The release newSession starts is unawaited; its file delete must end
      // before the test's temp folder goes (IMP-09).
      expect(attachments.releases, hasLength(1));
      await Future.wait(attachments.releases);
    },
  );

  test(
    'REG181 turning incognito off keeps the open chat\'s attachments',
    () async {
      final doc = await attachment('private.txt', 'text/plain', 'private');
      final store = AttachmentStore(db);
      chat().setIncognito(true);
      final sending = chat().send('private prompt', docFiles: [doc]);
      await ready(0);
      await finish(0, 'answer');
      await sending;
      chat().setIncognito(false);
      await pumpMicrotasks();
      expect(await store.metadata(doc.fileId), isNotNull);
      final next = chat().send('still about it?');
      await ready(1);
      expect(
        llm.requests.last.messages
            .expand((m) => m.parts)
            .whereType<FilePart>()
            .map((p) => p.fileId),
        [doc.fileId],
      );
      await finish(1, 'yes');
      await next;
      // Leaving the chat ends it, and releases what it sent privately.
      chat().newSession();
      expect(attachments.releases, hasLength(1));
      await Future.wait(attachments.releases);
      expect(await store.metadata(doc.fileId), isNull);
    },
  );

  test(
    'summary divides expanded text attachment content into bounded requests',
    () async {
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const entities.Provider(
          id: 'p',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: 'key',
        ),
      );
      await providers.upsertModel(
        const entities.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'Model',
          caps: ModelCapabilities(contextWindow: 4096),
        ),
      );
      await container.read(providersControllerProvider.future);
      final doc = await attachment(
        'large.txt',
        'text/plain',
        'START ${List.filled(12000, 'fact ').join()} TAIL',
      );
      await overflow(docs: [doc]);
      llm.autoSummary = true;
      await chat().continueInNewChatWithSummary();
      final requests = llm.requests.skip(1).toList();
      expect(requests.length, greaterThan(2));
      expect(
        requests
            .expand((r) => r.messages)
            .expand((m) => m.parts)
            .whereType<FilePart>(),
        isEmpty,
      );
      expect(
        requests.map((r) => r.messages.last.text).join(),
        contains('TAIL'),
      );
      expect(requests.every((r) => r.messages.last.text.length < 4096), isTrue);
    },
  );

  test(
    'oversized non-text document recovery fails explicitly without changing source',
    () async {
      final doc = await attachment(
        'large.pdf',
        'application/pdf',
        List.filled(100000, 'x').join(),
      );
      final source = await overflow(docs: [doc]);
      llm.autoSummary = true;
      await chat().continueInNewChatWithSummary();
      expect(chat().currentSessionId, source);
      expect(llm.requests, hasLength(1));
      expect(state().sending, isFalse);
      expect(
        container.read(notificationServiceProvider).last.message,
        contains('large.pdf'),
      );
      expect(
        container.read(notificationServiceProvider).last.message,
        contains('is too large for this model to summarize'),
      );
    },
  );

  // REG-263.34 B (owner, 2026-11-15): a missing attachment's notice has no
  // short text, so the toast shows the whole message, which names the file and
  // says the chat is unchanged. Both checks: the row gone, and the file gone.
  for (final (what, lose) in [
    (
      'its row',
      (AppDatabase db, String id) async {
        await (db.delete(db.attachments)..where((a) => a.id.equals(id))).go();
      },
    ),
    (
      'its file',
      (AppDatabase db, String id) async {
        final row = await (db.select(
          db.attachments,
        )..where((a) => a.id.equals(id))).getSingle();
        await File(row.path).delete();
      },
    ),
  ]) {
    test('a missing attachment ($what) stops the summary with the whole '
        'message and no short text', () async {
      final doc = await attachment('moving notes.txt', 'text/plain', 'notes');
      final source = await overflow(docs: [doc]);
      await lose(db, doc.fileId);
      llm.autoSummary = true;
      await chat().continueInNewChatWithSummary();
      expect(chat().currentSessionId, source);
      final notice = container.read(notificationServiceProvider).last;
      expect(notice.message, contains('moving notes.txt is no longer'));
      expect(notice.message, contains('The chat itself is unchanged.'));
      expect(notice.summary, isNull);
    });
  }

  test(
    'summary owns background execution and checkpoints outside original history',
    () async {
      final source = await overflow();
      final sessions = container.read(sessionRepoProvider);
      final before = await sessions.messagesFor(source);
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      final count = background.counts.last;
      await llm.scripts[1].emit(const TextDelta('summary fragment'));
      background.pauses.add(null);
      await pumpMicrotasks();
      final saved = await container
          .read(settingsRepoProvider)
          .getString('chat.summaryRecovery.$source');
      background.expirations.add(null);
      await pumpMicrotasks();
      await llm.scripts[1].close();
      await recovery;
      final after = await sessions.messagesFor(source);
      expect(count, 1);
      expect(saved, contains('summary fragment'));
      expect(
        after.map((m) => m.message.text),
        before.map((m) => m.message.text),
      );
      expect(state().sending, isFalse);
    },
  );
  test(
    'Continue preserves old citations and starts after the highest source id',
    () async {
      final sending = chat().send('search prompt');
      await ready(0);
      await llm.scripts[0].emit(
        const ToolRan(
          'web_search',
          query: 'old',
          ok: true,
          engineId: 'test',
          detail: '',
          citations: {
            1: Citation(title: 'Old', url: 'https://old.test'),
            3: Citation(title: 'Third', url: 'https://third.test'),
          },
        ),
      );
      await llm.scripts[0].emit(const TextDelta('old answer [1] [3]'));
      chat().stop();
      await llm.scripts[0].close();
      await sending;
      final continuing = chat().continueReply(state().messages.last.id);
      await ready(1);
      final index = llm.requests[1].initialCitationIndex;
      await llm.scripts[1].emit(
        ToolRan(
          'web_search',
          query: 'new',
          ok: true,
          engineId: 'test',
          detail: '',
          citations: {
            index: const Citation(title: 'New', url: 'https://new.test'),
          },
        ),
      );
      await finish(1, ' new answer [$index]');
      await continuing;
      expect(index, 4);
      expect(state().messages.last.citations[1]!.url, 'https://old.test');
      expect(state().messages.last.citations[3]!.url, 'https://third.test');
      expect(state().messages.last.citations[4]!.url, 'https://new.test');
    },
  );
  test(
    'summary recovery resumes persisted progress after controller restart',
    () async {
      final providers = ProviderRepo(db);
      await providers.upsertProvider(
        const entities.Provider(
          id: 'p',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: 'key',
        ),
      );
      await providers.upsertModel(
        const entities.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'Model',
          caps: ModelCapabilities(contextWindow: 32768),
        ),
      );
      await container.read(providersControllerProvider.future);
      final source = await overflow(
        text: '${List.filled(5000, 'x').join()} END',
      );
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      await finish(1, 'Completed first excerpt summary');
      await ready(2);
      await llm.scripts[2].emit(const TextDelta('partial second summary'));
      background.expirations.add(null);
      await pumpMicrotasks();
      await llm.scripts[2].close();
      await recovery;
      final encoded = await container
          .read(settingsRepoProvider)
          .getString('chat.summaryRecovery.$source');
      final checkpoint = jsonDecode(encoded!) as Map<String, dynamic>;
      expect(checkpoint['nextExcerpt'], 1);
      expect(checkpoint['partial'], 'partial second summary');
      await pumpMicrotasks();
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          streamBackgroundCoordinatorProvider.overrideWithValue(background),
        ],
      );
      await chat().openSession(source);
      final resuming = chat().continueInNewChatWithSummary();
      await ready(3);
      expect(
        llm.requests[3].messages.last.text,
        contains('Completed first excerpt summary'),
      );
      expect(llm.requests[3].messages.last.text, contains('END'));
      await finish(3, 'Final recovered summary');
      await resuming;
      expect(chat().currentSessionId, checkpoint['sessionId']);
      expect(state().messages.single.text, contains('Final recovered summary'));
      expect(
        await container
            .read(settingsRepoProvider)
            .getString('chat.summaryRecovery.$source'),
        isNull,
      );
      expect(
        await container.read(sessionRepoProvider).messagesFor(source),
        hasLength(2),
      );
    },
  );
  test('deleting the source chat erases its recovery checkpoint', () async {
    final source = await overflow();
    final recovery = chat().continueInNewChatWithSummary();
    await ready(1);
    await llm.scripts[1].emit(const TextDelta('private checkpoint'));
    background.expirations.add(null);
    await pumpMicrotasks();
    await llm.scripts[1].close();
    await recovery;
    expect(
      await container
          .read(settingsRepoProvider)
          .getString('chat.summaryRecovery.$source'),
      isNotNull,
    );
    await container.read(sessionsControllerProvider.future);
    await container.read(sessionsControllerProvider.notifier).delete(source);
    expect(
      await container
          .read(settingsRepoProvider)
          .getString('chat.summaryRecovery.$source'),
      isNull,
    );
    expect(
      await container.read(sessionRepoProvider).sessionById(source),
      isNull,
    );
  });

  test(
    'Delete all data clears active recovery and prevents late checkpoint recreation',
    () async {
      final source = await overflow();
      final recovery = chat().continueInNewChatWithSummary();
      await ready(1);
      await llm.scripts[1].emit(const TextDelta('private checkpoint'));
      expect(
        await container
            .read(settingsRepoProvider)
            .getString('chat.summaryRecovery.$source'),
        isNotNull,
      );
      final root = await Directory.systemTemp.createTemp('summary-wipe-');
      addTearDown(() => root.delete(recursive: true));
      final temp = await Directory('${root.path}/temp').create();
      FlutterSecureStorage.setMockInitialValues({});
      final wipe = DataWipe(
        db: db,
        keys: KeyringSecureKeyStore(),
        beforeWipe: chat().retireStreams,
        supportDir: () async => root,
        tempDir: () async => temp,
      );
      expect(await wipe.run(), 0);
      await finish(1, ' late content');
      await recovery;
      await chat().send('must not recreate data');
      expect(llm.requests, hasLength(2));
      expect(
        await container
            .read(settingsRepoProvider)
            .getString('chat.summaryRecovery.$source'),
        isNull,
      );
      expect(await container.read(sessionRepoProvider).allSessions(), isEmpty);
      expect(background.counts.last, 0);
    },
  );
}
