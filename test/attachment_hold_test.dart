import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// A picture of its own for each [n].
Uint8List _png(int n) =>
    Uint8List.fromList(image.encodePng(image.Image(width: 4 + n, height: 3)));

/// The launch sweep never deletes a picture at once (owner, 2026-11-24:
/// "the images should not lost"): what nothing uses is set aside in
/// attachments/.unused for 30 days and comes back when something uses it
/// again, and a launch that looks like the wrong database moves nothing.
void main() {
  late Directory root;
  late Directory attachments;
  late Directory held;
  late PathProviderPlatform paths;
  final open = <AppDatabase>[];

  AppDatabase database([String name = 'buddy.ba']) {
    final db = AppDatabase(NativeDatabase(File('${root.path}/$name')));
    open.add(db);
    return db;
  }

  Future<void> close(AppDatabase db) async {
    open.remove(db);
    await db.close();
  }

  /// [name] opened as a launch after the one that made it opens it.
  Future<AppDatabase> existing([String name = 'buddy.ba']) async {
    final first = database(name);
    await first.customSelect('SELECT 1').get();
    await close(first);
    return database(name);
  }

  /// The names of the files in [dir] (none when it is not there).
  Set<String> names(Directory dir) => !dir.existsSync()
      ? const {}
      : {
          for (final entity in dir.listSync())
            if (entity is File) entity.uri.pathSegments.last,
        };

  /// A picture the OCR tool's history holds, as a card of [db] keeps it.
  Future<String> kept(AppDatabase db, AttachmentStore store, int n) async {
    final id = await store.save(bytes: _png(n), mime: 'image/png');
    await store.incRef(id);
    final cards = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('ocr.history'))).getSingleOrNull();
    await db
        .into(db.appMeta)
        .insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: 'ocr.history',
            value: jsonEncode([
              ...jsonDecode(cards?.value ?? '[]') as List,
              {'id': 'card-$id', 'att': id},
            ]),
          ),
        );
    return id;
  }

  Future<void> forget(AppDatabase db) =>
      (db.delete(db.appMeta)..where((m) => m.key.equals('ocr.history'))).go();

  setUp(() {
    root = Directory.systemTemp.createTempSync('attachment-hold-');
    attachments = Directory('${root.path}/attachments');
    held = Directory('${attachments.path}/.unused');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });

  tearDown(() async {
    for (final db in [...open]) {
      await db.close();
    }
    open.clear();
    PathProviderPlatform.instance = paths;
    root.deleteSync(recursive: true);
  });

  test('a new database beside a full attachments folder moves no file, '
      'nor does one with no attachment rows, and the right one put back '
      'finds every picture', () async {
    final right = await existing('buddy.sqlite');
    final store = AttachmentStore(right);
    final ids = [for (var n = 0; n < 3; n++) await kept(right, store, n)];
    await close(right);
    final pictures = names(attachments);
    expect(pictures, hasLength(3));

    // The owner's 2026-11-23 launch: the build opens buddy.ba, which is
    // not there, so it makes a new one. Even with a picture made in it
    // before the sweep runs, the sweep moves nothing.
    final created = database();
    final wrong = await kept(created, AttachmentStore(created), 7);
    AttachmentStore.startNewRun();
    expect(await AttachmentStore(created).recountReferences(), 0);
    expect(created.createdOnOpen, isTrue);
    expect(names(attachments), {...pictures, '$wrong.png'});
    expect(names(held), isEmpty);
    await close(created);

    // A database with no attachment row, not new any more, moves nothing
    // either.
    final empty = await existing('empty.ba');
    AttachmentStore.startNewRun();
    await AttachmentStore(empty).recountReferences();
    expect(empty.createdOnOpen, isFalse);
    expect(names(attachments), {...pictures, '$wrong.png'});
    expect(names(held), isEmpty);
    await close(empty);

    // The wrong database's next launch: the right one's pictures look
    // unused there, so they are set aside, not deleted.
    final again = database();
    AttachmentStore.startNewRun();
    await AttachmentStore(again).recountReferences();
    expect(again.createdOnOpen, isFalse);
    expect(names(held), pictures);
    await close(again);

    // The right database under its name again: a picture shows at once,
    // and the next sweep brings back the rest.
    final renamed = database('buddy.sqlite');
    final back = AttachmentStore(renamed);
    expect(await back.bytesOf(ids.first), _png(0));
    AttachmentStore.startNewRun();
    await back.recountReferences();
    for (final (n, id) in ids.indexed) {
      expect(await back.bytesOf(id), _png(n));
    }
    expect(names(attachments), pictures);
    expect(names(held), {'$wrong.png'});
  });

  test('a file no row lists is set aside, not deleted, and comes back '
      'when a row lists it', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    await kept(db, store, 0);
    attachments.createSync(recursive: true);
    final stray = File('${attachments.path}/stray.png')
      ..writeAsBytesSync(_png(9));

    await store.recountReferences();

    expect(stray.existsSync(), isFalse);
    final aside = File('${held.path}/stray.png');
    expect(aside.readAsBytesSync(), _png(9));
    expect(
      DateTime.now().difference(aside.lastModifiedSync()).inMinutes,
      lessThan(5),
      reason: 'it is marked with the time it was set aside',
    );

    // A database that lists it, put back under its name, shows it at once
    // and the next sweep keeps it in place.
    await db
        .into(db.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: 'stray',
            path: 'stray.png',
            mime: 'image/png',
            bytes: _png(9).length,
            createdAt: 0,
            refCount: const Value(1),
          ),
        );
    await db
        .into(db.appMeta)
        .insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: 'translate.imageHistory',
            value: '[{"id":"image","att":"stray"}]',
          ),
        );
    expect(await store.bytesOf('stray'), _png(9));
    expect(stray.existsSync(), isTrue);
    aside.writeAsBytesSync(_png(9)); // as if bytesOf had not run
    stray.deleteSync();
    await store.recountReferences();
    expect(stray.readAsBytesSync(), _png(9));
    expect(names(held), isEmpty);
  });

  test('a reference whose row is gone gets its row and file back from the '
      'files set aside', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    await kept(db, store, 0);
    final id = await kept(db, store, 5);
    final name = (await store.metadata(id))!.path;
    // An older build that does not know the OCR tool's history: its
    // pictures look unused, so their rows go and their files are set
    // aside.
    await forget(db);
    AttachmentStore.startNewRun();
    expect(await store.recountReferences(), 2);
    expect(await store.metadata(id), isNull);
    expect(names(held), contains(name));

    // A build that knows it again.
    await db
        .into(db.appMeta)
        .insert(
          AppMetaCompanion.insert(
            key: 'ocr.history',
            value: jsonEncode([
              {'id': 'card', 'att': id},
            ]),
          ),
        );
    AttachmentStore.startNewRun();
    await store.recountReferences();

    final row = (await store.metadata(id))!;
    expect(row.refCount, 1);
    expect(row.mime, 'image/png');
    expect(row.bytes, _png(5).length);
    expect((row.width, row.height), (9, 3));
    expect(await store.bytesOf(id), _png(5));
    expect(names(attachments), contains(name));
    expect(names(held), isNot(contains(name)));
  });

  test('a row made again from a restored backup file (.bin) takes its type '
      'from its first bytes', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    await kept(db, store, 0);
    held.createSync(recursive: true);
    final jpeg = Uint8List.fromList(
      image.encodeJpg(image.Image(width: 6, height: 2)),
    );
    File('${held.path}/a1b2c3.bin').writeAsBytesSync(jpeg);
    await db
        .into(db.appMeta)
        .insert(
          AppMetaCompanion.insert(
            key: 'translate.imageHistory',
            value: '[{"id":"image","att":"a1b2c3"}]',
          ),
        );

    await store.recountReferences();

    final row = (await store.metadata('a1b2c3'))!;
    expect((row.mime, row.width, row.height), ('image/jpeg', 6, 2));
    expect(await store.bytesOf('a1b2c3'), jpeg);
  });

  test('a reclaimed row\'s file is set aside, and set-aside files are '
      'deleted only after 30 days', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    await kept(db, store, 0);
    final draft = await store.save(bytes: _png(1), mime: 'image/png');
    final name = (await store.metadata(draft))!.path;
    // A draft an earlier run staged and never sent.
    AttachmentStore.startNewRun();
    expect(await store.recountReferences(), 1);
    expect(await store.metadata(draft), isNull);
    expect(names(attachments), isNot(contains(name)));
    expect(names(held), {name});

    final later = DateTime.now();
    await AttachmentStore(
      db,
      clock: () => later.add(const Duration(days: 29)),
    ).recountReferences();
    expect(names(held), {name});

    await AttachmentStore(
      db,
      clock: () => later.add(const Duration(days: 30, minutes: 1)),
    ).recountReferences();
    expect(names(held), isEmpty);
    expect(names(attachments), hasLength(1), reason: 'the kept picture');
  });

  test('set-aside files are deleted after 30 days whichever database is '
      'open: one with no attachment row left, or a new one', () async {
    // DATA-55 line 1 (owner, 2026-11-24: A): the privacy pages promise
    // deletion after 30 days; only setting aside waits for a database that
    // looks right.
    final db = await existing();
    final store = AttachmentStore(db);
    final card = await kept(db, store, 0);
    final draft = await store.save(bytes: _png(2), mime: 'image/png');
    final name = (await store.metadata(draft))!.path;
    AttachmentStore.startNewRun();
    await store.recountReferences();
    expect(names(held), {name});

    // The user deletes the last card with a picture: no row is left.
    await forget(db);
    await store.decRef(card);
    expect(await db.select(db.attachments).get(), isEmpty);

    final later = DateTime.now();
    AttachmentStore.startNewRun();
    await AttachmentStore(
      db,
      clock: () => later.add(const Duration(days: 29)),
    ).recountReferences();
    expect(names(held), {name}, reason: 'not yet 30 days');

    AttachmentStore.startNewRun();
    await AttachmentStore(
      db,
      clock: () => later.add(const Duration(days: 40)),
    ).recountReferences();
    expect(names(held), isEmpty);
    await close(db);

    // A launch that creates its database sets nothing aside, but a file set
    // aside 30 days before is deleted there too.
    held.createSync(recursive: true);
    final old = File('${held.path}/old.png')..writeAsBytesSync(_png(3));
    old.setLastModifiedSync(later.subtract(const Duration(days: 31)));
    final stray = File('${attachments.path}/stray.png')
      ..writeAsBytesSync(_png(4));
    final created = database('created.ba');
    AttachmentStore.startNewRun();
    await AttachmentStore(created).recountReferences();
    expect(created.createdOnOpen, isTrue);
    expect(old.existsSync(), isFalse);
    expect(stray.existsSync(), isTrue, reason: 'nothing set aside');
  });

  test('no set-aside file is deleted while a buddy.sqlite is in the data '
      'folder, so its pictures are there when it is renamed', () async {
    // DATA-55 line 2 (owner, 2026-11-24: B). A folder from before the
    // rename to buddy.ba: three pictures its OCR history keeps.
    final old = await existing('buddy.sqlite');
    final oldStore = AttachmentStore(old);
    final ids = [for (var n = 0; n < 3; n++) await kept(old, oldStore, n)];
    final pictures = names(attachments);
    await close(old);

    // A new buddy.ba keeps a picture of its own; the next launch sets the
    // old pictures aside.
    AttachmentStore.startNewRun();
    final fresh = database();
    await AttachmentStore(fresh).recountReferences();
    final mine = await kept(fresh, AttachmentStore(fresh), 9);
    await close(fresh);
    final day = DateTime.now();
    for (final days in [1, 32, 400]) {
      AttachmentStore.startNewRun();
      final again = database();
      await AttachmentStore(
        again,
        clock: () => day.add(Duration(days: days)),
      ).recountReferences();
      await close(again);
      expect(names(held), pictures, reason: 'day $days');
    }

    // DATA-54's hand rename: every old picture is read again.
    File('${root.path}/buddy.ba').renameSync('${root.path}/aside.ba');
    File('${root.path}/buddy.sqlite').renameSync('${root.path}/buddy.ba');
    final renamed = database();
    final back = AttachmentStore(renamed);
    for (final (n, id) in ids.indexed) {
      expect(await back.bytesOf(id), _png(n));
    }

    // Without a buddy.sqlite, the 30 days apply again: the new database's
    // picture, which the renamed one does not list, goes after them.
    AttachmentStore.startNewRun();
    await back.recountReferences();
    expect(names(held), {'$mine.png'});
    AttachmentStore.startNewRun();
    await AttachmentStore(
      renamed,
      clock: () => DateTime.now().add(const Duration(days: 31)),
    ).recountReferences();
    expect(names(held), isEmpty);
    expect(names(attachments), pictures);
  });

  test('an Incognito chat\'s photos a quit left are deleted at the next '
      'launch, not set aside', () async {
    // REG-306 (owner, 2026-11-24: A), as CHAT-07 A decided.
    final db = await existing();
    final store = AttachmentStore(db);
    final card = await kept(db, store, 0);
    final draft = await store.save(bytes: _png(1), mime: 'image/png');
    // Sent in Incognito as Send does: noted, then pinned; no message
    // names them. One of them a saved card also keeps.
    final secret = await store.save(bytes: _png(2), mime: 'image/png');
    await store.noteIncognito([secret, card]);
    await store.incRef(secret);
    await store.incRef(card);
    final secretName = (await store.metadata(secret))!.path;
    final draftName = (await store.metadata(draft))!.path;
    final cardName = (await store.metadata(card))!.path;
    await close(db);

    // The app quit with the chat open. The next launch: a new Incognito
    // chat of this run sends before the sweep runs.
    AttachmentStore.startNewRun();
    final next = database();
    final now = AttachmentStore(next);
    final live = await now.save(bytes: _png(3), mime: 'image/png');
    await now.noteIncognito([live]);
    await now.incRef(live);
    expect(await now.recountReferences(), 2);

    expect(names(attachments), isNot(contains(secretName)));
    expect(names(held), {draftName}, reason: 'other unused pictures wait');
    expect(names(attachments), contains(cardName));
    expect((await now.metadata(card))!.refCount, 1);
    expect(await now.metadata(live), isNotNull);
    // Settled: only this run's note is left.
    final notes = await (next.select(
      next.appMeta,
    )..where((m) => m.key.equals(AttachmentStore.incognitoKey))).getSingle();
    expect(jsonDecode(notes.value), [live]);

    // The live chat ends: its photo goes, and so does the note.
    await now.releaseIncognito([live]);
    expect(await now.metadata(live), isNull);
    expect(
      await (next.select(next.appMeta)
            ..where((m) => m.key.equals(AttachmentStore.incognitoKey)))
          .getSingleOrNull(),
      isNull,
    );
  });

  test('a held file a row lists is never deleted, even when it cannot be '
      'put back', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    final id = await kept(db, store, 0);
    final name = (await store.metadata(id))!.path;
    // A copy set aside long ago that cannot go back: one is in its place.
    held.createSync(recursive: true);
    File('${held.path}/$name').writeAsBytesSync(_png(0));
    await AttachmentStore(
      db,
      clock: () => DateTime.now().add(const Duration(days: 60)),
    ).recountReferences();
    expect(names(held), {name});
    expect(await store.bytesOf(id), _png(0));
  });

  test('a staged file a save left is still deleted at once', () async {
    final db = await existing();
    final store = AttachmentStore(db);
    await kept(db, store, 0);
    final staged = File('${attachments.path}/abandoned.pending.png')
      ..writeAsBytesSync([1]);
    await store.recountReferences();
    expect(staged.existsSync(), isFalse);
    expect(names(held), isEmpty);
  });
}
