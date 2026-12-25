import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// Merge and the pictures of what it merges (owner, 2026-11-24: pictures
/// must not be lost): a capped tool history keeps the backup's newest
/// entries, and a picture missing on this device comes back from the
/// backup's copy, for a tool history's card and a chat's message alike.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  late _Keys keys;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
    null,
    CallRepo(db),
    keys,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-merge-pictures-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  /// Merges a backup of [source] holding [selection] into [target].
  Future<ImportResult> merge(BackupSelection selection) async {
    final plan = await config(source).prepareBackup(selection);
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
  }

  Future<String> picture(AppDatabase db, List<int> bytes) async {
    final store = AttachmentStore(db);
    final id = await store.save(
      bytes: Uint8List.fromList(bytes),
      mime: 'image/png',
    );
    await store.incRef(id);
    return id;
  }

  Future<List<Map<String, Object?>>> history(String key) async => [
    for (final entry
        in jsonDecode((await SettingsRepo(target).getString(key))!) as List)
      (entry as Map).cast<String, Object?>(),
  ];

  const settingsOnly = BackupSelection(providers: false, chatIds: {});

  test('Merge fills a capped history with the backup\'s newest entries, '
      'after every entry of this device', () async {
    await SettingsRepo(target).setString(
      'translate.imageHistory',
      jsonEncode([
        for (var i = 0; i < 48; i++) {'id': 'own-$i'},
      ]),
    );
    // Stored oldest first, as Translate keeps it: in-3 is the newest.
    final incoming = [
      for (var i = 0; i < 4; i++) await picture(source, [10 + i]),
    ];
    await SettingsRepo(source).setString(
      'translate.imageHistory',
      jsonEncode([
        for (var i = 0; i < 4; i++) {'id': 'in-$i', 'att': incoming[i]},
      ]),
    );
    await SettingsRepo(target).setString(
      'dictionary.dailySentence.history',
      jsonEncode([for (var i = 0; i < 362; i++) 'own line $i']),
    );
    await SettingsRepo(source).setString(
      'dictionary.dailySentence.history',
      jsonEncode([for (var i = 0; i < 6; i++) 'backup line $i']),
    );

    await merge(settingsOnly);

    final images = await history('translate.imageHistory');
    expect(
      [for (final e in images) e['id']],
      [for (var i = 0; i < 48; i++) 'own-$i', 'in-2', 'in-3'],
    );
    final lines =
        jsonDecode(
              (await SettingsRepo(
                target,
              ).getString('dictionary.dailySentence.history'))!,
            )
            as List;
    expect(lines, hasLength(365));
    expect(lines.sublist(362), [
      'backup line 3',
      'backup line 4',
      'backup line 5',
    ]);
    // The kept pictures are this device's now, through a new launch's
    // recount; the left-out ones went with the restore's leases.
    final store = AttachmentStore(target);
    AttachmentStore.startNewRun();
    await store.recountReferences();
    expect(await store.bytesOf(images[48]['att'] as String), [12]);
    expect(await store.bytesOf(images[49]['att'] as String), [13]);
    expect(
      (await target.select(target.attachments).get()).map((row) => row.bytes),
      [1, 1],
    );
  });

  test('Merge gives a tool history card whose picture is missing here the '
      'backup\'s picture', () async {
    // One card lost its file, the other its row, as a wrong database
    // name or an older build's clean-up leaves them.
    final lostFile = await picture(target, [1, 2]);
    final lostRow = await picture(target, [3, 4]);
    final kept = await picture(target, [5, 6]);
    final store = AttachmentStore(target);
    await File((await store.backingPath(lostFile))!).delete();
    await target.customStatement('DELETE FROM attachments WHERE id = ?', [
      lostRow,
    ]);
    await SettingsRepo(target).setString(
      'translate.imageHistory',
      jsonEncode([
        {'id': 'card', 'att': lostFile, 'txt': 'here'},
        {'id': 'whole', 'att': kept, 'txt': 'here'},
      ]),
    );
    await SettingsRepo(target).setString(
      'ocr.history',
      jsonEncode([
        {'id': 'ocr-card', 'att': lostRow, 'blocks': <Object>[]},
      ]),
    );
    await SettingsRepo(source).setString(
      'translate.imageHistory',
      jsonEncode([
        {
          'id': 'card',
          'att': await picture(source, [1, 2]),
          'txt': 'backup',
        },
        {
          'id': 'whole',
          'att': await picture(source, [9]),
          'txt': 'backup',
        },
      ]),
    );
    await SettingsRepo(source).setString(
      'ocr.history',
      jsonEncode([
        {
          'id': 'ocr-card',
          'att': await picture(source, [3, 4]),
          'blocks': <Object>[],
        },
      ]),
    );

    await merge(settingsOnly);

    final images = await history('translate.imageHistory');
    expect([for (final e in images) e['id']], ['card', 'whole']);
    expect(images.first['att'], isNot(lostFile));
    expect(images.first['txt'], 'backup');
    // A card whose picture is here keeps this device's copy.
    expect(images.last, {'id': 'whole', 'att': kept, 'txt': 'here'});
    final ocr = await history('ocr.history');
    expect(ocr.single['att'], isNot(lostRow));
    AttachmentStore.startNewRun();
    await store.recountReferences();
    expect(await store.bytesOf(images.first['att'] as String), [1, 2]);
    expect(await store.bytesOf(kept), [5, 6]);
    expect(await store.bytesOf(ocr.single['att'] as String), [3, 4]);
  });

  test('Merge gives a chat message whose picture is missing here the '
      'backup\'s picture, not a second copy of the chat', () async {
    Future<void> chat(AppDatabase db, String attachment) async {
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        const SessionRow(id: 'chat', title: 'Trip', createdAt: 1, updatedAt: 2),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'photo',
          sessionId: 'chat',
          message: Message(
            role: Role.user,
            parts: [const TextPart('Where is this?'), ImagePart(attachment)],
          ),
          createdAt: 1,
        ),
      );
    }

    final lost = await picture(target, [7, 8]);
    await chat(target, lost);
    final store = AttachmentStore(target);
    await File((await store.backingPath(lost))!).delete();
    await chat(source, await picture(source, [7, 8]));

    final result = await merge(
      const BackupSelection(
        providers: false,
        settings: false,
        chatIds: {'chat'},
      ),
    );

    final sessions = SessionRepo(target);
    expect((await sessions.allSessions()).map((s) => s.id), ['chat']);
    expect(result.sessionsForked, 0);
    expect(result.sessionsUpdated, 1);
    final ids = await sessions.attachmentIdsFor('chat');
    expect(ids.single, isNot(lost));
    expect(await store.bytesOf(ids.single), [7, 8]);
    expect((await store.metadata(ids.single))!.refCount, 1);
    // The lost picture's row gave its reference back.
    expect(await store.metadata(lost), isNull);
  });

  group('a drawing on both sides', () {
    // DATA-55 line 3: Merge brings back a drawing's lost reference picture
    // or mask as it brings back its result, from the backup's copy when that
    // copy has them; the result here is never traded for less.
    const drawIds = BackupSelection(
      providers: false,
      settings: false,
      chatIds: {},
      drawIds: {'s1'},
    );

    Future<void> drawing(
      AppDatabase db, {
      required String output,
      String? reference,
      List<String>? references,
      String? mask,
      bool hidden = false,
    }) => DrawingsRepo(db).insert(
      Drawing(
        id: '1700000000000-a-x.0',
        sessionId: 's1',
        prompt: 'Make the sky purple',
        modelRef: 'p/gpt',
        attachmentId: output,
        createdAt: 1700000000000,
        size: '1024x1024',
        request: {
          'prompt': 'Make the sky purple',
          'n': 1,
          'referenceIds': references ?? [reference!],
          'maskId': ?mask,
          if (hidden) Drawing.hiddenKey: true,
        },
      ),
    );

    /// The drawing here, and the bytes of its result, reference and mask.
    Future<(Drawing, List<int>?, List<int>?, List<int>?)> here() async {
      final store = AttachmentStore(target);
      final row = (await DrawingsRepo(target).forSession('s1')).single;
      final reference = (row.request['referenceIds'] as List).single as String;
      final mask = row.request['maskId'] as String?;
      return (
        row,
        await store.bytesOf(row.attachmentId),
        await store.bytesOf(reference),
        mask == null ? null : await store.bytesOf(mask),
      );
    }

    Future<void> lose(String id) async =>
        File((await AttachmentStore(target).backingPath(id))!).delete();

    test(
      'its reference picture lost here comes back from the backup',
      () async {
        await drawing(
          source,
          output: await picture(source, [1, 1]),
          reference: await picture(source, [2, 2]),
        );
        final reference = await picture(target, [2, 2]);
        await drawing(
          target,
          output: await picture(target, [1, 1]),
          reference: reference,
        );
        await lose(reference);

        await merge(drawIds);

        final (row, output, back, _) = await here();
        expect(output, [1, 1]);
        expect(back, [2, 2]);
        // The lost picture's row gave its reference back.
        expect(await AttachmentStore(target).metadata(reference), isNull);
        expect(row.prompt, 'Make the sky purple');
      },
    );

    test('its mask lost here comes back from the backup', () async {
      await drawing(
        source,
        output: await picture(source, [1, 1]),
        reference: await picture(source, [2, 2]),
        mask: await picture(source, [3, 3]),
      );
      final mask = await picture(target, [3, 3]);
      await drawing(
        target,
        output: await picture(target, [1, 1]),
        reference: await picture(target, [2, 2]),
        mask: mask,
      );
      await lose(mask);

      await merge(drawIds);

      final (_, output, reference, back) = await here();
      expect(output, [1, 1]);
      expect(reference, [2, 2]);
      expect(back, [3, 3]);
    });

    test('a backup without the pictures leaves the drawing here as it is, '
        'its result kept', () async {
      for (final without in ['text only', 'reference there', 'result there']) {
        await DrawingsRepo(source).deleteSession('s1');
        await DrawingsRepo(target).deleteSession('s1');
        final sourceOutput = await picture(source, [1, 1]);
        final sourceReference = await picture(source, [2, 2]);
        await drawing(source, output: sourceOutput, reference: sourceReference);
        // Lost on the backup's side too.
        final lostThere = switch (without) {
          'reference there' => sourceReference,
          'result there' => sourceOutput,
          _ => null,
        };
        if (lostThere != null) {
          await File(
            (await AttachmentStore(source).backingPath(lostThere))!,
          ).delete();
        }
        final output = await picture(target, [1, 1]);
        final reference = await picture(target, [2, 2]);
        await drawing(target, output: output, reference: reference);
        await lose(reference);

        await merge(
          BackupSelection(
            providers: false,
            settings: false,
            chatIds: const {},
            drawIds: const {'s1'},
            textOnly: {if (without == 'text only') 'drawing:s1'},
          ),
        );

        final (row, bytes, back, _) = await here();
        expect(row.attachmentId, output, reason: without);
        expect(bytes, [1, 1], reason: without);
        expect(back, isNull, reason: without);
      }
    });

    // DATA-57: a drawing whose result is lost here keeps the reference
    // pictures and mask still here, whatever the backup's copy lacks.
    group('its result lost here', () {
      /// This device's drawing: its result (lost), reference and mask
      /// (here), as the ids they have here.
      Future<(String, String, String)> lostResult() async {
        final output = await picture(target, [1, 1]);
        final reference = await picture(target, [2, 2]);
        final mask = await picture(target, [3, 3]);
        await drawing(target, output: output, reference: reference, mask: mask);
        await lose(output);
        return (output, reference, mask);
      }

      /// The backup's drawing, with the picture [lostThere] names lost on
      /// its side ('result', 'reference', 'mask' or none).
      Future<void> backupDrawing({String? lostThere}) async {
        final output = await picture(source, [1, 1]);
        final reference = await picture(source, [2, 2]);
        final mask = await picture(source, [3, 3]);
        await drawing(source, output: output, reference: reference, mask: mask);
        final lost = switch (lostThere) {
          'result' => output,
          'reference' => reference,
          'mask' => mask,
          _ => null,
        };
        if (lost != null) {
          await File(
            (await AttachmentStore(source).backingPath(lost))!,
          ).delete();
        }
      }

      /// Whether [id]'s picture is here with [bytes], and held once, by the
      /// drawing; checked again after a new launch's recount.
      Future<void> kept(String id, List<int> bytes, String reason) async {
        final store = AttachmentStore(target);
        expect(await store.bytesOf(id), bytes, reason: reason);
        expect((await store.metadata(id))?.refCount, 1, reason: reason);
      }

      Future<void> recount() async {
        AttachmentStore.startNewRun();
        await AttachmentStore(target).recountReferences();
      }

      for (final lostThere in ['nothing', 'result']) {
        test(
          'a backup without the result (${lostThere == 'nothing' ? 'text '
                    'only' : 'lost there too'}) leaves the drawing here as it is, '
          'its reference picture and mask kept',
          () async {
            await backupDrawing(
              lostThere: lostThere == 'result' ? 'result' : null,
            );
            final (output, reference, mask) = await lostResult();

            await merge(
              BackupSelection(
                providers: false,
                settings: false,
                chatIds: const {},
                drawIds: const {'s1'},
                textOnly: {if (lostThere == 'nothing') 'drawing:s1'},
              ),
            );

            final row = (await DrawingsRepo(target).forSession('s1')).single;
            expect(row.attachmentId, output);
            expect(row.request['referenceIds'], [reference]);
            expect(row.request['maskId'], mask);
            await kept(reference, [2, 2], 'reference');
            await kept(mask, [3, 3], 'mask');
            await recount();
            await kept(reference, [2, 2], 'reference after a recount');
            await kept(mask, [3, 3], 'mask after a recount');
          },
        );
      }

      for (final lostThere in [null, 'reference', 'mask']) {
        test(
          'the backup brings its result back (${lostThere == null ? 'a '
                    'whole copy' : 'its $lostThere lost there'}), and its reference '
          'picture and mask here stay',
          () async {
            await backupDrawing(lostThere: lostThere);
            final (output, reference, mask) = await lostResult();

            await merge(drawIds);

            final store = AttachmentStore(target);
            final row = (await DrawingsRepo(target).forSession('s1')).single;
            expect(row.attachmentId, isNot(output));
            expect(await store.bytesOf(row.attachmentId), [1, 1]);
            expect(row.request['referenceIds'], [reference]);
            expect(row.request['maskId'], mask);
            expect(row.prompt, 'Make the sky purple');
            await kept(row.attachmentId, [1, 1], 'result');
            await kept(reference, [2, 2], 'reference');
            await kept(mask, [3, 3], 'mask');
            // The lost result's row gave its reference back.
            expect(await store.metadata(output), isNull);
            await recount();
            await kept(reference, [2, 2], 'reference after a recount');
            await kept(mask, [3, 3], 'mask after a recount');
          },
        );
      }

      test('a reference picture or mask lost here too comes back from the '
          'backup, in its place', () async {
        await backupDrawing();
        final (output, reference, mask) = await lostResult();
        await lose(mask);

        await merge(drawIds);

        final store = AttachmentStore(target);
        final row = (await DrawingsRepo(target).forSession('s1')).single;
        expect(await store.bytesOf(row.attachmentId), [1, 1]);
        expect(row.request['referenceIds'], [reference]);
        final back = row.request['maskId'] as String;
        expect(back, isNot(mask));
        await kept(back, [3, 3], 'mask from the backup');
        await kept(reference, [2, 2], 'reference here');
        expect(await store.metadata(mask), isNull);
        expect(await store.metadata(output), isNull);
      });

      test('a picture lost on both sides keeps its place, as a lost one '
          '(DRAW-39), and the result comes back', () async {
        await backupDrawing(lostThere: 'reference');
        final (_, reference, mask) = await lostResult();
        await lose(reference);

        await merge(drawIds);

        final store = AttachmentStore(target);
        final row = (await DrawingsRepo(target).forSession('s1')).single;
        expect(await store.bytesOf(row.attachmentId), [1, 1]);
        expect(row.request['referenceIds'], [reference]);
        expect(await store.bytesOf(reference), isNull);
        await kept(mask, [3, 3], 'mask');
      });

      test(
        'reference lists of different lengths keep every picture here',
        () async {
          // The backup's list lost its first picture in an earlier restore.
          await drawing(
            source,
            output: await picture(source, [1, 1]),
            references: [
              await picture(source, [5, 5]),
            ],
          );
          final output = await picture(target, [1, 1]);
          final first = await picture(target, [4, 4]);
          final second = await picture(target, [5, 5]);
          await drawing(target, output: output, references: [first, second]);
          await lose(output);

          await merge(drawIds);

          final store = AttachmentStore(target);
          final row = (await DrawingsRepo(target).forSession('s1')).single;
          expect(await store.bytesOf(row.attachmentId), [1, 1]);
          expect(row.request['referenceIds'], [first, second]);
          await kept(first, [4, 4], 'first');
          await kept(second, [5, 5], 'second');
        },
      );

      test('a Hide made on either side carries over', () async {
        for (final hiddenHere in [true, false]) {
          await DrawingsRepo(source).deleteSession('s1');
          await DrawingsRepo(target).deleteSession('s1');
          await drawing(
            source,
            output: await picture(source, [1, 1]),
            reference: await picture(source, [2, 2]),
            hidden: !hiddenHere,
          );
          final output = await picture(target, [1, 1]);
          final reference = await picture(target, [2, 2]);
          await drawing(
            target,
            output: output,
            reference: reference,
            hidden: hiddenHere,
          );
          await lose(output);

          await merge(drawIds);

          final row = (await DrawingsRepo(target).forSession('s1')).single;
          expect(row.hidden, isTrue, reason: 'hidden here: $hiddenHere');
          expect(row.request['referenceIds'], [reference]);
          expect(await AttachmentStore(target).bytesOf(reference), [2, 2]);
        }
      });
    });
  });
}
