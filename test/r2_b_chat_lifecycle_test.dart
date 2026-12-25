import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';
import 't2_chat_controller_test.dart' show TurnLlm, ParkedAttachments;

class _References extends AttachmentStore {
  _References(super.db);
  final counts = <String, int>{};
  @override
  Future<void> incRef(String id) async {
    counts.update(id, (count) => count + 1, ifAbsent: () => 1);
  }

  @override
  Future<void> decRef(String id) async {
    counts.update(id, (count) => count - 1, ifAbsent: () => -1);
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TurnLlm llm;
  late ChatController chat;
  late SessionRepo sessions;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = TurnLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    chat = container.read(chatControllerProvider.notifier);
    sessions = container.read(sessionRepoProvider);
    await pumpMicrotasks();
    chat.setModel('p1/m1');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });

  /// The ids [AttachmentStore.incognitoKey] notes, or null when none.
  Future<List<Object?>?> notes() async {
    final row =
        await (db.select(db.appMeta)
              ..where((m) => m.key.equals(AttachmentStore.incognitoKey)))
            .getSingleOrNull();
    return row == null ? null : jsonDecode(row.value) as List<Object?>;
  }

  Future<void> seed(String id) => sessions.upsertSession(
    SessionRow(id: id, title: id, createdAt: 1, updatedAt: 1),
  );

  test('partial reply is durable before the stream ends', () async {
    final sending = chat.send('question');
    await llm.scripts[0].listened;
    await llm.scripts[0].emit(const TextDelta('partial'));
    await pumpMicrotasks();
    final stored = await sessions.messagesFor(chat.currentSessionId);
    await llm.scripts[0].close();
    await sending;
    expect(stored.map((m) => m.message.text), ['question', 'partial']);
    expect(stored.last.incomplete, isTrue);
  });

  test('rapid reply deltas update state once per frame', () async {
    var updates = 0;
    final subscription = container.listen(chatControllerProvider, (
      previous,
      next,
    ) {
      if (next.messages.lastOrNull?.role == Role.assistant &&
          next.messages.last.text.isNotEmpty) {
        updates++;
      }
    });
    addTearDown(subscription.close);
    final sending = chat.send('question');
    await llm.scripts[0].listened;
    for (var index = 0; index < 12; index++) {
      await llm.scripts[0].emit(const TextDelta('x'));
    }
    expect(updates, lessThan(12));
    await llm.scripts[0].close();
    await sending;
    expect(container.read(chatControllerProvider).messages.last.text, 'x' * 12);
  });

  test(
    'failed reply stores its error and remains incomplete after reload',
    () async {
      final sending = chat.send('question');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('partial'));
      await llm.scripts[0].emit(
        const StreamError(LlmError(LlmErrorKind.badRequest, 'provider failed')),
      );
      await llm.scripts[0].close();
      await sending;
      await chat.openSession(chat.currentSessionId);
      final reply = container.read(chatControllerProvider).messages.last;
      expect(reply.incomplete, isTrue);
      // Stored typed causes render in the current locale (XC19).
      expect(
        presentStoredError(
          AppLocalizationsEn(),
          reply.error!,
          context: ErrorContext.chat,
        ),
        _badRequestMessage,
      );
    },
  );

  test(
    'History navigation saves the complete reply to its original session',
    () async {
      await seed('other');
      final original = chat.currentSessionId;
      final sending = chat.send('question');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('partial'));
      final opening = chat.openSession('other');
      await llm.scripts[0].emit(const TextDelta(' complete'));
      await llm.scripts[0].emit(const StreamDone(FinishReason.stop));
      await llm.scripts[0].close();
      await sending;
      await opening;
      final stored = await sessions.messagesFor(original);
      expect(stored.last.message.text, 'partial complete');
      expect(stored.last.incomplete, isFalse);
      expect(await sessions.messagesFor('other'), isEmpty);
    },
  );

  test('stopped reply survives a newer Send in the same session', () async {
    final sending = chat.send('question');
    await llm.scripts[0].listened;
    await llm.scripts[0].emit(const TextDelta('partial'));
    chat.stop();
    final fresh = chat.send('next');
    await llm.scripts[1].listened;
    await llm.scripts[0].close();
    await sending;
    await llm.scripts[1].emit(const TextDelta('new reply'));
    await llm.scripts[1].close();
    await fresh;
    final stored = await sessions.messagesFor(chat.currentSessionId);
    expect(stored.map((m) => m.message.text), [
      'question',
      'partial',
      'next',
      'new reply',
    ]);
    expect(stored[1].incomplete, isTrue);
  });

  test(
    'retry after an empty failure retains the original reply position',
    () async {
      final sending = chat.send('question');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(
        const StreamError(LlmError(LlmErrorKind.badRequest, 'failed')),
      );
      await llm.scripts[0].close();
      await sending;
      final replyId = container.read(chatControllerProvider).messages.last.id;
      await sessions.insertMessage(
        StoredMessage(
          id: 'later',
          sessionId: chat.currentSessionId,
          createdAt: DateTime.now().millisecondsSinceEpoch + 1,
          message: const Message(role: Role.user, parts: [TextPart('later')]),
        ),
      );
      final retry = chat.regenerate(replyId);
      await llm.scripts[1].listened;
      await llm.scripts[1].emit(const TextDelta('recovered'));
      await llm.scripts[1].close();
      await retry;
      expect(
        (await sessions.messagesFor(chat.currentSessionId)).map((m) => m.id),
        [
          container.read(chatControllerProvider).messages.first.id,
          replyId,
          'later',
        ],
      );
    },
  );

  test(
    'Retry during a History load cannot invalidate the selected session',
    () async {
      await seed('other');
      final sending = chat.send('question');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('answer'));
      await llm.scripts[0].close();
      await sending;
      final opening = chat.openSession('other');
      final retry = chat.regenerate();
      await pumpMicrotasks();
      if (llm.cancels.length > 1) await llm.scripts[1].close();
      await retry;
      await opening;
      expect(chat.currentSessionId, 'other');
      expect(container.read(chatControllerProvider).messages, isEmpty);
    },
  );

  test(
    'Stop during attachment registration keeps the submitted prompt',
    () async {
      final store = ParkedAttachments(db);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          attachmentStoreProvider.overrideWithValue(store),
        ],
      );
      chat = container.read(chatControllerProvider.notifier);
      await pumpMicrotasks();
      chat.setModel('p1/m1');
      final sending = chat.send('with photo', imageFileIds: ['photo']);
      await store.gate.pending;
      chat.stop();
      store.gate.complete(null);
      await sending;
      final messages = container.read(chatControllerProvider).messages;
      expect(messages.single.text, 'with photo');
      expect(messages.single.imageFileIds, ['photo']);
      expect(llm.cancels, isEmpty);
    },
  );

  test(
    'restored non-chat model falls back to the current chat model',
    () async {
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'chat',
          displayName: 'Chat',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'image',
          providerId: 'p1',
          apiName: 'image',
          displayName: 'Image',
          kind: ModelKind.image,
        ),
      );
      await container.read(providersControllerProvider.future);
      await sessions.upsertSession(
        const SessionRow(
          id: 'other',
          title: 'other',
          createdAt: 1,
          updatedAt: 1,
          defaultModelRef: 'p1/image',
        ),
      );
      await chat.openSession('other');
      expect(container.read(chatControllerProvider).modelRef, 'p1/m1');
    },
  );

  for (final ending in ['new', 'open', 'off then new', 'dispose']) {
    test('incognito references are released on $ending', () async {
      final store = _References(db);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          attachmentStoreProvider.overrideWithValue(store),
        ],
      );
      chat = container.read(chatControllerProvider.notifier);
      await pumpMicrotasks();
      chat.setModel('p1/m1');
      chat.setIncognito(true);
      final sending = chat.send(
        'private',
        imageFileIds: ['image'],
        docFiles: [const DocAttachment('doc', 'text/plain', 'doc')],
      );
      await llm.scripts[0].listened;
      await llm.scripts[0].close();
      await sending;
      expect(store.counts, {'image': 1, 'doc': 1});
      // Noted, so a quit before the chat ends leaves them to the next
      // launch to delete (REG-306).
      expect(await notes(), ['doc', 'image']);
      switch (ending) {
        case 'new':
          chat.newSession();
        case 'open':
          await chat.openSession('other');
        case 'off then new':
          // Turning the switch off keeps the open chat (REG-181); leaving it
          // afterwards still releases what it sent privately.
          chat.setIncognito(false);
          await pumpMicrotasks();
          expect(store.counts, {'image': 1, 'doc': 1});
          chat.newSession();
        case 'dispose':
          container.dispose();
          container = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
      }
      await pumpMicrotasks();
      expect(store.counts, {'image': 0, 'doc': 0});
      expect(await notes(), isNull);
    });
  }

  test('a saved chat\'s pictures are not noted as Incognito', () async {
    final sending = chat.send('saved', imageFileIds: ['image']);
    await llm.scripts[0].listened;
    await llm.scripts[0].close();
    await sending;
    expect(await notes(), isNull);
  });

  test('deletion racing an assistant insert leaves no orphan', () async {
    await seed('race');
    final deletion = sessions.deleteSession('race');
    final insertion = sessions.insertAssistantMessage(
      const StoredMessage(
        id: 'reply',
        sessionId: 'race',
        createdAt: 2,
        message: Message(role: Role.assistant, parts: [TextPart('late')]),
      ),
    );
    await Future.wait([deletion, insertion]);
    expect(await sessions.messagesFor('race'), isEmpty);
  });

  test(
    'a stopped reply does not finish a later turn in the same chat',
    () async {
      final first = chat.send('first');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('partial'));
      chat.stop();
      final second = chat.send('second');
      await llm.scripts[1].listened;
      await llm.scripts[0].close();
      await first;
      expect(container.read(chatControllerProvider).sending, isTrue);
      expect(
        container.read(chatControllerProvider).messages.last.streaming,
        isTrue,
      );
      await llm.scripts[1].close();
      await second;
    },
  );

  test(
    'reopening a stopped reply keeps its failure instead of hiding it',
    () async {
      final first = chat.send('question');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('partial'));
      chat.stop();
      await llm.scripts[0].close();
      await first;
      await chat.openSession(chat.currentSessionId);
      expect(
        container.read(chatControllerProvider).messages.last.incomplete,
        isTrue,
      );
    },
  );

  test('retry after Stop before text keeps the original row order', () async {
    final sending = chat.send('question');
    await llm.scripts[0].listened;
    chat.stop();
    await llm.scripts[0].close();
    await sending;
    final replyId = container.read(chatControllerProvider).messages.last.id;
    final stored = await sessions.messagesFor(chat.currentSessionId);
    expect(stored.last.id, replyId);
    expect(stored.last.incomplete, isTrue);
    await sessions.insertMessage(
      StoredMessage(
        id: 'later',
        sessionId: chat.currentSessionId,
        createdAt: DateTime.now().millisecondsSinceEpoch + 1,
        message: const Message(role: Role.user, parts: [TextPart('later')]),
      ),
    );
    final retry = chat.regenerate(replyId);
    await llm.scripts[1].listened;
    await llm.scripts[1].emit(const TextDelta('response'));
    await llm.scripts[1].close();
    await retry;
    expect(
      (await sessions.messagesFor(chat.currentSessionId)).map((m) => m.id),
      [stored.first.id, replyId, 'later'],
    );
  });

  test('empty failed reply remains visible after session reload', () async {
    final sending = chat.send('question');
    await llm.scripts[0].listened;
    await llm.scripts[0].emit(
      const StreamError(LlmError(LlmErrorKind.badRequest, 'provider failed')),
    );
    await llm.scripts[0].close();
    await sending;
    await chat.openSession(chat.currentSessionId);
    final reply = container.read(chatControllerProvider).messages.last;
    expect(reply.text, isEmpty);
    expect(
      presentStoredError(
        AppLocalizationsEn(),
        reply.error!,
        context: ErrorContext.chat,
      ),
      _badRequestMessage,
    );
    expect(reply.incomplete, isTrue);
  });
}

const _badRequestMessage =
    'The provider could not accept this request. Check the model and its '
    'settings.';
