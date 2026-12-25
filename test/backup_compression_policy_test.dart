import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:buddy/services/config/backup_crypto_worker.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(
    () async => root = await Directory.systemTemp.createTemp('backup-policy-'),
  );
  tearDown(() async => root.delete(recursive: true));

  for (final mime in ['image/jpeg', 'audio/wav', 'application/json']) {
    test(
      '$mime uses the expected compression level and restores identical bytes',
      () async {
        final json = utf8.encode(
          jsonEncode({'text': List.filled(117, 'a').join()}),
        );
        expect(json.length, 128);
        final bytes = Uint8List.fromList(List.generate(256, (i) => i % 251));
        final levels = <int>[];
        BackupProgress? latestProgress;
        final file = File('${root.path}/policy.bbk');
        await BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: const {'exportVersion': 8},
          entries: Stream.fromIterable([
            BackupEntry.bytes(
              'chat:one',
              'chat',
              json,
              meta: const {
                'files': ['media'],
              },
            ),
            BackupEntry.bytes(
              'media',
              'attachment',
              bytes,
              meta: {'mime': mime},
            ),
          ]),
          pieceSize: 128,
          iterations: 100000,
          onProgress: (progress) => latestProgress = progress,
          encoder: (bytes, level) async {
            expect(
              latestProgress!.phase,
              BackupPhase.preparing,
              reason:
                  'Scope labels must remain available for the complete encryption pass',
            );
            levels.add(level);
            return ZLibEncoder(level: level).convert(bytes);
          },
        );
        expect(levels, [
          -1,
          if (mime == 'image/jpeg') 0 else -1,
          if (mime == 'image/jpeg') 0 else -1,
        ]);
        final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
        expect(
          await staged.entries
              .singleWhere((entry) => entry.kind == 'attachment')
              .file
              .readAsBytes(),
          bytes,
        );
        expect(
          await staged.entries
              .singleWhere((entry) => entry.kind == 'chat')
              .file
              .readAsBytes(),
          json,
        );
        await staged.dispose();
      },
    );
  }

  test('ninety-percent decision uses overlapping segment bytes', () async {
    for (final imageBytes in [89, 90]) {
      final levels = <int>[];
      await BackupV3.write(
        File('${root.path}/threshold-$imageBytes.bbk'),
        passphrase: 'Tr0ubad0ur&3',
        header: const {},
        entries: Stream.fromIterable([
          BackupEntry.bytes(
            'chat:one',
            'chat',
            List.filled(100 - imageBytes, 32),
            meta: const {
              'files': ['image'],
            },
          ),
          BackupEntry.bytes(
            'image',
            'attachment',
            List.filled(imageBytes, 7),
            meta: const {'mime': 'image/jpeg'},
          ),
        ]),
        pieceSize: 100,
        iterations: 100000,
        encoder: (bytes, level) async {
          levels.add(level);
          return ZLibEncoder(level: level).convert(bytes);
        },
      );
      expect(levels, [imageBytes == 90 ? 0 : -1]);
    }
  });

  test(
    'stored one-MiB worker frame stays safely within the unchanged frame limit',
    () async {
      final random = Random(42);
      final bytes = Uint8List.fromList(
        List.generate(backupPieceLimit, (_) => random.nextInt(256)),
      );
      final worker = await BackupCryptoWorker.start(
        List.filled(32, 0),
        useNative: false,
      );
      try {
        final stored = await worker.run(
          BackupCryptoOperation.compress,
          bytes,
          const [],
          const [],
          0,
        );
        expect(stored.length, greaterThan(bytes.length));
        expect(stored.length, lessThan(bytes.length + 1024));
        expect(stored.length, lessThan(backupPieceLimit + 64 * 1024));
        expect(await worker.run(BackupCryptoOperation.inflate, stored), bytes);
      } finally {
        worker.dispose();
      }
    },
  );

  test(
    'pre-change default-deflated BDY3 writer encoding still imports',
    () async {
      final bytes = List.generate(301, (i) => i % 251);
      final file = File('${root.path}/legacy-deflation.bbk');
      // A checked-in backup carries a real PBKDF2 key, so this test does not
      // use the suite's fast stand-in (test/flutter_test_config.dart).
      final fast = backupKeyDerivation;
      backupKeyDerivation = backupPbkdf2Key;
      addTearDown(() => backupKeyDerivation = fast);
      // Captured with the writer/planner/types from HEAD 97c680a, before this
      // policy change, so compatibility cannot silently follow today's writer.
      final fixture = await File(
        'test/fixtures/backup_v3_97c680a.bbk.base64',
      ).readAsString();
      await file.writeAsBytes(base64Decode(fixture.trim()));
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(await staged.entries.single.file.readAsBytes(), bytes);
      await staged.dispose();
    },
  );
}
