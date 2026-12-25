import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as entities;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

class _ChatLlm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  FinishReason reason = FinishReason.stop;
  String answer = '';
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (answer.isNotEmpty) yield TextDelta(answer);
    yield StreamDone(reason);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late _ChatLlm llm;
  late ChatController chat;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _ChatLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    chat = container.read(chatControllerProvider.notifier);
    await pumpMicrotasks();
    chat.setModel('p/m');
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
  });
  test('empty assistant replies are omitted from later turn history', () async {
    await chat.send('first');
    await chat.send('second');
    expect(llm.requests.last.messages.map((m) => m.role), [
      Role.user,
      Role.user,
    ]);
  });
  test('length reason survives saving and reopening a reply', () async {
    llm.reason = FinishReason.length;
    await chat.send('first');
    await chat.openSession(chat.currentSessionId);
    expect(
      container.read(chatControllerProvider).messages.last.error,
      'chat.finish:length',
    );
  });
  test('opening saved History turns incognito off', () async {
    final repo = container.read(sessionRepoProvider);
    await repo.upsertSession(
      const SessionRow(id: 'saved', title: '', createdAt: 1, updatedAt: 1),
    );
    chat.setIncognito(true);
    await chat.openSession('saved');
    expect(container.read(chatControllerProvider).incognito, isFalse);
  });
  test('fallback title preserves complete emoji graphemes', () async {
    final text = '${'a' * 39}👨‍👩‍👧‍👦tail';
    await chat.send(text);
    final session = await container
        .read(sessionRepoProvider)
        .sessionById(chat.currentSessionId);
    expect(session!.title, '${'a' * 39}👨‍👩‍👧‍👦…');
  });
  test('photo-only chat is titled with its own model', () async {
    llm.answer = 'Cat photo';
    await chat.send('', imageFileIds: ['photo']);
    await pumpMicrotasks();
    expect(llm.requests, hasLength(2));
    expect(llm.requests.last.modelRef, 'p/m');
    expect(llm.requests.last.reasoningEnabled, isFalse);
    expect(llm.requests.last.messages[1].text, '[Photo]');
    final session = await container
        .read(sessionRepoProvider)
        .sessionById(chat.currentSessionId);
    expect(session!.title, 'Cat photo');
  });
  test('chat automatic titles use the dedicated Title model', () async {
    final providers = container.read(providerRepoProvider);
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
        id: 'title',
        providerId: 'p',
        apiName: 'title-model',
        displayName: 'Title',
      ),
    );
    await container.read(titleModelRefProvider.notifier).set('p/title');
    llm.answer = 'Cat photo';
    await chat.send('Tell me about cats');
    await pumpMicrotasks();
    expect(llm.requests.first.modelRef, 'p/m');
    expect(llm.requests.last.modelRef, 'p/title');
  });
  test(
    'missing dedicated Title model falls back to current Chat model',
    () async {
      await container.read(titleModelRefProvider.notifier).set('p/missing');
      llm.answer = 'A title';
      await chat.send('Tell me about cats');
      await pumpMicrotasks();
      expect(llm.requests.last.modelRef, 'p/m');
    },
  );
  test('safety finish survives saving and reopening', () async {
    llm.reason = FinishReason.contentFilter;
    await chat.send('first');
    await chat.openSession(chat.currentSessionId);
    expect(
      container.read(chatControllerProvider).messages.last.error,
      'chat.finish:contentFilter',
    );
  });
  test(
    'title helper uses given model with reasoning disabled and a short cap',
    () async {
      await generateSessionTitle(
        llm: llm,
        modelRef: 'session/model',
        userText: '[Photo]',
        assistantText: 'a cat',
      );
      expect(llm.requests.single.modelRef, 'session/model');
      expect(llm.requests.single.reasoningEnabled, isFalse);
      expect(llm.requests.single.maxOutputTokens, 128);
    },
  );
}
