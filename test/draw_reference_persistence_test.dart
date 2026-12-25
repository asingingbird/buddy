import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A prompt's reference image must survive a restart.
///
/// Attaching an image to a Draw prompt and reopening the session showed the
/// text but no picture: the request was serialized with its prompt and size
/// options only, and an ImageRequest carries the reference as raw BYTES, so
/// nothing about it was written. Reopening rebuilt the request without it.
///
/// The fix records the references in the attachment store and keeps their ids
/// on the row, so these exercise the round trip through a real store.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AttachmentStore store;
  late DrawingsRepo drawings;
  late ProviderContainer container;
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('draw');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
    drawings = DrawingsRepo(db);
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() {
    container.dispose();
    db.close();
    root.deleteSync(recursive: true);
  });

  final png = Uint8List.fromList(List<int>.generate(64, (i) => i));

  /// Writes the row a generation with one reference produces.
  Future<String> seedWithReference() async {
    final refId = await store.save(bytes: png, mime: 'image/png');
    await store.incRef(refId);
    final outId = await store.save(bytes: png, mime: 'image/png');
    await store.incRef(outId);
    await drawings.insert(
      Drawing(
        id: '100.0',
        sessionId: 's1',
        prompt: 'make it blue',
        modelRef: 'p/m',
        attachmentId: outId,
        createdAt: 100,
        size: 'auto',
        request: {
          'prompt': 'make it blue',
          'n': 1,
          'referenceIds': [refId],
        },
      ),
    );
    return refId;
  }

  test(
    'the reference id is kept on the row, and its bytes in the store',
    () async {
      final refId = await seedWithReference();

      final row = (await drawings.forSession('s1')).single;
      expect(row.request['referenceIds'], [
        refId,
      ], reason: 'the prompt has to remember what it was given');
      expect(await store.bytesOf(refId), png);
    },
  );

  test('reopening the session restores the attached image', () async {
    await seedWithReference();

    final ctl = container.read(drawControllerProvider.notifier);
    await ctl.openSession('s1');
    // openSession finishes by selecting a model, which starts an async
    // capability load; let it settle so it doesn't touch a disposed container.
    await Future<void>.delayed(Duration.zero);

    final attempt = container.read(drawControllerProvider).attempts.single;
    expect(attempt.request.prompt, 'make it blue');
    expect(
      attempt.request.references,
      hasLength(1),
      reason: 'the attached image was dropped on reload',
    );
    expect(attempt.request.references.single.bytes, png);
  });

  test(
    'a reference pinned by the generation survives an orphan sweep',
    () async {
      // References are stored like any other attachment, and an unpinned one is
      // deleted by the next sweep — the same way imported pictures used to
      // vanish. incRef is what keeps it.
      final refId = await seedWithReference();

      await store.recountReferences();

      expect(
        await store.bytesOf(refId),
        isNotNull,
        reason: 'the reference must outlive a sweep',
      );
    },
  );

  test(
    'a row whose reference is gone reopens with its place kept, not broken',
    () async {
      final refId = await seedWithReference();
      await store.decRef(refId);
      expect(await store.bytesOf(refId), isNull);

      final ctl = container.read(drawControllerProvider.notifier);
      await ctl.openSession('s1');
      await Future<void>.delayed(Duration.zero);

      final attempt = container.read(drawControllerProvider).attempts.single;
      expect(attempt.request.references, isEmpty);
      // The card shows a missing picture there, and Retry refuses (DRAW-39).
      expect(attempt.request.missingReferences, [0]);
      expect(
        attempt.request.prompt,
        'make it blue',
        reason: 'the rest of the card still loads',
      );
    },
  );

  test('rows written before references were recorded still load', () async {
    final outId = await store.save(bytes: png, mime: 'image/png');
    await drawings.insert(
      Drawing(
        id: '200.0',
        sessionId: 's2',
        prompt: 'old entry',
        modelRef: 'p/m',
        attachmentId: outId,
        createdAt: 200,
        size: 'auto',
        request:
            jsonDecode('{"prompt":"old entry","n":1}') as Map<String, dynamic>,
      ),
    );

    final ctl = container.read(drawControllerProvider.notifier);
    await ctl.openSession('s2');
    await Future<void>.delayed(Duration.zero);

    final attempt = container.read(drawControllerProvider).attempts.single;
    expect(attempt.request.references, isEmpty);
    expect(attempt.request.prompt, 'old entry');
  });

  test(
    'deleting multi-candidate rows releases each lease and keeps another owner',
    () async {
      final refId = await store.save(bytes: png, mime: 'image/png');
      await store.incRef(refId);
      await store.incRef(refId); // second drawing row
      await store.incRef(refId); // another owner outside this Draw session
      for (var i = 0; i < 2; i++) {
        final outId = await store.save(bytes: png, mime: 'image/png');
        await store.incRef(outId);
        await drawings.insert(
          Drawing(
            id: '300.$i',
            sessionId: 's3',
            prompt: 'two outputs',
            modelRef: 'p/m',
            attachmentId: outId,
            createdAt: 300 + i,
            request: {
              'referenceIds': [refId],
            },
          ),
        );
      }

      await container.read(drawHistoryProvider.notifier).deleteSession('s3');

      expect(
        await store.bytesOf(refId),
        isNotNull,
        reason: 'the other owner must survive deletion of one generation',
      );
    },
  );
}
