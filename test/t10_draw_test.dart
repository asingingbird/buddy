import 'dart:async';

import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fault_injection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _GatedStore store;
  late _Images images;
  late ProviderContainer container;
  late Directory root;
  final bytes = Uint8List.fromList([1, 2, 3]);

  setUp(() {
    root = Directory.systemTemp.createTempSync('t10_draw');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = _GatedStore(db);
    images = _Images(db, store);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        imageServiceProvider.overrideWithValue(images),
        providersControllerProvider.overrideWith(_Models.new),
      ],
    );
  });
  tearDown(() async {
    await pumpMicrotasks();
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  DrawController controller() =>
      container.read(drawControllerProvider.notifier);
  DrawAttempt card() => container.read(drawControllerProvider).attempts.single;
  Future<void> seed({String id = '100', String? parent, int time = 100}) async {
    final fileId = await store.save(bytes: bytes, mime: 'image/jpeg');
    await store.incRef(fileId);
    await DrawingsRepo(db).insert(
      Drawing(
        id: '$id.0',
        sessionId: 'saved',
        prompt: 'original',
        modelRef: 'p/m',
        attachmentId: fileId,
        createdAt: time,
        parentId: parent,
        request: {
          'quality': 'high',
          'aspectRatio': '16:9',
          'imageSize': '4K',
          'size': '1536x1024',
          'n': 4,
        },
      ),
    );
  }

  test(
    'unrelated zero-ref images survive when a Draw session is deleted',
    () async {
      await seed();
      final pendingChat = await store.save(bytes: bytes, mime: 'image/png');
      final translateHistory = await store.save(
        bytes: bytes,
        mime: 'image/jpeg',
      );

      await container.read(drawHistoryProvider.notifier).deleteSession('saved');

      expect(await store.bytesOf(pendingChat), bytes);
      expect(await store.bytesOf(translateHistory), bytes);
    },
  );

  test(
    'request fields and candidate MIME survive when a session reloads',
    () async {
      await seed();

      await controller().openSession('saved');

      final req = card().request;
      expect(req.quality, ImageQuality.high);
      expect(req.modelRef, 'p/m');
      expect(req.prompt, 'original');
      expect(req.aspectRatio, '16:9');
      expect(req.imageSize, '4K');
      expect(req.size, '1536x1024');
      expect(req.n, 4);
      expect(card().candidates.single.mime, 'image/jpeg');
    },
  );

  test(
    'generated request round trips all persisted settings and references',
    () async {
      final ctl = controller();
      unawaited(ctl.setModel('p/m'));
      ctl.setPrompt('round trip');
      await pumpMicrotasks();
      ctl.setQuality(ImageQuality.low);
      ctl.setAspectRatio('16:9');
      ctl.setImageSize('4K');
      ctl.setSize('1536x1024');
      ctl.setN(4);
      ctl.addReference(ReferenceImage(bytes: bytes, mime: 'image/jpeg'));
      final session = ctl.currentSessionId;
      final running = ctl.generate();
      await images.script.listened;
      final file = await store.save(bytes: bytes, mime: 'image/jpeg');
      await images.script.emit(
        ImageSaved(SavedImage(fileId: file, mime: 'image/jpeg', index: 0)),
      );
      await images.script.close();
      await running;
      ctl.newCanvas();

      await ctl.openSession(session);

      final request = card().request;
      expect(request.modelRef, 'p/m');
      expect(request.prompt, 'round trip');
      expect(request.quality, ImageQuality.low);
      expect(request.aspectRatio, isNull);
      expect(request.imageSize, isNull);
      expect(request.size, '1536x1024');
      expect(request.n, 4);
      expect(request.references.single.bytes, bytes);
      expect(request.references.single.mime, 'image/jpeg');
    },
  );

  test('unknown persisted quality falls back to Auto', () async {
    await seed();
    final repo = DrawingsRepo(db);
    final drawing = (await repo.forSession('saved')).single;
    await repo.delete(drawing.id);
    await repo.insert(
      Drawing(
        id: drawing.id,
        sessionId: drawing.sessionId,
        prompt: drawing.prompt,
        modelRef: drawing.modelRef,
        attachmentId: drawing.attachmentId,
        createdAt: drawing.createdAt,
        request: {'quality': 'future-tier'},
      ),
    );

    await controller().openSession('saved');

    expect(card().request.quality, ImageQuality.auto);
  });

  test(
    'request follows the selected version when paging after retry',
    () async {
      await seed();
      final ctl = controller();
      await ctl.openSession('saved');
      final running = ctl.regenerate(card(), extraInstruction: 'make blue');
      await images.script.listened;
      await images.script.close();
      await running;

      expect(card().request.prompt, 'make blue\n\noriginal');
      ctl.selectDrawVersion(card().id, 0);
      expect(card().request.prompt, 'original');
    },
  );

  test('active generation survives when its own session is opened', () async {
    final ctl = controller();
    unawaited(ctl.setModel('p/m'));
    ctl.setPrompt('cat');
    final running = ctl.generate();
    await images.script.listened;
    final before = card();

    await ctl.openSession(ctl.currentSessionId);

    expect(card(), same(before));
    expect(images.cancel?.isCancelled, isFalse);
    await images.script.close();
    await running;
  });

  test(
    'interruption survives when the cancelled backend emits an error',
    () async {
      final ctl = controller();
      unawaited(ctl.setModel('p/m'));
      ctl.setPrompt('cat');
      final running = ctl.generate();
      await images.script.listened;
      ctl.stop();

      await images.script.emit(
        const ImageServiceError(
          LlmError(LlmErrorKind.network, 'cancelled by dio'),
        ),
      );
      await images.script.close();
      await running;

      expect(card().failure, isA<DrawInterrupted>());
    },
  );

  test(
    'early stop prevents dispatch and releases abandoned reference saves',
    () async {
      final ctl = controller();
      // Generate waits for capabilities while references are attached (DRAW-25).
      await ctl.setModel('p/m');
      ctl.setPrompt('cat');
      ctl.addReference(ReferenceImage(bytes: bytes, mime: 'image/jpeg'));
      store.gate = Gate<void>();
      final running = ctl.generate();
      await store.gate!.pending;

      ctl.stop();
      store.gate!.complete(null);
      await pumpMicrotasks();
      if (images.script.wasListened) await images.script.close();
      await running;

      expect(images.script.wasListened, isFalse);
      expect(card().failure, isA<DrawInterrupted>());
      expect(await store.metadata(store.savedId!), isNull);
    },
  );

  test('stale backend errors do not mutate the current canvas', () async {
    final ctl = controller();
    unawaited(ctl.setModel('p/m'));
    ctl.setPrompt('cat');
    final running = ctl.generate();
    await images.script.listened;
    ctl.newCanvas();
    final current = container.read(drawControllerProvider);

    await images.script.emit(
      const ImageServiceError(LlmError(LlmErrorKind.network, 'late error')),
    );
    await images.script.close();
    await running;

    expect(container.read(drawControllerProvider), same(current));
  });

  test('a late output after Stop is retained and clears Interrupted', () async {
    final ctl = controller();
    unawaited(ctl.setModel('p/m'));
    ctl.setPrompt('cat');
    final running = ctl.generate();
    await images.script.listened;
    ctl.stop();
    final file = await store.save(bytes: bytes, mime: 'image/png');

    await images.script.emit(
      ImageSaved(SavedImage(fileId: file, mime: 'image/png', index: 0)),
    );
    await images.script.close();
    await running;

    expect(card().candidates.single.fileId, file);
    expect(card().failure, isNull);
    expect((await store.metadata(file))?.refCount, 1);
  });

  test(
    'a single persisted retry keeps its chain key and ordering on reload',
    () async {
      await seed(id: '200', parent: '100', time: 200);
      await seed(id: '300', time: 300);

      await controller().openSession('saved');

      expect(container.read(drawControllerProvider).attempts.map((a) => a.id), [
        '100',
        '300',
      ]);
    },
  );
}

class _GatedStore extends AttachmentStore {
  _GatedStore(super.db);
  Gate<void>? gate;
  String? savedId;
  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = await super.save(
      bytes: bytes,
      mime: mime,
      width: width,
      height: height,
    );
    savedId = id;
    if (gate != null) await gate!.future;
    return id;
  }
}

// Retry validates saved model availability before dispatching. Keep the fake
// catalog consistent with the fake image backend instead of treating p/m as a
// deleted model and waiting for a stream that was intentionally never opened.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'Draw model',
        caps: const ent.ModelCapabilities(imageGen: true),
      ),
    ],
  );

  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Images extends ImageService {
  _Images(AppDatabase db, AttachmentStore store)
    : super(
        backends: {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: store,
      );
  final script = ScriptedStream<ImageServiceEvent>();
  LlmCancelToken? cancel;
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) {
    this.cancel = cancel;
    return script.stream;
  }

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(
        sizes: ['1024x1024', '1536x1024'],
        qualities: ImageQuality.values,
        maxReferences: 4,
      );
}

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
