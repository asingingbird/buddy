import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';
import 'support/import_staging_matchers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('bdy3-test-'));
  tearDown(() async => root.delete(recursive: true));

  test('export larger than 128 MiB remains importable byte for byte', () async {
    const mib = 1024 * 1024;
    final source = File('${root.path}/large-attachment');
    final random = Random(304);
    final block = Uint8List.fromList(
      List.generate(mib, (_) => random.nextInt(256)),
    );
    final output = await source.open(mode: FileMode.write);
    try {
      // Incompressible media crosses the original whole-file import cap.
      // Reusing a bounded block avoids a 129 MiB fixture or allocation.
      for (var i = 0; i < 129; i++) {
        await output.writeFrom(block);
      }
    } finally {
      await output.close();
    }
    final file = File('${root.path}/large.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: Stream.value(BackupEntry.file('large', source)),
      chunkLimit: 2 * mib,
      iterations: 100000,
    );
    expect(await file.length(), greaterThan(128 * mib));
    final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
    try {
      final restored = staged.entries.single.file;
      expect(await restored.length(), await source.length());
      expect(
        await sha256.bind(restored.openRead()).single,
        await sha256.bind(source.openRead()).single,
      );
    } finally {
      await staged.dispose();
    }
    expect(importStagingClean(root.path), isTrue);
    // Sized for a loaded machine (IMP-15): with no native cipher under
    // flutter test, the write's three AES-GCM passes over 129 MiB (spooled
    // under a temporary key, read back, encrypted for the file) take about
    // 47 s and the restore's about 19 s at load average 8, and the case ran
    // past 2 minutes at load average 35. Nothing smaller crosses the cap.
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('reordered authenticated frames are rejected', () async {
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {},
      entries: Stream.value(
        BackupEntry.bytes('file', 'attachment', List.filled(100, 3)),
      ),
      pieceSize: 10,
      iterations: 100000,
    );
    final bytes = await file.readAsBytes();
    var offset =
        9 + ByteData.sublistView(bytes, 5, 9).getUint32(0, Endian.little);
    final frames = <Uint8List>[];
    final prefix = Uint8List.sublistView(bytes, 0, offset);
    while (offset < bytes.length) {
      final length =
          17 +
          ByteData.sublistView(
            bytes,
            offset + 1,
            offset + 5,
          ).getUint32(0, Endian.little);
      frames.add(Uint8List.sublistView(bytes, offset, offset + length));
      offset += length;
    }
    final first = frames[2];
    frames[2] = frames[3];
    frames[3] = first;
    await file.writeAsBytes([...prefix, for (final frame in frames) ...frame]);
    await expectLater(
      BackupV3.stage(file, 'Tr0ubad0ur&3', root),
      throwsA(isA<BackupCorruptException>()),
    );
    expect(importStagingClean(root.path), isTrue);
  });

  /// Records every key derivation until the test ends.
  List<int> recordDerivations() {
    final calls = <int>[];
    final previous = backupKeyDerivation;
    backupKeyDerivation = (passphrase, salt, rounds) {
      calls.add(rounds);
      return previous(passphrase, salt, rounds);
    };
    addTearDown(() => backupKeyDerivation = previous);
    return calls;
  }

  test('rejects both iteration bounds before deriving a key', () async {
    final calls = recordDerivations();
    final file = File('${root.path}/bounds.bbk');
    // The two limits themselves are allowed: they reach the key derivation,
    // then fail on the missing first frame.
    for (final rounds in [99999, 100000, 10000000, 10000001]) {
      final kdf = utf8.encode(
        jsonEncode({
          'kdf': 'pbkdf2-sha256',
          'iterations': rounds,
          'format': 3,
          'salt': base64Encode(List.filled(16, 0)),
        }),
      );
      final length = ByteData(4)..setUint32(0, kdf.length, Endian.little);
      await file.writeAsBytes([
        0x42,
        0x44,
        0x59,
        0x33,
        0x1a,
        ...length.buffer.asUint8List(),
        ...kdf,
      ]);
      await expectLater(
        BackupV3.stage(file, 'passphrase', root),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(importStagingClean(root.path), isTrue);
    }
    expect(calls, [100000, 10000000]);
  });

  test('writing refuses both iteration bounds before deriving a key', () async {
    final calls = recordDerivations();
    for (final rounds in [99999, 10000001]) {
      await expectLater(
        BackupV3.write(
          File('${root.path}/bounds-$rounds.bbk'),
          passphrase: 'Tr0ubad0ur&3',
          header: const {'exportVersion': 8},
          entries: const Stream.empty(),
          iterations: rounds,
        ),
        throwsA(isA<BackupCorruptException>()),
      );
    }
    expect(calls, isEmpty);
    await BackupV3.write(
      File('${root.path}/bounds-ok.bbk'),
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: const Stream.empty(),
      iterations: 100000,
    );
    expect(calls, [100000]);
  });

  test(
    'cancel stops incremental writing and deletes the partial file',
    () async {
      final file = File('${root.path}/cancel.bbk');
      final cancel = BackupCancellation();
      var frames = 0;
      await expectLater(
        BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: const {},
          entries: Stream.value(
            BackupEntry.bytes('file', 'attachment', List.filled(100, 3)),
          ),
          pieceSize: 10,
          iterations: 100000,
          cancellation: cancel,
          onProgress: (_) {
            frames++;
            cancel.cancel();
          },
        ),
        throwsA(isA<BackupCancelled>()),
      );
      expect(frames, 1);
      expect(await file.exists(), isFalse);
    },
  );

  test('streams split attachment frames and restores their bytes', () async {
    final bytes = Uint8List.fromList(
      List.generate(301, (index) => index % 251),
    );
    final file = File('${root.path}/backup.bbk');
    final progress = <double>[];
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: Stream.value(BackupEntry.bytes('photo', 'attachment', bytes)),
      pieceSize: 32,
      iterations: 100000,
      onProgress: (value) {
        progress.add(value.fraction);
      },
    );
    final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
    expect(await staged.entries.single.file.readAsBytes(), bytes);
    expect(progress.length, greaterThan(9));
    expect(progress.last, 1);
    expect(progress.toSet().length, greaterThan(9));
    expect(progress, orderedEquals(progress.toList()..sort()));
    await staged.dispose();
    expect(importStagingClean(root.path), isTrue);
  });

  test('snapshots a streamed source twice and writes bounded pieces', () async {
    final file = File('${root.path}/incremental.bbk');
    var passes = 0;
    var reports = 0;
    final progressEvents = <BackupProgress>[];
    Stream<List<int>> source() async* {
      passes++;
      for (var index = 0; index < 20; index++) {
        yield List.filled(32, index);
      }
    }

    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {},
      entries: Stream.value(BackupEntry('file', 'attachment', source)),
      pieceSize: 32,
      iterations: 100000,
      onProgress: (progress) {
        progressEvents.add(progress);
        if (progress.phase == BackupPhase.exporting) reports++;
      },
    );

    expect(passes, 2);
    expect(reports, 21);
    final preparation = progressEvents
        .where((event) => event.phase == BackupPhase.preparing)
        .toList();
    expect(preparation.first.totalBytes, isNull);
    expect(
      preparation
          .where((event) => event.totalBytes == null)
          .last
          .completedBytes,
      1280,
    );
    expect(preparation.last.completedBytes, 1920);
    expect(preparation.last.totalBytes, 1920);
    final exporting = progressEvents
        .where((event) => event.phase == BackupPhase.exporting)
        .toList();
    expect(exporting.first.completedBytes, 0);
    expect(exporting.last.completedBytes, 640);
    expect(exporting.every((event) => event.totalBytes == 640), isTrue);
    expect(progressEvents.last.completedBytes, 640);
    expect(progressEvents.last.totalBytes, 640);
    final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
    expect(await staged.entries.single.file.readAsBytes(), [
      for (var i = 0; i < 20; i++) ...List.filled(32, i),
    ]);
    await staged.dispose();
  });

  test('cancel before the header deletes the partial output', () async {
    final file = File('${root.path}/cancel-empty.bbk');
    final cancellation = BackupCancellation()..cancel();

    await expectLater(
      BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {},
        entries: const Stream.empty(),
        iterations: 100000,
        cancellation: cancellation,
        onProgress: (_) => fail('Cancelled export must not report progress'),
      ),
      throwsA(isA<BackupCancelled>()),
    );

    expect(await file.exists(), isFalse);
  });

  test(
    'wrong header passphrase is retryable without retaining staging',
    () async {
      final file = File('${root.path}/backup.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        entries: const Stream.empty(),
        iterations: 100000,
      );
      await expectLater(
        BackupV3.stage(file, 'wrong horse', root),
        throwsA(isA<WrongPassphrase>()),
      );
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      expect(staged.header['exportVersion'], 8);
      await staged.dispose();
    },
  );

  test(
    'truncated backup rejects before applying and removes staging',
    () async {
      final file = File('${root.path}/backup.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {},
        entries: Stream.value(
          BackupEntry.bytes('settings', 'settings', [1, 2]),
        ),
        iterations: 100000,
      );
      final handle = await file.open(mode: FileMode.append);
      await handle.truncate(await file.length() - 1);
      await handle.close();
      await expectLater(
        BackupV3.stage(file, 'Tr0ubad0ur&3', root),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(importStagingClean(root.path), isTrue);
    },
  );

  // The rest of the suite derives keys with a fast stand-in
  // (test/flutter_test_config.dart); these three keep the real one covered.
  test('real backups derive their keys with PBKDF2-SHA256', () async {
    expect(identical(shippedBackupKeyDerivation, backupPbkdf2Key), isTrue);
    final key = await shippedBackupKeyDerivation(
      'passwd',
      utf8.encode('salt'),
      1,
    );
    expect(
      key.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc',
    );
  });

  test('the real key derivation is PBKDF2-SHA256', () async {
    // RFC 7914 section 11: P "passwd", S "salt", c 1, first 32 bytes.
    final key = await backupPbkdf2Key('passwd', utf8.encode('salt'), 1);
    expect(
      key.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc',
    );
  });

  test('a backup round-trips with the real key derivation', () async {
    final fast = backupKeyDerivation;
    backupKeyDerivation = backupPbkdf2Key;
    addTearDown(() => backupKeyDerivation = fast);
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: const {'exportVersion': 8},
      entries: const Stream.empty(),
      iterations: 100000,
    );
    await expectLater(
      BackupV3.stage(file, 'wrong horse', root),
      throwsA(isA<WrongPassphrase>()),
    );
    final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
    expect(staged.header['exportVersion'], 8);
    await staged.dispose();
  });
}
