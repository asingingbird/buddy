import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late ProviderRepo providerRepo;
  late SessionRepo sessionRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    providerRepo = ProviderRepo(db);
    sessionRepo = SessionRepo(db);
  });
  tearDown(() => db.close());

  test('provider + model round-trip with caps and tags', () async {
    await providerRepo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'My OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'p1.key',
      ),
    );
    await providerRepo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4o',
        displayName: 'GPT-4o',
        caps: ModelCapabilities(
          vision: true,
          tools: true,
          contextWindow: 128000,
        ),
        tagIds: ['daily', 'vision'],
      ),
    );

    final providers = await providerRepo.allProviders();
    expect(providers.single.kind, ProviderKind.openai);

    final models = await providerRepo.modelsFor('p1');
    expect(models.single.caps.vision, isTrue);
    expect(models.single.tagIds, ['daily', 'vision']);
  });

  test(
    'updateModelPreservingLearned(clearLearnedOverrides: true) wipes learned '
    'data and advances the generation, atomically, in one call',
    () async {
      await providerRepo.upsertProvider(
        const Provider(
          id: 'learned-provider',
          name: 'Learned',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.invalid',
          keyRef: 'learned.key',
        ),
      );
      const model = Model(
        id: 'learned-model',
        providerId: 'learned-provider',
        apiName: 'model',
        displayName: 'Model',
        caps: ModelCapabilities(
          learnedRejectedParameters: {'temperature': null},
          learnedUnsupportedReasoningLevels: ['minimal'],
          learnedOverrideGeneration: 4,
        ),
      );
      await providerRepo.upsertModel(model);

      // The passed-in caps do NOT themselves ask for a clear (no
      // clearLearnedRejectedParameters flag) — only the explicit named
      // parameter does. This is the atomicity contract: a caller states
      // intent once, in the same call that performs the save.
      await providerRepo.updateModelPreservingLearned(
        Model(
          id: model.id,
          providerId: model.providerId,
          apiName: model.apiName,
          displayName: model.displayName,
          caps: model.caps,
        ),
        clearLearnedOverrides: true,
      );

      final saved = (await providerRepo.modelsFor(model.providerId)).single;
      expect(saved.caps.learnedRejectedParameters, isEmpty);
      expect(saved.caps.learnedUnsupportedReasoningLevels, isEmpty);
      expect(saved.caps.learnedOverrideGeneration, 5);
    },
  );

  test(
    'updateModelPreservingLearned WITHOUT clearLearnedOverrides preserves '
    'the latest learned data even though the passed caps look empty',
    () async {
      await providerRepo.upsertProvider(
        const Provider(
          id: 'preserve-provider',
          name: 'Preserve',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.invalid',
          keyRef: 'preserve.key',
        ),
      );
      const model = Model(
        id: 'preserve-model',
        providerId: 'preserve-provider',
        apiName: 'model',
        displayName: 'Model',
        caps: ModelCapabilities(
          learnedRejectedParameters: {'temperature': null},
          learnedUnsupportedReasoningLevels: ['minimal'],
          learnedOverrideGeneration: 4,
        ),
      );
      await providerRepo.upsertModel(model);

      // A save that carries no learned data in its own snapshot (e.g. the
      // in-memory Model captured before a background learn landed) must NOT
      // be treated as an implicit clear — this is the Cancel-does-nothing
      // guarantee: without the explicit flag, nothing about the stored
      // learned data changes.
      await providerRepo.updateModelPreservingLearned(
        Model(
          id: model.id,
          providerId: model.providerId,
          apiName: model.apiName,
          displayName: 'Model Renamed',
          caps: const ModelCapabilities(),
        ),
      );

      final saved = (await providerRepo.modelsFor(model.providerId)).single;
      expect(saved.displayName, 'Model Renamed');
      expect(saved.caps.learnedRejectedParameters, {'temperature': null});
      expect(saved.caps.learnedUnsupportedReasoningLevels, ['minimal']);
      expect(saved.caps.learnedOverrideGeneration, 4);
    },
  );

  test('session + message round-trip preserves parts and role', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await sessionRepo.upsertSession(
      SessionRow(id: 's1', title: 'Hi', createdAt: now, updatedAt: now),
    );
    await sessionRepo.insertMessage(
      StoredMessage(
        id: 'msg1',
        sessionId: 's1',
        createdAt: now,
        message: const Message(
          role: Role.user,
          parts: [
            TextPart('hello'),
            ToolCallPart('c1', 'search', {'q': 'x'}),
          ],
          modelRef: 'p1/m1',
        ),
      ),
    );

    final msgs = await sessionRepo.messagesFor('s1');
    expect(msgs.single.message.role, Role.user);
    expect(msgs.single.message.text, 'hello');
    expect(
      msgs.single.message.parts.whereType<ToolCallPart>().single.name,
      'search',
    );
    expect(msgs.single.message.modelRef, 'p1/m1');
  });

  test('a generated title replaces only the provisional one', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await sessionRepo.upsertSession(
      SessionRow(id: 's1', title: 'hello th…', createdAt: now, updatedAt: now),
    );
    expect(
      await sessionRepo.replaceTitle('s1', from: 'hello th…', to: 'Greetings'),
      isTrue,
    );
    // The user renames it while a second titling pass is out.
    await sessionRepo.updateTitle('s1', 'My chat');
    expect(
      await sessionRepo.replaceTitle('s1', from: 'Greetings', to: 'Later'),
      isFalse,
    );
    expect((await sessionRepo.sessionById('s1'))!.title, 'My chat');
  });

  test('searchSessions finds sessions by message body via FTS5', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await sessionRepo.upsertSession(
      SessionRow(id: 's1', title: 'Trip', createdAt: now, updatedAt: now),
    );
    await sessionRepo.upsertSession(
      SessionRow(id: 's2', title: 'Code', createdAt: now, updatedAt: now + 1),
    );
    await sessionRepo.insertMessage(
      StoredMessage(
        id: 'm1',
        sessionId: 's1',
        createdAt: now,
        message: const Message(
          role: Role.user,
          parts: [TextPart('plan a trip to Tokyo')],
        ),
      ),
    );
    await sessionRepo.insertMessage(
      StoredMessage(
        id: 'm2',
        sessionId: 's2',
        createdAt: now,
        message: const Message(
          role: Role.user,
          parts: [TextPart('refactor this Dart code')],
        ),
      ),
    );

    final tokyo = await sessionRepo.searchSessions('Tokyo');
    expect(tokyo.map((s) => s.id), ['s1']);

    final dart = await sessionRepo.searchSessions('Dart');
    expect(dart.map((s) => s.id), ['s2']);

    final byTitle = await sessionRepo.searchSessions('Code');
    expect(byTitle.map((s) => s.id), contains('s2'));
  });
}
