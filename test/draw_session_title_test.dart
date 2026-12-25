import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// A Draw session's title lives on its drawings, because Draw has no session
/// header row — history groups by `sessionId` when it reads.
///
/// That makes the title a property of the ROWS, and a row inserted without it
/// leaves the name on the older ones only. Delete the image that happened to
/// carry it and the session silently reverts to being named after its first
/// prompt, which is the bug this file exists to hold shut.
void main() {
  late AppDatabase db;
  late DrawingsRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = DrawingsRepo(db);
  });
  tearDown(() => db.close());

  Drawing drawing(
    String id, {
    String prompt = 'a cat',
    String session = 's1',
  }) => Drawing(
    id: id,
    sessionId: session,
    prompt: prompt,
    modelRef: 'p/m',
    attachmentId: 'att_$id',
    createdAt: DateTime.now().millisecondsSinceEpoch,
  );

  test('a new drawing inherits the title already on its session', () async {
    await repo.insert(drawing('d1'));
    await repo.setSessionTitle('s1', 'Cats in Action');

    await repo.insert(drawing('d2', prompt: 'a cat on a bike'));

    expect(await repo.sessionTitle('s1'), 'Cats in Action');
    final all = await repo.forSession('s1');
    expect(
      all.map((d) => d.sessionTitle),
      everyElement('Cats in Action'),
      reason: 'every row carries it, so none is load-bearing',
    );
  });

  test('a generated title never writes over one the user typed', () async {
    await repo.insert(drawing('d1'));
    expect(await repo.setSessionTitleIfUntitled('s1', 'Cats'), isTrue);
    await repo.setSessionTitle('s1', 'My cat series');

    expect(
      await repo.setSessionTitleIfUntitled('s1', 'Cats in Action'),
      isFalse,
    );
    expect(await repo.sessionTitle('s1'), 'My cat series');
  });

  test('deleting the originally-titled drawing keeps the name', () async {
    await repo.insert(drawing('d1'));
    await repo.setSessionTitle('s1', 'Cats in Action');
    await repo.insert(drawing('d2', prompt: 'a cat on a bike'));

    await repo.delete('d1');

    expect(await repo.sessionTitle('s1'), 'Cats in Action');
  });

  test('an untitled session reports no title', () async {
    await repo.insert(drawing('d1'));
    expect(await repo.sessionTitle('s1'), '');
  });

  test('a title does not leak into another session', () async {
    await repo.insert(drawing('d1'));
    await repo.setSessionTitle('s1', 'Cats in Action');

    await repo.insert(drawing('d2', session: 's2', prompt: 'a boat'));

    expect(await repo.sessionTitle('s2'), '');
  });

  test('naming a session with no drawings is a no-op', () async {
    await repo.setSessionTitle('s-empty', 'Nothing here');
    expect(await repo.sessionTitle('s-empty'), '');
  });

  test('a blank title is ignored', () async {
    await repo.insert(drawing('d1'));
    await repo.setSessionTitle('s1', '   ');
    expect(await repo.sessionTitle('s1'), '');
  });
}
