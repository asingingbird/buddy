import 'dart:async';

import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart'
    show ImageEndpoint, ImageParamStyle;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'fault_injection.dart';

final paintedMask = Uint8List.fromList([137, 80, 78, 71, 0, 255, 128, 64]);

class DrawMaskFixture {
  DrawMaskFixture(this.db) {
    store = AttachmentStore(db);
    _images = _Images(db, store);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(_images),
        providersControllerProvider.overrideWith(_Models.new),
      ],
    );
  }

  final AppDatabase db;
  late final AttachmentStore store;
  late final _Images _images;
  late final ProviderContainer container;

  DrawController get controller =>
      container.read(drawControllerProvider.notifier);

  Future<List<Drawing>> generate({int candidates = 1}) async {
    unawaited(controller.setModel('p/m'));
    controller.setPrompt('paint the selected area blue');
    controller.setMask(paintedMask);
    controller.addReference(
      ReferenceImage(bytes: paintedMask, mime: 'image/png'),
    );
    await pumpMicrotasks();
    _images.candidates = candidates;
    await controller.generate();
    await pumpMicrotasks();
    return DrawingsRepo(db).forSession(controller.currentSessionId);
  }

  Future<void> dispose() async {
    await pumpMicrotasks();
    container.dispose();
  }
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'Mask model',
        // Saved settings that take the reference and the mask, as its image
        // service says: Retry reads them, and refuses an edit they can't
        // take (owner, 2026-11-28, DRAW-45.4 A).
        caps: const ent.ModelCapabilities(
          imageGen: true,
          imageEdit: true,
          imageEndpoint: ImageEndpoint.images,
          imageParamStyle: ImageParamStyle.size,
          imageSizes: ['1024x1024'],
        ),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Images extends ImageService {
  _Images(AppDatabase db, this.store)
    : super(
        backends: const {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: store,
      );

  final AttachmentStore store;
  int candidates = 1;

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(maxReferences: 2, supportsMask: true);

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    for (var index = 0; index < candidates; index++) {
      final id = await store.save(
        bytes: Uint8List.fromList([1, 2, 3, index]),
        mime: 'image/png',
      );
      yield ImageSaved(SavedImage(fileId: id, mime: 'image/png', index: index));
    }
    yield const ImageServiceDone();
  }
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
