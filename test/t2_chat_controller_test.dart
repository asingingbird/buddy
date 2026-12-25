import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

class TurnLlm implements LlmService {
  final scripts = [
    ScriptedStream<LlmStreamEvent>(),
    ScriptedStream<LlmStreamEvent>(),
  ];
  final cancels = <LlmCancelToken?>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final script = scripts[cancels.length];
    cancels.add(cancel);
    return script.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ParkedAttachments extends AttachmentStore {
  ParkedAttachments(super.db);
  final gate = Gate<void>();
  @override
  Future<void> incRef(String id) => gate.future;
  @override
  Future<void> decRef(String id) async {}
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TurnLlm llm;
  late ChatController ctl;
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
    ctl = container.read(chatControllerProvider.notifier);
    sessions = container.read(sessionRepoProvider);
    await pumpMicrotasks();
    ctl.setModel('p1/m1');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });

  Future<void> seed() async {
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model',
        displayName: 'Model',
      ),
    );
    container.invalidate(providersControllerProvider);
    await sessions.upsertSession(
      const SessionRow(id: 's', title: 'q', createdAt: 1, updatedAt: 1),
    );
    for (final (id, role, time) in [
      ('u1', Role.user, 1),
      ('a1', Role.assistant, 2),
      ('u2', Role.user, 3),
      ('a2', Role.assistant, 4),
    ]) {
      await sessions.insertMessage(
        StoredMessage(
          id: id,
          sessionId: 's',
          createdAt: time,
          message: Message(
            role: role,
            parts: [TextPart(id)],
            modelRef: 'p1/m1',
          ),
        ),
      );
    }
    await ctl.openSession('s');
  }

  test(
    'retry keeps an earlier reply in its original order after reload',
    () async {
      await seed();
      final retry = ctl.regenerate('a1');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('new reply'));
      await llm.scripts[0].close();
      await retry;
      await ctl.openSession('s');
      expect(container.read(chatControllerProvider).messages.map((m) => m.id), [
        'u1',
        'a1',
        'u2',
        'a2',
      ]);
      expect((await sessions.messagesFor('s'))[1].createdAt, 2);
    },
  );

  for (final retry in [true, false]) {
    test(
      'old stopped turn cannot finalize a newer ${retry ? 'retry' : 'send'}',
      () async {
        await seed();
        final old = ctl.regenerate('a1');
        await llm.scripts[0].listened;
        await llm.scripts[0].emit(const TextDelta('old partial'));
        ctl.stop();
        final fresh = retry ? ctl.regenerate('a1') : ctl.send('fresh question');
        await llm.scripts[1].listened;
        await llm.scripts[0].emit(
          const ToolRan(
            'web_search',
            query: 'late search',
            ok: true,
            engineId: 'test',
            detail: '',
          ),
        );
        await llm.scripts[0].emit(const TextDelta(' stale'));
        await llm.scripts[0].close();
        await old;
        final state = container.read(chatControllerProvider);
        expect(state.sending, isTrue);
        expect(
          state.messages.where((m) => m.id == 'a1').single.searches,
          isEmpty,
        );
        expect(
          state.messages.where((m) => m.id == 'a1').single.text,
          isNot(contains('stale')),
        );
        ctl.stop();
        expect(llm.cancels[1]?.isCancelled, isTrue);
        await llm.scripts[1].close();
        await fresh;
      },
    );
  }

  test(
    'cancelled provider event leaves a stopped reply without an error',
    () async {
      await seed();
      final retry = ctl.regenerate('a1');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(
        const StreamError(
          LlmError(LlmErrorKind.cancelled, 'cancelled by user'),
        ),
      );
      await llm.scripts[0].close();
      await retry;
      final reply = container.read(chatControllerProvider).messages[1];
      expect(reply.error, isNull);
      expect(reply.incomplete, isTrue);
      expect(reply.streaming, isFalse);
    },
  );

  test(
    'late assistant completion cannot write into a deleted session',
    () async {
      await seed();
      final retry = ctl.regenerate('a1');
      await llm.scripts[0].listened;
      await llm.scripts[0].emit(const TextDelta('partial'));
      await sessions.deleteSession('s');
      await llm.scripts[0].close();
      await retry;
      expect(await sessions.messagesFor('s'), isEmpty);
    },
  );

  test(
    'Stop before attachment preparation finishes prevents the request',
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
      ctl = container.read(chatControllerProvider.notifier);
      await pumpMicrotasks();
      ctl.setModel('p1/m1');
      final sending = ctl.send('with image', imageFileIds: ['image']);
      await store.gate.pending;
      ctl.stop();
      store.gate.complete(null);
      await pumpMicrotasks();
      // Drain a buggy request rather than leaving the test hung on the stream.
      if (llm.cancels.isNotEmpty) await llm.scripts[0].close();
      await sending;
      expect(llm.cancels, isEmpty);
    },
  );

  test(
    'Stop immediately before user persistence prevents the request',
    () async {
      final sending = ctl.send('question');
      ctl.stop();
      await pumpMicrotasks();
      if (llm.cancels.isNotEmpty) await llm.scripts[0].close();
      await sending;
      expect(llm.cancels, isEmpty);
      expect(container.read(chatControllerProvider).sending, isFalse);
    },
  );

  test('cancelled turn suppresses late tool results without a retry', () async {
    await seed();
    final retry = ctl.regenerate('a1');
    await llm.scripts[0].listened;
    ctl.stop();
    await llm.scripts[0].emit(
      const ToolRan(
        'web_search',
        query: 'late',
        ok: true,
        engineId: 'test',
        detail: '',
      ),
    );
    await llm.scripts[0].close();
    await retry;
    final reply = container.read(chatControllerProvider).messages[1];
    expect(reply.searches, isEmpty);
    expect(reply.incomplete, isTrue);
    expect(reply.error, isNull);
  });

  for (final action in ['select', 'sync', 'reset']) {
    test('$action ignores an agent pin that no longer resolves', () async {
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'test',
          displayName: 'Test',
          caps: ent.ModelCapabilities(),
        ),
      );
      await container.read(providersControllerProvider.future);
      await container
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'agent',
              name: 'Agent',
              surface: AgentSurface.chat,
              modelRef: 'p1/deleted',
            ),
          );
      ctl.setAgent('agent');
      if (action != 'select') {
        ctl.setModel('p1/m1');
        if (action == 'sync') ctl.syncAgent();
        if (action == 'reset') ctl.resetToAgent();
      }
      expect(container.read(chatControllerProvider).modelRef, 'p1/m1');
      expect(
        container.read(chatControllerProvider).agentApplied,
        isNot(contains(AgentOption.model)),
      );
      expect(ctl.agentOverridden, isFalse);
      expect(ctl.activeAgent?.modelRef, 'p1/deleted');
    });
  }
}
