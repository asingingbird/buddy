import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// path_provider stub so AttachmentStore.save() can write real files, and so a
/// test can move the app directory the way an iOS reinstall does.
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

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
  });
  tearDown(() => db.close());

  group('storage', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('attach');
      PathProviderPlatform.instance = _FakePathProvider(root.path);
    });
    tearDown(() => root.deleteSync(recursive: true));

    Future<String> save(List<int> bytes) =>
        store.save(bytes: Uint8List.fromList(bytes), mime: 'image/png');

    test('bytesOf round-trips stored bytes', () async {
      final data = Uint8List.fromList([1, 2, 3, 4, 5]);
      final id = await save(data);
      expect(await store.bytesOf(id), data);
      expect(await store.bytesOf('nope'), isNull);
    });

    test('refCount inc/dec; drops to 0 deletes the row (orphan)', () async {
      final id = await save([9]);
      await store.incRef(id); // 0 -> 1
      expect(await store.metadata(id), isNotNull);
      await store.decRef(id); // 1 -> 0 -> deleted
      expect(await store.metadata(id), isNull);
    });

    test('recount keeps the pictures the OCR tool\'s history holds', () async {
      // Owner, 2026-11-23: the OCR tool keeps its pictures as Translate does.
      final unowned = await save([3]);
      final kept = await save([4]);
      await store.incRef(kept);
      await db
          .into(db.appMeta)
          .insert(
            AppMetaCompanion.insert(
              key: 'ocr.history',
              value: '[{"id":"card","att":"$kept","blocks":[["Text"]]}]',
            ),
          );
      AttachmentStore.startNewRun();
      expect(await store.recountReferences(), 1);
      expect(await store.metadata(unowned), isNull);
      expect(await store.metadata(kept), isNotNull);
      expect((await store.metadata(kept))!.refCount, 1);
    });

    test('recount removes unowned rows and keeps persisted images', () async {
      final a = await save([1]);
      final b = await save([2]);
      await store.incRef(b); // b referenced
      await db
          .into(db.appMeta)
          .insert(
            AppMetaCompanion.insert(
              key: 'translate.imageHistory',
              value: '[{"id":"image","att":"$b"}]',
            ),
          );
      // A launch after the run that staged them (CHAT-34: this run's own
      // rows are its drafts, not an earlier run's leftovers).
      AttachmentStore.startNewRun();
      final removed = await store.recountReferences();
      expect(removed, 1);
      expect(await store.metadata(a), isNull);
      expect(await store.metadata(b), isNotNull);
    });

    test(
      'outer rollback keeps both attachment leases and pixels intact',
      () async {
        final id = await save([7, 8]);
        await store.incRef(id);
        await expectLater(
          db.transaction(() async {
            await store.releaseReferencesInTransaction([id]);
            throw StateError('owner deletion failed');
          }),
          throwsStateError,
        );
        expect((await store.metadata(id))?.refCount, 1);
        expect(await store.bytesOf(id), [7, 8]);
      },
    );

    test(
      'released pixels remain until the owning outer transaction commits',
      () async {
        final id = await save([7, 8]);
        await store.incRef(id);
        final file = File((await store.backingPath(id))!);
        late Future<void> Function() cleanup;
        await db.transaction(() async {
          cleanup = await store.releaseReferencesInTransaction([id]);
          expect(await store.metadata(id), isNull);
          expect(file.existsSync(), isTrue);
        });
        expect(file.existsSync(), isTrue);
        await cleanup();
        expect(file.existsSync(), isFalse);
      },
    );
  });

  group('dimensions are recorded once, at save time', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('attach');
      PathProviderPlatform.instance = _FakePathProvider(root.path);
    });
    tearDown(() => root.deleteSync(recursive: true));

    Uint8List png(int w, int h) {
      final src = img.Image(width: w, height: h);
      img.fill(src, color: img.ColorRgb8(10, 20, 30));
      return Uint8List.fromList(img.encodePng(src));
    }

    test('save() measures the image so a UI never has to decode one', () async {
      // The whole point: a card can size itself from the row, before it reads a
      // single pixel. Without this the list learned each height late and moved
      // the scroll position under the user.
      final id = await store.save(bytes: png(137, 61), mime: 'image/png');

      final row = await store.metadata(id);
      expect(row!.width, 137);
      expect(row.height, 61);
    });

    test('an explicit size is respected over measurement', () async {
      final id = await store.save(
        bytes: png(137, 61),
        mime: 'image/png',
        width: 40,
        height: 20,
      );

      final row = await store.metadata(id);
      expect(row!.width, 40);
      expect(row.height, 20);
    });

    test('a non-image saves fine, just without dimensions', () async {
      final id = await store.save(
        bytes: Uint8List.fromList('not an image'.codeUnits),
        mime: 'application/pdf',
      );

      final row = await store.metadata(id);
      expect(row, isNotNull, reason: 'the save must still succeed');
      expect(row!.width, isNull);
    });

    test('rows written before this measure once and backfill', () async {
      // Every attachment in an existing library has null dimensions. They heal
      // one at a time on read, rather than needing a migration that opens every
      // file at once.
      final id = await store.save(bytes: png(200, 100), mime: 'image/png');
      await (db.update(db.attachments)..where((a) => a.id.equals(id))).write(
        const AttachmentsCompanion(width: Value(null), height: Value(null)),
      );
      expect((await store.metadata(id))!.width, isNull);

      final size = await store.dimensionsOf(id);

      expect(size!.aspect, 2.0);
      expect(
        (await store.metadata(id))!.width,
        200,
        reason: 'measured once, then remembered',
      );
    });

    test('a missing file reports no dimensions instead of throwing', () async {
      final id = await store.save(bytes: png(50, 50), mime: 'image/png');
      Directory(p.join(root.path, 'attachments')).deleteSync(recursive: true);
      await (db.update(db.attachments)..where((a) => a.id.equals(id))).write(
        const AttachmentsCompanion(width: Value(null), height: Value(null)),
      );

      expect(await store.dimensionsOf(id), isNull);
    });
  });

  /// iOS hands the app a NEW data-container UUID on every install, so an
  /// absolute path recorded yesterday points into a directory that no longer
  /// exists. Every image then renders as a blank box — while macOS, whose
  /// container is stable, shows the very same library fine.
  group('images survive the app container moving (iOS reinstall)', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('attach');
      PathProviderPlatform.instance = _FakePathProvider(root.path);
    });
    tearDown(() => root.deleteSync(recursive: true));

    /// Re-points path_provider at a fresh directory and moves the files there,
    /// exactly as iOS does across a reinstall: same bytes, new container path.
    Future<void> reinstall() async {
      final next = Directory.systemTemp.createTempSync('attach');
      final from = Directory(p.join(root.path, 'attachments'));
      final to = Directory(p.join(next.path, 'attachments'))
        ..createSync(recursive: true);
      if (from.existsSync()) {
        for (final f in from.listSync().whereType<File>()) {
          f.copySync(p.join(to.path, p.basename(f.path)));
        }
      }
      root.deleteSync(recursive: true);
      root = next;
      PathProviderPlatform.instance = _FakePathProvider(root.path);
    }

    test('bytes still resolve after the container changes', () async {
      final png = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
      final id = await store.save(bytes: png, mime: 'image/png');
      expect(await store.bytesOf(id), png);

      await reinstall();

      expect(
        await store.bytesOf(id),
        png,
        reason: 'a new container must not blank the image',
      );
    });

    test(
      'a legacy row holding a dead absolute path is recovered by filename',
      () async {
        // What existing installs have on disk: the full path of the container
        // that wrote it.
        final png = Uint8List.fromList([1, 2, 3, 4]);
        final id = await store.save(bytes: png, mime: 'image/png');
        final dead = p.join(
          '/var/mobile/Containers/Data/Application',
          'DEAD-UUID/Library/Application Support/attachments',
          '$id.png',
        );
        await (db.update(db.attachments)..where((a) => a.id.equals(id))).write(
          AttachmentsCompanion(path: Value(dead)),
        );

        expect(
          await store.bytesOf(id),
          png,
          reason: 'existing libraries must repair without a migration',
        );
      },
    );

    test(
      'deleting a row removes its file, so bytes cannot outlive it',
      () async {
        final id = await store.save(
          bytes: Uint8List.fromList([5, 6, 7]),
          mime: 'image/png',
        );
        final dir = Directory(p.join(root.path, 'attachments'));
        expect(dir.listSync().whereType<File>(), hasLength(1));

        await store.incRef(id);
        await store.decRef(id); // -> 0 -> deleted

        expect(await store.metadata(id), isNull);
        expect(
          dir.listSync().whereType<File>(),
          isEmpty,
          reason: 'a relative path must still resolve when deleting',
        );
      },
    );
  });
}
