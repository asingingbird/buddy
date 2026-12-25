import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/import_staging_matchers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File file;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('bdy3-index-');
    file = File('${root.path}/backup.bbk');
  });
  tearDown(() async => root.delete(recursive: true));

  BackupEntry history(String id, List<BackupRecord> records) => BackupEntry(
    'chat:$id',
    'chat',
    () => Stream.fromIterable(records.map((record) => record.bytes)),
    records: records,
  );
  Future<void> write(
    List<BackupEntry> entries, {
    int limit = 256,
    Map<String, dynamic> header = const {},
  }) => BackupV3.write(
    file,
    passphrase: 'Tr0ubad0ur&3',
    header: header,
    entries: Stream.fromIterable(entries),
    chunkLimit: limit,
    iterations: 100000,
  );
  Future<Map<String, dynamic>> preview() =>
      BackupV3.preview(file, 'Tr0ubad0ur&3');
  Future<int> bodyStart() async {
    final bytes = await file.readAsBytes();
    var offset =
        9 + ByteData.sublistView(bytes, 5, 9).getUint32(0, Endian.little);
    while (offset < bytes.length && bytes[offset] == 1) {
      offset +=
          17 +
          ByteData.sublistView(
            bytes,
            offset + 1,
            offset + 5,
          ).getUint32(0, Endian.little);
    }
    return offset;
  }

  test(
    'settings and providers sections form two user scopes; keys ride with providers',
    () async {
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {},
        iterations: 100000,
        entries: Stream.fromIterable([
          for (final kind in [
            'settings',
            'agents',
            'savedWords',
            'providers',
            'models',
            'tags',
            'websearch',
          ])
            BackupEntry.bytes(
              'section:$kind',
              kind,
              utf8.encode('{"$kind":[]}'),
            ),
        ]),
        secrets: const {'provider.key': 'private'},
      );
      final header = await preview();
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      expect(header['chunkCount'], 2);
      expect(index.map((chunk) => chunk['scope']), ['settings', 'providers']);
      expect(
        (index.last['records'] as List).cast<Map<String, dynamic>>().map(
          (r) => r['kind'],
        ),
        ['providers', 'models', 'tags', 'websearch', 'secrets'],
      );
      final staged = await BackupV3.stage(
        file,
        'Tr0ubad0ur&3',
        root,
        scopes: {'providers'},
      );
      expect(staged.secrets, {'provider.key': 'private'});
      expect(staged.entries.map((entry) => entry.kind), [
        'providers',
        'models',
        'tags',
        'websearch',
      ]);
      await staged.dispose();
    },
  );

  for (final restoreSecrets in [true, false]) {
    test(
      'staging never writes API keys to a file (keys ${restoreSecrets ? 'on' : 'off'})',
      () async {
        const sentinel = 'sk-STAGING-SENTINEL-0123456789';
        await BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: const {},
          iterations: 100000,
          pieceSize: 4096,
          entries: Stream.fromIterable([
            for (final kind in ['providers', 'models'])
              BackupEntry.bytes(
                'section:$kind',
                kind,
                utf8.encode('{"$kind":[]}'),
              ),
            history('long', [
              for (var i = 0; i < 3; i++) BackupRecord(List.filled(40000, i)),
            ]),
          ]),
          secrets: const {'provider.key': sentinel},
        );
        final staging = Directory('${root.path}/import_staging');
        final leaks = <String>[];
        var events = 0;
        final staged = await BackupV3.stage(
          file,
          'Tr0ubad0ur&3',
          root,
          restoreSecrets: restoreSecrets,
          // A kill can come at any of these moments.
          onProgress: (_) {
            events++;
            for (final staged in staging.listSync(recursive: true)) {
              if (staged is File &&
                  latin1.decode(staged.readAsBytesSync()).contains(sentinel)) {
                leaks.add(staged.path);
              }
            }
          },
        );
        expect(events, greaterThan(20));
        expect(leaks, isEmpty);
        expect(
          staged.secrets,
          restoreSecrets ? {'provider.key': sentinel} : isEmpty,
        );
        expect(staged.entries.map((entry) => entry.kind), [
          'providers',
          'models',
          'chat',
        ]);
        final chat = staged.entries.last;
        expect(await chat.file.length(), chat.size);
        await staged.dispose();
        expect(importStagingClean(root.path), isTrue);
      },
    );
  }

  test(
    'history splits only between records and keeps each turn with its files',
    () async {
      final first = BackupRecord(List.filled(30, 1), files: ['first']);
      final second = BackupRecord(List.filled(30, 2), files: ['second']);
      await write([
        history('one', [first, second]),
        BackupEntry.bytes('first', 'attachment', List.filled(40, 3)),
        BackupEntry.bytes('second', 'attachment', List.filled(40, 4)),
      ], limit: 100);
      final header = await preview();
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      expect(index, hasLength(2));
      expect(index.map((chunk) => chunk['size']), [70, 70]);
      expect(index.map((chunk) => chunk['part']), [0, 1]);
      expect(index.every((chunk) => chunk['parts'] == 2), isTrue);
      for (var i = 0; i < 2; i++) {
        expect(index[i]['records'], hasLength(1));
        expect(
          (index[i]['files'] as List).single['id'],
          i == 0 ? 'first' : 'second',
        );
      }
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(await staged.entries.first.file.readAsBytes(), [
        ...first.bytes,
        ...second.bytes,
      ]);
      expect(await staged.entries[1].file.readAsBytes(), List.filled(40, 3));
      expect(await staged.entries[2].file.readAsBytes(), List.filled(40, 4));
      await staged.dispose();
    },
  );

  test('one large file spans consecutive chunks with exact ranges', () async {
    final bytes = List.generate(260, (i) => i % 251);
    await write([
      history('one', [
        BackupRecord(List.filled(10, 1), files: ['large']),
      ]),
      BackupEntry.bytes('large', 'attachment', bytes),
    ], limit: 100);
    final index = ((await preview())['index'] as List)
        .cast<Map<String, dynamic>>();
    expect(index.map((chunk) => chunk['size']), [100, 100, 70]);
    expect(index.map((chunk) => chunk['scope']).toSet(), {'chat:one'});
    final segments = index
        .expand((chunk) => chunk['files'] as List)
        .cast<Map<String, dynamic>>()
        .toList();
    expect(segments.map((segment) => segment['start']), [0, 90, 190]);
    expect(segments.map((segment) => segment['length']), [90, 100, 70]);
    expect(segments.every((segment) => segment['size'] == 260), isTrue);
    final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
    expect(
      await staged.entries
          .singleWhere((e) => e.id == 'large')
          .file
          .readAsBytes(),
      bytes,
    );
    await staged.dispose();
  });

  test(
    'shared file is stored once and restored for only its second user',
    () async {
      await write([
        history('first', [
          const BackupRecord([1], files: ['shared']),
        ]),
        history('second', [
          const BackupRecord([2], files: ['shared']),
        ]),
        BackupEntry.bytes('shared', 'attachment', [7, 8, 9]),
      ]);
      final index = ((await preview())['index'] as List)
          .cast<Map<String, dynamic>>();
      expect(index.expand((chunk) => chunk['files'] as List), hasLength(1));
      expect((index.first['files'] as List).single['id'], 'shared');
      final staged = await BackupV3.stage(
        file,
        'Tr0ubad0ur&3',
        root,
        scopes: {'chat:second'},
      );
      expect(staged.entries.map((entry) => entry.id).toSet(), {
        'chat:second',
        'shared',
      });
      expect(
        await staged.entries
            .singleWhere((e) => e.id == 'shared')
            .file
            .readAsBytes(),
        [7, 8, 9],
      );
      expect(
        await staged.entries
            .singleWhere((e) => e.id == 'chat:second')
            .file
            .readAsBytes(),
        [2],
      );
      await staged.dispose();
    },
  );

  for (final kind in ['settings', 'chat']) {
    test('selected $kind seeks past a corrupt unrelated scope', () async {
      final selected = kind == 'settings'
          ? BackupEntry.bytes('section:settings', 'settings', [1, 2])
          : history('chosen', [
              const BackupRecord([1, 2]),
            ]);
      await write([
        selected,
        history('unrelated', [
          const BackupRecord([3, 4]),
        ]),
      ]);
      final header = await preview();
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      final offset = await bodyStart() + (index.last['offset'] as int) + 17;
      final handle = await file.open(mode: FileMode.append);
      await handle.setPosition(offset);
      final original = await handle.readByte();
      await handle.setPosition(offset);
      await handle.writeByte(original ^ 1);
      await handle.close();
      expect(
        (await preview())['chunkCount'],
        2,
        reason: 'preview never reads body',
      );
      final staged = await BackupV3.stage(
        file,
        'Tr0ubad0ur&3',
        root,
        scopes: {kind == 'settings' ? 'settings' : 'chat:chosen'},
      );
      expect(staged.entries, hasLength(1));
      expect(await staged.entries.single.file.readAsBytes(), [1, 2]);
      await staged.dispose();
      await expectLater(
        BackupV3.stage(file, 'Tr0ubad0ur&3', root),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(importStagingClean(root.path), isTrue);
    });
  }

  test('authenticated malformed index is corrupt before staging', () async {
    await write([
      history('one', [
        const BackupRecord([1, 2]),
      ]),
    ]);
    final handle = await file.open(mode: FileMode.append);
    await handle.setPosition(0);
    final frames = await BackupFrames.open(handle, 'Tr0ubad0ur&3');
    final start = await handle.position();
    final (_, raw) = await frames.read();
    final header = backupJson(await frames.inflate(raw.sublist(4)));
    header['index'][0]['offset'] = 1;
    final body = await handle.read(
      await handle.length() - await handle.position(),
    );
    await handle.setPosition(start);
    frames.index = 0;
    await frames.write(1, [
      ...backupInteger(1, 4),
      ...await frames.compress(utf8.encode(jsonEncode(header))),
    ]);
    await handle.writeFrom(body);
    await handle.truncate(await handle.position());
    await frames.dispose();
    await handle.close();
    await expectLater(
      BackupV3.stage(file, 'Tr0ubad0ur&3', root),
      throwsA(isA<BackupCorruptException>()),
    );
    expect(importStagingClean(root.path), isTrue);
  });

  test('appended bytes are corrupt even in preview', () async {
    await write([
      history('one', [
        const BackupRecord([1]),
      ]),
    ]);
    final sink = file.openWrite(mode: FileMode.append);
    sink.add([0]);
    await sink.close();
    await expectLater(preview(), throwsA(isA<BackupCorruptException>()));
    await expectLater(
      BackupV3.stage(file, 'Tr0ubad0ur&3', root),
      throwsA(isA<BackupCorruptException>()),
    );
    expect(importStagingClean(root.path), isTrue);
  });
  test(
    'turn JSON plus individually small files spans one consecutive chunk run',
    () async {
      final record = BackupRecord(List.filled(50, 1), files: ['a', 'b']);
      await write([
        history('one', [record]),
        BackupEntry.bytes('a', 'attachment', List.filled(70, 2)),
        BackupEntry.bytes('b', 'attachment', List.filled(70, 3)),
      ], limit: 100);
      final index = ((await preview())['index'] as List)
          .cast<Map<String, dynamic>>();
      expect(index.map((chunk) => chunk['size']), [100, 90]);
      expect(index.map((chunk) => chunk['scope']).toSet(), {'chat:one'});
      final files = index
          .expand((chunk) => chunk['files'] as List)
          .cast<Map<String, dynamic>>();
      expect(files.map((segment) => segment['id']), ['a', 'a', 'b']);
      expect(files.map((segment) => segment['length']), [50, 20, 70]);
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(await staged.entries.first.file.readAsBytes(), record.bytes);
      expect(
        await staged.entries.singleWhere((e) => e.id == 'a').file.readAsBytes(),
        List.filled(70, 2),
      );
      expect(
        await staged.entries.singleWhere((e) => e.id == 'b').file.readAsBytes(),
        List.filled(70, 3),
      );
      await staged.dispose();
    },
  );

  test(
    'single oversized JSON record fills the current chunk then continues in order',
    () async {
      final records = [
        const BackupRecord([9, 8, 7]),
        BackupRecord(List.filled(220, 1)),
      ];
      await write([history('one', records)], limit: 100);
      final index = ((await preview())['index'] as List)
          .cast<Map<String, dynamic>>();
      expect(index.map((chunk) => chunk['size']), [100, 100, 23]);
      final fragments = index
          .expand((chunk) => chunk['records'] as List)
          .cast<Map<String, dynamic>>();
      expect(fragments.map((segment) => segment['start']), [0, 3, 100, 200]);
      expect(fragments.map((segment) => segment['length']), [3, 97, 100, 23]);
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(await staged.entries.single.file.readAsBytes(), [
        ...records.first.bytes,
        ...records.last.bytes,
      ]);
      await staged.dispose();
    },
  );

  test('oversized frame is rejected after only its prefix is read', () async {
    await write([]);
    final handle = await file.open(mode: FileMode.append);
    await handle.setPosition(0);
    final frames = await BackupFrames.open(handle, 'Tr0ubad0ur&3');
    final start = await handle.position();
    await handle.setPosition(start + 1);
    await handle.writeFrom(backupInteger(backupFrameLimit + 17, 4));
    await handle.truncate(start + 17);
    await handle.setPosition(start);
    await expectLater(frames.read(), throwsA(isA<BackupCorruptException>()));
    expect(await handle.position(), start + 17);
    await frames.dispose();
    await handle.close();
  });

  test('BDY2 and earlier formats are unsupported, not corrupt', () async {
    for (final magic in ['BDY2', 'BDY1']) {
      await file.writeAsBytes([...ascii.encode(magic), 0x1a]);
      expect(await BackupV3.matches(file), isFalse);
      await expectLater(
        BackupV3.preview(file, 'Tr0ubad0ur&3'),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        BackupV3.stage(file, 'Tr0ubad0ur&3', root),
        throwsA(isA<BackupFormatException>()),
      );
      expect(importStagingClean(root.path), isTrue);
    }
  });

  test(
    'cancel between pieces removes per-chunk and per-entry staging',
    () async {
      await write([
        history('one', [BackupRecord(List.filled(200, 1))]),
      ]);
      final cancellation = BackupCancellation();
      await expectLater(
        BackupV3.stage(
          file,
          'Tr0ubad0ur&3',
          root,
          cancellation: cancellation,
          onProgress: (_) => cancellation.cancel(),
        ),
        throwsA(isA<BackupCancelled>()),
      );
      expect(importStagingClean(root.path), isTrue);
    },
  );

  test(
    'large preview header uses bounded pieces and body numbering follows them',
    () async {
      await write(
        [
          history('one', [
            const BackupRecord([1]),
          ]),
        ],
        header: {
          'entries': [
            {
              'id': 'one',
              'kind': 'chat',
              'title': List.filled(1500000, 'x').join(),
              'bytes': 1,
            },
          ],
        },
      );
      final header = await preview();
      expect(header['entries'], hasLength(1));
      expect((header['entries'] as List).single['title'], hasLength(1500000));
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      expect(index.single['firstFrame'], greaterThan(1));
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(await staged.entries.single.file.readAsBytes(), [1]);
      await staged.dispose();
    },
  );
}
