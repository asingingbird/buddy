import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/draw_mask_fixture.dart';
import 'support/fault_injection.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late DrawMaskFixture fixture;
  late PathProviderPlatform previous;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('draw-mask-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    fixture = DrawMaskFixture(db);
  });
  tearDown(() async {
    await fixture.dispose();
    await db.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test('generation stores the painted mask as a PNG attachment', () async {
    final rows = await fixture.generate();

    final maskId = rows.single.request['maskId'];
    expect(maskId, isA<String>());
    expect(await fixture.store.bytesOf(maskId as String), paintedMask);
    expect((await fixture.store.metadata(maskId))?.mime, 'image/png');
  });

  test('reopening restores the painted mask into the attempt', () async {
    final rows = await fixture.generate();
    fixture.controller.newCanvas();

    await fixture.controller.openSession(rows.single.sessionId);
    await pumpMicrotasks();

    expect(
      fixture.container
          .read(drawControllerProvider)
          .attempts
          .single
          .request
          .mask,
      paintedMask,
    );
  });

  test('session deletion removes the last mask lease and its file', () async {
    final rows = await fixture.generate();
    final maskId = rows.single.request['maskId'];
    expect(maskId, isA<String>());
    final path = await fixture.store.backingPath(maskId as String);

    await fixture.container
        .read(drawHistoryProvider.notifier)
        .deleteSession(rows.single.sessionId);

    expect(await fixture.store.metadata(maskId), isNull);
    expect(File(path!).existsSync(), isFalse);
  });

  test('orphan sweep retains a mask named by a saved drawing', () async {
    final rows = await fixture.generate();
    final maskId = rows.single.request['maskId'];
    expect(maskId, isA<String>());

    await fixture.store.recountReferences();

    expect(await fixture.store.bytesOf(maskId as String), paintedMask);
  });

  test('each candidate leases shared mask and reference attachments', () async {
    final rows = await fixture.generate(candidates: 2);
    final maskId = rows.first.request['maskId'];
    expect(maskId, isA<String>());
    final referenceId =
        (rows.first.request['referenceIds'] as List).single as String;

    expect(rows.last.request['maskId'], maskId);
    final sharedCount = maskId == referenceId ? 4 : 2;
    expect(
      (await fixture.store.metadata(maskId as String))?.refCount,
      sharedCount,
    );
    expect((await fixture.store.metadata(referenceId))?.refCount, sharedCount);
    await fixture.store.incRef(maskId);
    await fixture.store.incRef(referenceId);
    await fixture.container
        .read(drawHistoryProvider.notifier)
        .deleteSession(rows.first.sessionId);
    final remainingCount = maskId == referenceId ? 2 : 1;
    expect((await fixture.store.metadata(maskId))?.refCount, remainingCount);
    expect(
      (await fixture.store.metadata(referenceId))?.refCount,
      remainingCount,
    );
  });

  test(
    'retry after reopening persists the restored mask on its version',
    () async {
      final rows = await fixture.generate();
      fixture.controller.newCanvas();
      await fixture.controller.openSession(rows.single.sessionId);
      await pumpMicrotasks();
      final attempt = fixture.container
          .read(drawControllerProvider)
          .attempts
          .single;

      await fixture.controller.regenerate(attempt);
      await pumpMicrotasks();

      final saved = await DrawingsRepo(db).forSession(rows.single.sessionId);
      expect(saved, hasLength(2));
      final retry = saved.singleWhere((row) => row.parentId != null);
      expect(retry.request['maskId'], isA<String>());
      expect(
        await fixture.store.bytesOf(retry.request['maskId'] as String),
        paintedMask,
      );
    },
  );

  test('a missing mask file reopens with a null mask, marked lost', () async {
    final output = await fixture.store.save(
      bytes: paintedMask,
      mime: 'image/png',
    );
    final maskId = await fixture.store.save(
      bytes: paintedMask,
      mime: 'image/png',
    );
    await File((await fixture.store.backingPath(maskId))!).delete();
    await DrawingsRepo(db).insert(
      Drawing(
        id: 'missing.0',
        sessionId: 'missing',
        prompt: 'edit',
        modelRef: 'p/m',
        attachmentId: output,
        createdAt: 1,
        request: {'maskId': maskId},
      ),
    );

    await fixture.controller.openSession('missing');
    await pumpMicrotasks();

    expect(
      fixture.container
          .read(drawControllerProvider)
          .attempts
          .single
          .request
          .mask,
      isNull,
    );
    // Retry refuses rather than edit the whole picture (DRAW-39).
    expect(
      fixture.container
          .read(drawControllerProvider)
          .attempts
          .single
          .request
          .maskMissing,
      isTrue,
    );
  });

  test(
    'a generation with no output releases staged mask and references',
    () async {
      await fixture.generate(candidates: 0);

      expect(await db.select(db.attachments).get(), isEmpty);
    },
  );
}
