import 'dart:io';

import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Deleting a drawing deletes its attachment file, which resolves against the
/// app support directory — pointed at a temp dir here.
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
  late ProviderContainer container;
  late Directory root;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('draw-history');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    for (final id in ['a1', 'a2', 'a3', 'b1']) {
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: id,
              path: '$id.png',
              mime: 'image/png',
              bytes: 1,
              createdAt: 0,
            ),
          );
    }
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  Future<void> seed(DrawingsRepo repo) async {
    // Session "s1" with 2 images (2 attempts); session "s2" with 1 (newer).
    await repo.insert(
      Drawing(
        id: '100.0',
        sessionId: 's1',
        prompt: 'cats',
        modelRef: 'p/m',
        attachmentId: 'a1',
        createdAt: 100,
      ),
    );
    await repo.insert(
      Drawing(
        id: '101.0',
        sessionId: 's1',
        prompt: 'more cats',
        modelRef: 'p/m',
        attachmentId: 'a2',
        createdAt: 150,
      ),
    );
    await repo.insert(
      Drawing(
        id: '200.0',
        sessionId: 's2',
        prompt: 'dogs',
        modelRef: 'p/m',
        attachmentId: 'b1',
        createdAt: 200,
      ),
    );
  }

  test('groups drawings by session, newest session first', () async {
    await seed(container.read(drawingsRepoProvider));
    final entries = await container.read(drawHistoryProvider.future);

    expect(entries.length, 2);
    // newest session (updatedAt 200) first
    expect(entries[0].sessionId, 's2');
    expect(entries[0].title, 'dogs');
    expect(entries[0].imageCount, 1);
    // older session groups both its images; title = first prompt of the session
    expect(entries[1].sessionId, 's1');
    expect(entries[1].imageCount, 2);
    expect(entries[1].title, 'cats');
    expect(entries[1].updatedAt, 150); // newest image in the session
    expect(entries[1].thumbnailId, 'a2'); // newest image is the thumbnail
  });

  test('deleteSession removes all drawings of that session', () async {
    await seed(container.read(drawingsRepoProvider));
    await container.read(drawHistoryProvider.future); // materialize
    await container.read(drawHistoryProvider.notifier).deleteSession('s1');

    final entries = container.read(drawHistoryProvider).value!;
    expect(entries.map((e) => e.sessionId), ['s2']);
    final remaining = await container.read(drawingsRepoProvider).all();
    expect(remaining.map((d) => d.id), ['200.0']);
  });

  test('empty history yields no entries', () async {
    final entries = await container.read(drawHistoryProvider.future);
    expect(entries, isEmpty);
  });
}
