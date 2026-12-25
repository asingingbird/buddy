import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_controller.dart' show DocAttachment;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Llm implements LlmService {
  int calls = 0;
  final requests = <ChatTurnRequest>[];
  List<LlmStreamEvent>? script;
  bool rejectPayload = false;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    requests.add(req);
    if (script case final events?) {
      yield* Stream.fromIterable(events);
      return;
    }
    if (rejectPayload) {
      yield const StreamError(
        LlmError(
          LlmErrorKind.badRequest,
          'Attachment payload exceeds the safe request limit',
          httpStatus: 413,
        ),
      );
      yield const StreamDone(FinishReason.error);
      return;
    }
    yield const ToolRan(
      'web_search',
      query: 'one',
      ok: true,
      engineId: 'web',
      detail: '',
      citations: {1: Citation(title: 'One', url: 'https://example.com/one')},
    );
    yield const TextDelta('Answer [1] and [2]');
    yield const ToolRan(
      'web_fetch',
      query: 'two',
      ok: true,
      engineId: 'web',
      detail: '',
      citations: {2: Citation(title: 'Two', url: 'https://example.com/two')},
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AcceptAdapter implements APIClient {
  final requests = <LlmRequest>[];
  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;
  @override
  bool preservesTextFileAttachments(String modelApiName) => false;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials credentials, {
    required CancelToken cancelToken,
  }) async* {
    if (!request.reasoningEnabled) return;
    requests.add(request);
    yield const TextDelta('Accepted answer');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('agents-media-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'M',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    c.listen(workshopControllerProvider, (_, _) {});
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    await root.delete(recursive: true);
    PathProviderPlatform.instance = oldPaths;
  });

  for (final item in [
    ('image/png', chatImageBytesLimit + 1, true),
    ('application/pdf', chatDocumentBytesLimit + 1, false),
    ('application/octet-stream', 10, false),
    ('video/mp4', 10, false),
  ]) {
    test('AGT22 rejects ${item.$1} before persisting a turn', () async {
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'bad',
              mime: item.$1,
              bytes: item.$2,
              path: 'unused',
              createdAt: 0,
            ),
          );
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start(preferredModel: 'p/m');
      var accepted = false;
      await ctl.send(
        'request',
        imageFileIds: item.$3 ? ['bad'] : [],
        docFiles: item.$3 ? [] : [DocAttachment('bad', item.$1, 'file')],
        onAccepted: () => accepted = true,
      );
      expect(c.read(workshopControllerProvider).messages, isEmpty);
      expect(c.read(workshopControllerProvider).sending, isFalse);
      expect(accepted, isFalse);
      expect(
        await c.read(sessionRepoProvider).allSessions(kind: null),
        isEmpty,
      );
      expect(
        (await c.read(attachmentStoreProvider).metadata('bad'))!.refCount,
        0,
      );
      expect(llm.calls, 0);
      await ctl.send('valid follow-up');
      expect(c.read(workshopControllerProvider).messages.length, 2);
    });
  }

  test(
    'AGT22 payload refusal is retained and rejected turn media is omitted after reopen',
    () async {
      final store = c.read(attachmentStoreProvider);
      final id = await store.save(
        bytes: Uint8List.fromList([1, 2, 3]),
        mime: 'image/png',
      );
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start(preferredModel: 'p/m');
      llm.rejectPayload = true;
      var accepted = false;
      await ctl.send(
        'attached request',
        imageFileIds: [id],
        onAccepted: () => accepted = true,
      );
      expect(accepted, isTrue);
      final state = c.read(workshopControllerProvider);
      expect(state.messages.last.error, startsWith('chat.attachmentRejected:'));
      expect(state.messages.first.imageFileIds, [id]);
      await ctl.open(state.sessionId!);
      llm.rejectPayload = false;
      await ctl.send('plain follow-up');
      expect(
        llm.requests.last.messages
            .expand((m) => m.parts)
            .whereType<ImagePart>(),
        isEmpty,
      );
      expect(
        c.read(workshopControllerProvider).messages.last.text,
        contains('Answer'),
      );
      expect(c.read(workshopControllerProvider).messages.last.error, isNull);
    },
  );
  test('AGT22 earlier media goes only to a helper that reads it, and a refused '
      'plain turn leaves the earlier files out', () async {
    await c
        .read(providerRepoProvider)
        .upsertModel(
          const ent.Model(
            id: 'vision',
            providerId: 'p',
            apiName: 'vision',
            displayName: 'Vision',
            caps: ent.ModelCapabilities(tools: true, vision: true),
          ),
        );
    c.invalidate(providersControllerProvider);
    await c.read(providersControllerProvider.future);
    final store = c.read(attachmentStoreProvider);
    final photo = await store.save(
      bytes: Uint8List.fromList([1, 2, 3]),
      mime: 'image/jpeg',
    );
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start(preferredModel: 'p/vision');
    await ctl.send('', imageFileIds: [photo]);
    Iterable<ImagePart> images() =>
        llm.requests.last.messages.expand((m) => m.parts).whereType();
    expect(images(), hasLength(1));
    ctl.setModel('p/m');
    await ctl.send('hi');
    expect(images(), isEmpty);
    // The photo-only turn keeps its place, so roles still alternate.
    expect(llm.requests.last.messages.map((m) => m.role), [
      Role.system,
      Role.user,
      Role.assistant,
      Role.user,
    ]);
    expect(llm.requests.last.messages[1].text, isNotEmpty);
    ctl.setModel('p/vision');
    llm.script = const [
      StreamError(
        LlmError(
          LlmErrorKind.badRequest,
          'image input is not supported',
          httpStatus: 400,
        ),
      ),
      StreamDone(FinishReason.error),
    ];
    await ctl.send('again');
    expect(images(), hasLength(1));
    expect(
      c.read(workshopControllerProvider).messages.last.error,
      startsWith('chat.attachmentRejected:'),
    );
    llm.script = null;
    await ctl.send('still there?');
    expect(images(), isEmpty);
    expect(c.read(workshopControllerProvider).messages.last.error, isNull);
  });
  test('REG-233.4 a refused plain turn leaves out only the earlier files its '
      'request carried', () async {
    await c
        .read(providerRepoProvider)
        .upsertModel(
          const ent.Model(
            id: 'vision',
            providerId: 'p',
            apiName: 'vision',
            displayName: 'Vision',
            caps: ent.ModelCapabilities(tools: true, vision: true),
          ),
        );
    c.invalidate(providersControllerProvider);
    await c.read(providersControllerProvider.future);
    final photo = await c
        .read(attachmentStoreProvider)
        .save(bytes: Uint8List.fromList([1, 2, 3]), mime: 'image/jpeg');
    final ctl = c.read(workshopControllerProvider.notifier);
    ctl.start(preferredModel: 'p/vision');
    await ctl.send('', imageFileIds: [photo]);
    Iterable<ImagePart> images() =>
        llm.requests.last.messages.expand((m) => m.parts).whereType();
    expect(images(), hasLength(1));
    ctl.setModel('p/m');
    llm.rejectPayload = true;
    await ctl.send('hi');
    expect(images(), isEmpty);
    expect(
      c.read(workshopControllerProvider).messages.last.error,
      startsWith('chat.attachmentRejected:'),
    );
    // The refused request never carried the photo, so a helper that reads
    // photos still gets it.
    ctl.setModel('p/vision');
    llm.rejectPayload = false;
    await ctl.send('and now?');
    expect(images(), hasLength(1));
  });
  test(
    'AGT22 real service aggregate refusal does not poison later plain requests',
    () async {
      final providers = c.read(providerRepoProvider);
      final store = c.read(attachmentStoreProvider);
      await providers.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'M',
          caps: ent.ModelCapabilities(tools: true, vision: true),
        ),
      );
      c.invalidate(providersControllerProvider);
      await c.read(providersControllerProvider.future);
      FlutterSecureStorage.setMockInitialValues({});
      final keys = KeyringSecureKeyStore();
      await keys.write('k', 'secret');
      final adapter = _AcceptAdapter();
      final service = LlmService(
        adapters: {ProviderKind.openAiCompatible: adapter},
        providers: providers,
        keys: keys,
        attachments: store,
      );
      c.dispose();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(service),
        ],
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      c.listen(workshopControllerProvider, (_, _) {});
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start(preferredModel: 'p/m');
      for (var i = 0; i < 3; i++) {
        final id = await store.save(
          bytes: Uint8List(8 * 1024 * 1024),
          mime: 'image/png',
        );
        await ctl.send('turn $i', imageFileIds: [id]);
      }
      expect(adapter.requests, hasLength(2));
      final failed = c.read(workshopControllerProvider);
      expect(
        failed.messages.last.error,
        startsWith('chat.attachmentRejected:'),
      );
      await ctl.open(failed.sessionId!);
      await ctl.send('plain follow-up');
      expect(adapter.requests, hasLength(3));
      expect(
        c.read(workshopControllerProvider).messages.last.text,
        'Accepted answer',
      );
      expect(c.read(workshopControllerProvider).messages.last.error, isNull);
      expect(
        adapter.requests.last.messages
            .expand((m) => m.parts)
            .whereType<InlineImagePart>(),
        hasLength(2),
      );
    },
  );

  test(
    'AGT22 video-capable helper accepts a video within Chat limits',
    () async {
      await c
          .read(providerRepoProvider)
          .upsertModel(
            const ent.Model(
              id: 'v',
              providerId: 'p',
              apiName: 'video',
              displayName: 'V',
              caps: ent.ModelCapabilities(tools: true, video: true),
            ),
          );
      c.invalidate(providersControllerProvider);
      await c.read(providersControllerProvider.future);
      final store = c.read(attachmentStoreProvider);
      final id = await store.save(
        bytes: Uint8List.fromList([1]),
        mime: 'video/mp4',
      );
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start(preferredModel: 'p/v');
      await ctl.send(
        'request',
        docFiles: [DocAttachment(id, 'video/mp4', 'a.mp4')],
      );
      expect(
        c
            .read(workshopControllerProvider)
            .messages
            .first
            .docFiles
            .single
            .fileId,
        id,
      );
      expect((await store.metadata(id))!.refCount, 1);
    },
  );

  test(
    'AGT22 valid document persists and AGT23 citations survive reopening',
    () async {
      final store = c.read(attachmentStoreProvider);
      final id = await store.save(
        bytes: Uint8List.fromList([65]),
        mime: 'text/plain',
      );
      final ctl = c.read(workshopControllerProvider.notifier);
      ctl.start(preferredModel: 'p/m');
      await ctl.send(
        'request',
        docFiles: [DocAttachment(id, 'text/plain', 'a.txt')],
      );
      final state = c.read(workshopControllerProvider);
      expect(state.messages.last.citations.keys, [1, 2]);
      final stored = await c
          .read(sessionRepoProvider)
          .messagesFor(state.sessionId!);
      expect(stored.last.citations[2]!.url, 'https://example.com/two');
      expect(stored.last.versions!.single.citations.keys, [1, 2]);
      await ctl.open(state.sessionId!);
      expect(
        c.read(workshopControllerProvider).messages.last.citations[1]!.url,
        'https://example.com/one',
      );
    },
  );

  test(
    'AGT22 saved rejected media does not poison a plain follow-up',
    () async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'old',
          title: 'Old',
          defaultModelRef: 'p/m',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
        ),
      );
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'oversized',
              mime: 'image/png',
              bytes: chatImageBytesLimit + 1,
              path: 'unused',
              createdAt: 0,
            ),
          );
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'video',
              mime: 'video/mp4',
              bytes: 1,
              path: 'unused',
              createdAt: 0,
            ),
          );
      await sessions.insertMessage(
        StoredMessage(
          id: 'old-user',
          sessionId: 'old',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: const [
              TextPart('old request'),
              ImagePart('oversized'),
              FilePart('video', 'video/mp4', 'old.mp4'),
            ],
          ),
        ),
      );
      final ctl = c.read(workshopControllerProvider.notifier);
      await ctl.open('old');
      await ctl.send('plain follow-up');
      final request = llm.requests.first;
      expect(
        request.messages.where((m) => m.role == Role.user).map((m) => m.text),
        ['old request', 'plain follow-up'],
      );
      expect(
        request.messages.expand((m) => m.parts).whereType<ImagePart>(),
        isEmpty,
      );
      expect(
        request.messages.expand((m) => m.parts).whereType<FilePart>(),
        isEmpty,
      );
      expect(
        c.read(workshopControllerProvider).messages.last.text,
        contains('Answer'),
      );
      expect(
        (await sessions.messagesFor(
          'old',
        )).first.message.parts.whereType<ImagePart>().single.fileId,
        'oversized',
      );
    },
  );

  test(
    'REG-233.2 the Workshop helper gets an earlier text file without document '
    'support, but not an earlier PDF',
    () async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'old',
          title: 'Old',
          defaultModelRef: 'p/m',
          createdAt: 1,
          updatedAt: 1,
          kind: SessionKind.workshop,
        ),
      );
      for (final (id, mime) in [
        ('notes', 'text/plain'),
        ('report', 'application/pdf'),
      ]) {
        await db
            .into(db.attachments)
            .insert(
              AttachmentsCompanion.insert(
                id: id,
                mime: mime,
                bytes: 1,
                path: 'unused',
                createdAt: 0,
              ),
            );
      }
      await sessions.insertMessage(
        StoredMessage(
          id: 'old-user',
          sessionId: 'old',
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: const [
              TextPart('old request'),
              FilePart('notes', 'text/plain', 'notes.md'),
              FilePart('report', 'application/pdf', 'report.pdf'),
            ],
          ),
        ),
      );
      final ctl = c.read(workshopControllerProvider.notifier);
      await ctl.open('old');
      await ctl.send('plain follow-up');
      expect(
        llm.requests.first.messages
            .expand((m) => m.parts)
            .whereType<FilePart>()
            .map((p) => p.fileId),
        ['notes'],
      );
    },
  );

  // The agent Test half went with agent Test (owner, 2026-11-16, request 31).
  testWidgets('AGT23 Workshop Markdown receives every citation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctl = c.read(workshopControllerProvider.notifier);
    final sessionId = await tester.runAsync(() async {
      ctl.start(preferredModel: 'p/m');
      await ctl.send('request');
      return c.read(workshopControllerProvider).sessionId!;
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(
        l10nProviderHost(c, WorkshopScreen(sessionId: sessionId)),
      );
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<AppMarkdown>(find.byType(AppMarkdown))
          .singleWhere((m) => m.data.contains('Answer'))
          .citations
          .keys,
      [1, 2],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
