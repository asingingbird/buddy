import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late DrawingsRepo repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = DrawingsRepo(db);
    // Seed attachments the drawings FK-reference.
    for (final id in ['a1', 'a2', 'a3']) {
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: id,
              path: 'data:image/png;base64,AA==',
              mime: 'image/png',
              bytes: 1,
              createdAt: 0,
            ),
          );
    }
  });
  tearDown(() => db.close());

  Drawing draw(
    String id,
    int createdAt, {
    String? parentId,
    String attachmentId = 'a1',
  }) => Drawing(
    id: id,
    prompt: 'p$id',
    modelRef: 'prov/model',
    attachmentId: attachmentId,
    createdAt: createdAt,
    size: '1024x1024',
    request: {'aspectRatio': '16:9', 'n': 2},
    parentId: parentId,
  );

  test('insert + all() returns newest first with request round-trip', () async {
    await repo.insert(draw('d1', 100, attachmentId: 'a1'));
    await repo.insert(draw('d2', 200, attachmentId: 'a2'));

    final all = await repo.all();
    expect(all.map((d) => d.id), ['d2', 'd1']); // newest first
    expect(all.first.request, {'aspectRatio': '16:9', 'n': 2});
    expect(all.first.size, '1024x1024');
  });

  test('children() returns the version chain oldest-first', () async {
    await repo.insert(draw('root', 100, attachmentId: 'a1'));
    await repo.insert(draw('e2', 300, parentId: 'root', attachmentId: 'a3'));
    await repo.insert(draw('e1', 200, parentId: 'root', attachmentId: 'a2'));

    final chain = await repo.children('root');
    expect(chain.map((d) => d.id), ['e1', 'e2']); // oldest first
  });

  test('delete removes the row', () async {
    await repo.insert(draw('d1', 100));
    await repo.delete('d1');
    expect(await repo.all(), isEmpty);
  });
}
