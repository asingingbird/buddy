import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

class _Repo extends SessionRepo {
  _Repo(super.db);
  bool fail = false;

  /// Makes the next deleteSession fail, as a full disk or a locked database
  /// would, its transaction leaving every row in place.
  bool failDelete = false;
  @override
  Future<List<StoredMessage>> messagesFor(String id) async {
    if (fail) throw StateError('secret malformed DB row');
    return super.messagesFor(id);
  }

  @override
  Future<void> deleteSession(String id) async {
    if (failDelete) {
      failDelete = false;
      throw StateError('injected delete failure');
    }
    return super.deleteSession(id);
  }
}

class _Attachments extends AttachmentStore {
  _Attachments(super.db);
  @override
  Future<void> incRef(String id) async {}
  @override
  Future<void> decRef(String id) async {}
}

class _Llm implements LlmService {
  final requests = <ChatTurnRequest>[];
  bool raw = false;
  LlmError? error;
  FinishReason finish = FinishReason.stop;
  String text = '';
  String reasoning = '';
  bool hiddenThinking = false;
  Completer<void>? gate;
  final started = Completer<void>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(request);
    if (gate != null) {
      started.complete();
      await gate!.future;
    }
    if (raw) throw StateError('secret platform exception');
    if (error != null) yield StreamError(error!);
    if (reasoning.isNotEmpty) yield ReasoningDelta(reasoning);
    if (text.isNotEmpty) yield TextDelta(text);
    yield StreamDone(
      error != null ? FinishReason.error : finish,
      thinkingUsedOutputLimit:
          error == null &&
          finish == FinishReason.length &&
          text.trim().isEmpty &&
          (reasoning.isNotEmpty || hiddenThinking),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late _Repo repo;
  late _Llm llm;
  late ProviderContainer container;
  late ChatController chat;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = _Repo(db);
    llm = _Llm();
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'Model',
      ),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionRepoProvider.overrideWithValue(repo),
        attachmentStoreProvider.overrideWithValue(_Attachments(db)),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await container.read(providersControllerProvider.future);
    chat = container.read(chatControllerProvider.notifier);
    await pumpMicrotasks();
    chat.setModel('p/m');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });

  test(
    'failed History read releases Send and keeps the previous session',
    () async {
      final original = chat.currentSessionId;
      repo.fail = true;
      await expectLater(chat.openSession('bad'), throwsStateError);
      repo.fail = false;
      expect(chat.currentSessionId, original);
      await chat.send('still usable');
      expect(llm.requests.single.messages.last.text, 'still usable');
      expect(container.read(chatControllerProvider).sending, isFalse);
    },
  );

  test(
    'new messages after pending deletion survive the old session commit',
    () async {
      await chat.send('old conversation');
      final doomed = chat.currentSessionId;
      chat.newSession();
      await chat.send('new work during Undo window');
      final current = chat.currentSessionId;
      expect(current, isNot(doomed));
      await container.read(sessionsControllerProvider.notifier).delete(doomed);
      expect(await repo.sessionById(doomed), isNull);
      expect(chat.currentSessionId, current);
      expect(
        (await repo.messagesFor(current)).first.message.text,
        'new work during Undo window',
      );
      expect(
        container.read(chatControllerProvider).messages.first.text,
        'new work during Undo window',
      );
    },
  );

  // History lists a chat whose delete failed again and says so, but the
  // chat stayed marked deleted, so nothing said in it afterwards was saved
  // (CHAT-63).
  test(
    'a chat whose delete failed saves what is said in it afterwards',
    () async {
      llm.text = 'first answer';
      await chat.send('first question');
      final id = chat.currentSessionId;
      repo.failDelete = true;
      await expectLater(
        container.read(sessionsControllerProvider.notifier).delete(id),
        throwsStateError,
      );
      expect(await repo.sessionById(id), isNotNull);

      await chat.openSession(id);
      llm.text = 'second answer';
      await chat.send('second question');
      await pumpMicrotasks();

      expect(
        container.read(chatControllerProvider).messages.map((m) => m.text),
        ['first question', 'first answer', 'second question', 'second answer'],
      );
      expect(
        [for (final m in await repo.messagesFor(id)) m.message.text],
        ['first question', 'first answer', 'second question', 'second answer'],
      );
    },
  );

  test(
    'HTTP 413 rejection survives reload and omits only rejected attachments',
    () async {
      llm.error = const LlmError(
        LlmErrorKind.badRequest,
        'Request entity too large',
        httpStatus: 413,
      );
      await chat.send('Describe this', imageFileIds: ['photo']);
      final id = chat.currentSessionId;
      final first = container.read(chatControllerProvider).messages;
      expect(first.last.error, startsWith('chat.attachmentRejected:'));
      await chat.openSession(id);
      expect(
        container.read(chatControllerProvider).messages.last.error,
        startsWith('chat.attachmentRejected:'),
      );
      llm.error = null;
      await chat.send('Now just answer the text');
      final replay = llm.requests.last.messages;
      expect(replay.expand((m) => m.parts).whereType<ImagePart>(), isEmpty);
      expect(replay.map((m) => m.text), contains('Describe this'));
      expect(
        container.read(chatControllerProvider).messages.first.imageFileIds,
        ['photo'],
      );
    },
  );

  Future<void> addModel(String id, ent.ModelCapabilities caps) async {
    await ProviderRepo(db).upsertModel(
      ent.Model(
        id: id,
        providerId: 'p',
        apiName: id,
        displayName: id,
        caps: caps,
      ),
    );
    container.invalidate(providersControllerProvider);
    await container.read(providersControllerProvider.future);
  }

  Iterable<ContentPart> partsOf(ChatTurnRequest request) =>
      request.messages.expand((m) => m.parts);

  // Title requests run without reasoning; replies are the other requests.
  ChatTurnRequest lastTurn() =>
      llm.requests.lastWhere((request) => request.reasoningEnabled);

  test(
    'CHAT29 earlier attachments go only to a model that can read them',
    () async {
      await addModel(
        'all',
        const ent.ModelCapabilities(vision: true, documents: true, video: true),
      );
      await addModel('pdf', const ent.ModelCapabilities(documents: true));
      await addModel('text', const ent.ModelCapabilities());
      chat.setModel('p/all');
      llm.text = 'A cat.';
      await chat.send('', imageFileIds: ['photo']);
      await chat.send(
        'Summarize these',
        docFiles: const [
          DocAttachment('report', 'application/pdf', 'report.pdf'),
          DocAttachment('clip', 'video/mp4', 'clip.mp4'),
        ],
      );
      chat.setModel('p/pdf');
      await chat.send('And the report?');
      expect(partsOf(lastTurn()).whereType<ImagePart>(), isEmpty);
      expect(partsOf(lastTurn()).whereType<FilePart>().map((p) => p.fileId), [
        'report',
      ]);
      chat.setModel('p/text');
      await chat.send('hi');
      final request = lastTurn();
      expect(partsOf(request).whereType<ImagePart>(), isEmpty);
      expect(partsOf(request).whereType<FilePart>(), isEmpty);
      // The photo-only turn keeps its place, so roles still alternate.
      expect(request.messages.map((m) => m.role), [
        for (var turn = 0; turn < 3; turn++) ...[Role.user, Role.assistant],
        Role.user,
      ]);
      expect(request.messages.first.text, isNotEmpty);
      expect(request.messages.last.text, 'hi');
      expect(
        container.read(chatControllerProvider).messages.first.imageFileIds,
        ['photo'],
      );
    },
  );

  test(
    'REG-233.2 earlier text files go to every model as text; PDFs still need '
    'document support',
    () async {
      await addModel('pdf', const ent.ModelCapabilities(documents: true));
      await addModel('text', const ent.ModelCapabilities());
      chat.setModel('p/pdf');
      llm.text = 'Read.';
      await chat.send(
        'Read these',
        docFiles: const [
          DocAttachment('notes', 'text/plain', 'notes.md'),
          DocAttachment('data', 'application/json', 'data.json'),
          DocAttachment('report', 'application/pdf', 'report.pdf'),
        ],
      );
      chat.setModel('p/text');
      await chat.send('And now?');
      expect(partsOf(lastTurn()).whereType<FilePart>().map((p) => p.fileId), [
        'notes',
        'data',
      ]);
    },
  );

  test(
    'CHAT29 a refused request without new files leaves the earlier ones out',
    () async {
      await addModel('vision', const ent.ModelCapabilities(vision: true));
      chat.setModel('p/vision');
      llm.text = 'A cat.';
      await chat.send('What is this?', imageFileIds: ['photo']);
      llm.text = '';
      llm.error = const LlmError(
        LlmErrorKind.badRequest,
        'image input is not supported',
        httpStatus: 400,
      );
      await chat.send('hi');
      expect(partsOf(lastTurn()).whereType<ImagePart>(), hasLength(1));
      expect(
        container.read(chatControllerProvider).messages.last.error,
        startsWith('chat.attachmentRejected:'),
      );
      llm.error = null;
      llm.text = 'Yes.';
      await chat.send('still there?');
      expect(partsOf(lastTurn()).whereType<ImagePart>(), isEmpty);
      expect(lastTurn().messages.map((m) => m.text), contains('What is this?'));
    },
  );

  test(
    'CHAT29 a refused turn with its own files still leaves out only those',
    () async {
      await addModel(
        'vision',
        const ent.ModelCapabilities(vision: true, documents: true),
      );
      chat.setModel('p/vision');
      llm.text = 'Read.';
      await chat.send(
        'Keep this',
        docFiles: const [DocAttachment('kept', 'application/pdf', 'a.pdf')],
      );
      llm.text = '';
      llm.error = const LlmError(
        LlmErrorKind.badRequest,
        'Request entity too large',
        httpStatus: 413,
      );
      await chat.send('And this photo', imageFileIds: ['refused']);
      llm.error = null;
      llm.text = 'Next.';
      await chat.send('next');
      expect(partsOf(lastTurn()).whereType<ImagePart>(), isEmpty);
      expect(partsOf(lastTurn()).whereType<FilePart>().map((p) => p.fileId), [
        'kept',
      ]);
    },
  );

  /// Whether the newest reply is stored and shown as the plain error a
  /// refusal gets, not as one that leaves files out (CHAT-32.1).
  void expectPlainRefusal() {
    final error = container.read(chatControllerProvider).messages.last.error!;
    expect(error, isNot(startsWith('chat.attachmentRejected:')));
    final en = AppLocalizationsEn();
    expect(presentChatError(en, error), isNot(en.chatAttachmentRejected));
  }

  test('REG-233.4 a refused plain turn leaves out only the earlier files its '
      'request carried', () async {
    await addModel('vision', const ent.ModelCapabilities(vision: true));
    await addModel('text', const ent.ModelCapabilities());
    chat.setModel('p/vision');
    llm.text = 'A cat.';
    await chat.send('What is this?', imageFileIds: ['photo']);
    chat.setModel('p/text');
    llm.text = '';
    llm.error = const LlmError(
      LlmErrorKind.badRequest,
      'Request entity too large',
      httpStatus: 413,
    );
    await chat.send('hi');
    expect(partsOf(lastTurn()).whereType<ImagePart>(), isEmpty);
    // It carried no file, so it promises no leave-out (CHAT-32.1).
    expectPlainRefusal();
    // The refused request never carried the photo, so a model that reads
    // photos still gets it.
    chat.setModel('p/vision');
    llm.error = null;
    llm.text = 'Still a cat.';
    await chat.send('And now?');
    expect(partsOf(lastTurn()).whereType<ImagePart>(), hasLength(1));
  });

  test('CHAT-31.3 with Keep context off a refused plain turn '
      'leaves no earlier file out', () async {
    await addModel('vision', const ent.ModelCapabilities(vision: true));
    chat.setModel('p/vision');
    llm.text = 'A cat.';
    await chat.send('What is this?', imageFileIds: ['photo']);
    chat.setKeepContext(false);
    llm.text = '';
    llm.error = const LlmError(
      LlmErrorKind.badRequest,
      'Request entity too large',
      httpStatus: 413,
    );
    await chat.send('hi');
    // Only the newest turn went, so the refusal can't be the photo's.
    expect(lastTurn().messages.map((m) => m.text), ['hi']);
    expectPlainRefusal();
    // Reopened, as the stored reply is all a later turn has to go on.
    await chat.openSession(chat.currentSessionId);
    chat.setKeepContext(true);
    llm.error = null;
    llm.text = 'Still a cat.';
    await chat.send('And now?');
    expect(partsOf(lastTurn()).whereType<ImagePart>(), hasLength(1));
  });

  test('CHAT-32.1 a refusal in a chat without files is the plain '
      'error', () async {
    llm.error = const LlmError(
      LlmErrorKind.badRequest,
      'Request entity too large',
      httpStatus: 413,
    );
    await chat.send('hi');
    expect(partsOf(lastTurn()).whereType<ImagePart>(), isEmpty);
    expectPlainRefusal();
    await chat.openSession(chat.currentSessionId);
    expectPlainRefusal();
  });

  test(
    'CHAT-31.1 Continue with a summary sends earlier photos and PDFs only to '
    'a model that reads them',
    () async {
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'report',
              mime: 'application/pdf',
              bytes: 3,
              path: 'report.pdf',
              createdAt: 0,
            ),
          );
      await addModel(
        'all',
        const ent.ModelCapabilities(vision: true, documents: true),
      );
      await addModel('text', const ent.ModelCapabilities());
      chat.setModel('p/all');
      llm.text = 'A cat.';
      await chat.send('What is this?', imageFileIds: ['photo']);
      llm.text = 'A report.';
      await chat.send(
        'And this?',
        docFiles: const [
          DocAttachment('report', 'application/pdf', 'report.pdf'),
        ],
      );
      chat.setModel('p/text');
      llm.text = 'Summary.';
      await chat.continueInNewChatWithSummary();
      final summary = llm.requests.where(
        (request) => request.messages.first.text.startsWith('Summarize'),
      );
      expect(summary, isNotEmpty);
      final parts = summary.expand(partsOf);
      expect(parts.whereType<ImagePart>(), isEmpty);
      expect(parts.whereType<InlineFilePart>(), isEmpty);
      expect(
        container.read(chatControllerProvider).messages.single.text,
        contains('Summary.'),
      );
    },
  );

  // CHAT-64 A (owner, 2026-11-30): a summary cut at its output limit, stopped
  // by the safety filter or ended early fails as an empty one does: the chat
  // stays as it was, no new chat opens, and the general notice says so.
  for (final end in [
    FinishReason.length,
    FinishReason.contentFilter,
    FinishReason.error,
  ]) {
    test(
      'CHAT-64 a summary that ended ${end.name} opens no new chat',
      () async {
        llm.text = 'Book the ryokan in Arashiyama.';
        await chat.send('Plan a trip to Kyoto in April.');
        final source = chat.currentSessionId;
        final before = [
          for (final m in container.read(chatControllerProvider).messages)
            m.text,
        ];
        final sessions = [for (final s in await repo.allSessions()) s.id];
        llm.text = 'Goals: plan a trip to Kyoto. Decisions: book the ry';
        llm.finish = end;
        await chat.continueInNewChatWithSummary();

        expect(chat.currentSessionId, source);
        final state = container.read(chatControllerProvider);
        expect(state.sending, isFalse);
        expect([for (final m in state.messages) m.text], before);
        expect([for (final s in await repo.allSessions()) s.id], sessions);
        expect(
          container.read(notificationServiceProvider).last.message,
          AppLocalizationsEn().errorGeneral,
        );

        // Tried again and finished whole, it opens the new chat.
        llm.finish = FinishReason.stop;
        llm.text = 'Goals: plan a trip to Kyoto. Decisions: book the ryokan.';
        await chat.continueInNewChatWithSummary();
        expect(chat.currentSessionId, isNot(source));
        expect(
          container.read(chatControllerProvider).messages.single.text,
          endsWith('book the ryokan.'),
        );
      },
    );
  }

  // CHAT-64 A: a reasoning model's thinking shares the output cap, so the
  // summary gets the room Buddy's default cap leaves for it.
  test('CHAT-64 a reasoning model\'s summary gets its thinking room', () async {
    await addModel(
      'thinker',
      const ent.ModelCapabilities(
        contextWindow: 200000,
        acceptsReasoningEffort: true,
        reasoningOutput: true,
      ),
    );
    await addModel('plain', const ent.ModelCapabilities(contextWindow: 200000));
    await addModel(
      'small',
      const ent.ModelCapabilities(contextWindow: 8192, reasoningOutput: true),
    );
    final caps = <String, int?>{};
    for (final model in ['thinker', 'plain', 'small']) {
      chat.setModel('p/$model');
      llm.text = 'Noted.';
      await chat.send('Remember the ryokan.');
      llm.text = 'Summary.';
      await chat.continueInNewChatWithSummary();
      caps[model] = llm.requests
          .lastWhere((r) => r.messages.first.text.startsWith('Summarize'))
          .maxOutputTokens;
      chat.newSession();
    }
    // 1,024 tokens for the summary, and for a reasoning model 4,096 more,
    // within half its context window.
    expect(caps, {'thinker': 1024 + 4096, 'plain': 1024, 'small': 4096});
  });

  test('unexpected platform exception persists a safe reply error', () async {
    llm.raw = true;
    await chat.send('question');
    final id = chat.currentSessionId;
    final error = container.read(chatControllerProvider).messages.last.error;
    expect(error, isNotNull);
    expect(error, isNot(contains('secret')));
    expect(error, startsWith('buddy.error:1:'));
    await chat.openSession(id);
    expect(container.read(chatControllerProvider).messages.last.error, error);
  });

  test(
    'XC19 typed provider failure survives storage and changes display locale',
    () async {
      llm.error = const LlmError(
        LlmErrorKind.authInvalid,
        'raw provider diagnostic',
      );
      await chat.send('question');
      final stored = container
          .read(chatControllerProvider)
          .messages
          .last
          .error!;
      expect(stored, startsWith('buddy.error:1:'));
      await chat.openSession(chat.currentSessionId);
      final reloaded = container
          .read(chatControllerProvider)
          .messages
          .last
          .error!;
      expect(reloaded, stored);
      final en = AppLocalizationsEn();
      final zh = AppLocalizationsZh();
      expect(presentChatError(en, reloaded), en.chatErrorPrefix(en.errorAuth));
      expect(presentChatError(zh, reloaded), zh.chatErrorPrefix(zh.errorAuth));
      expect(
        presentChatError(zh, reloaded),
        isNot(contains('raw provider diagnostic')),
      );
    },
  );

  test('late stream exception after disposal settles Send safely', () async {
    llm.gate = Completer<void>();
    final modelUsageSaved = Completer<void>();
    final usageSubscription = container.listen(providersControllerProvider, (
      _,
      next,
    ) {
      if (next.hasValue && !modelUsageSaved.isCompleted) {
        modelUsageSaved.complete();
      }
    });
    final sending = chat.send('question');
    await llm.started.future;
    // Finish the independent usage write before testing the held LLM failure.
    await modelUsageSaved.future;
    usageSubscription.close();
    container.dispose();
    container = ProviderContainer();
    final settled = expectLater(sending, completes);
    llm.gate!.completeError(StateError('late secret platform exception'));
    await settled;
  });

  for (final reason in [FinishReason.length, FinishReason.contentFilter]) {
    test(
      'empty $reason terminal reply retains explanation after reload',
      () async {
        llm.finish = reason;
        await chat.send('question');
        final id = chat.currentSessionId;
        final error = container
            .read(chatControllerProvider)
            .messages
            .last
            .error;
        expect(error, startsWith('chat.finish:'));
        await chat.openSession(id);
        expect(
          container.read(chatControllerProvider).messages.last.error,
          error,
        );
      },
    );
  }

  for (final visibleAnswer in [false, true]) {
    test(
      'thinking cutoff with visible answer=$visibleAnswer persists its warning',
      () async {
        llm.finish = FinishReason.length;
        llm.reasoning = 'work on the answer';
        llm.text = visibleAnswer ? 'partial answer' : '  \n';
        await chat.send('question');
        final id = chat.currentSessionId;
        final marker = visibleAnswer
            ? 'chat.finish:length'
            : 'chat.finish:thinkingLimit';
        final reply = container.read(chatControllerProvider).messages.last;
        expect(reply.error, marker);
        expect(reply.incomplete, isTrue);
        expect(reply.reasoning, llm.reasoning);
        await chat.openSession(id);
        expect(
          container.read(chatControllerProvider).messages.last.error,
          marker,
        );
        await chat.regenerate(reply.id);
        chat.selectVersion(reply.id, 0);
        expect(
          container.read(chatControllerProvider).messages.last.error,
          marker,
        );
      },
    );
  }

  test(
    'hidden reasoning cutoff warns even without a streamed thinking delta',
    () async {
      await ProviderRepo(db).upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'Model',
          caps: ent.ModelCapabilities(reasoningOutput: true),
        ),
      );
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
      llm.finish = FinishReason.length;
      llm.hiddenThinking = true;
      await chat.send('question');
      expect(
        container.read(chatControllerProvider).messages.last.error,
        'chat.finish:thinkingLimit',
      );
    },
  );

  test(
    'thinking without a length ending does not claim output exhaustion',
    () async {
      llm.reasoning = 'work';
      await chat.send('question');
      expect(
        container.read(chatControllerProvider).messages.last.error,
        isNull,
      );
    },
  );
}
