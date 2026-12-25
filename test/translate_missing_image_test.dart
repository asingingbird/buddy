import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// path_provider stub so AttachmentStore.save() writes real files to a temp dir.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// An image whose bytes cannot be read must not read as "still loading".
///
/// [AttachmentStore.bytesOf] returns null in two very different situations: the
/// row/file is gone for good (the app container was cleared, or a backup restored
/// the database without the image files), or — at a call site — the read simply
/// hasn't finished yet. The translate card keyed its spinner off
/// `snapshot.data == null`, so an unrecoverable image span forever with no way to
/// clear it. It now keys off `ConnectionState.done` and offers to remove the row.
///
/// These tests pin the STORE contract that fix depends on: a missing file and a
/// missing row must both RESOLVE to null (not hang, not throw), so
/// `ConnectionState.done` with a null value unambiguously means "gone".
void main() {
  late AppDatabase db;
  late AttachmentStore store;
  late Directory root;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    root = Directory.systemTemp.createTempSync('missing-image');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
  });
  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
  });

  /// A row whose file path points nowhere — exactly what a cleared app container
  /// leaves behind when the database survives but the files don't.
  Future<String> insertDanglingFile() async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    await db
        .into(db.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: id,
            path: '/var/mobile/Containers/Data/Application/gone/$id.jpg',
            mime: 'image/jpeg',
            bytes: 1234,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    return id;
  }

  test(
    'a row whose file is missing resolves to null, without hanging or throwing',
    () async {
      final id = await insertDanglingFile();

      // Completes (so the UI's ConnectionState reaches done) with no bytes.
      expect(await store.bytesOf(id), isNull);
    },
  );

  test('a row that no longer exists resolves to null', () async {
    expect(await store.bytesOf('never-existed'), isNull);
  });

  test(
    'a readable image is unaffected — null really does mean "gone"',
    () async {
      final data = Uint8List.fromList([9, 8, 7, 6]);
      final id = await store.save(bytes: data, mime: 'image/png');

      expect(await store.bytesOf(id), data);
    },
  );

  test(
    'a dangling row still reports metadata, so the card knows it existed',
    () async {
      final id = await insertDanglingFile();

      // The row survives; only the bytes are gone. That's why the UI can offer a
      // "Remove" action rather than silently dropping the entry.
      expect(await store.metadata(id), isNotNull);
      expect(await store.bytesOf(id), isNull);
    },
  );
}
