import 'dart:io';

import 'package:buddy/services/config/backup_crypto_worker.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/openssl_aes_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'native AES channel and Dart read each other’s complete BDY3 files',
    () async {
      final root = await Directory.systemTemp.createTemp('native-backup-');
      addTearDown(() => root.delete(recursive: true));
      final native = OpenSslAesChannel()..install();
      addTearDown(native.dispose);
      final data = Uint8List.fromList(
        List.generate(1024 * 1024, (i) => i % 251),
      );
      final original = File('${root.path}/dart.bbk');
      await BackupV3.write(
        original,
        passphrase: 'Tr0ubad0ur&3',
        header: const {},
        entries: Stream.value(BackupEntry.bytes('image', 'attachment', data)),
        iterations: 100000,
        useNativeCrypto: false,
      );
      final header = await BackupV3.preview(
        original,
        'Tr0ubad0ur&3',
        useNativeCrypto: false,
      );
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      final headerPieces = index.first['firstFrame'] as int;
      Future<void> transcode(
        File source,
        File destination, {
        required bool nativeRead,
        required bool nativeWrite,
      }) async {
        final input = await source.open();
        final opened = await BackupFrames.open(
          input,
          'Tr0ubad0ur&3',
          useNativeCrypto: false,
        );
        final prefixLength = await input.position();
        final output = await destination.open(mode: FileMode.write);
        await output.writeFrom(
          await source
              .openRead(0, prefixLength)
              .expand((bytes) => bytes)
              .toList(),
        );
        final reader = BackupFrames(
          input,
          opened.key,
          opened.context,
          useNativeCrypto: nativeRead,
          nativeCipher: nativeRead ? native.cipher : null,
        );
        final writer = BackupFrames(
          output,
          opened.key,
          opened.context,
          useNativeCrypto: nativeWrite,
          nativeCipher: nativeWrite ? native.cipher : null,
        );
        try {
          for (var piece = 0; piece < headerPieces; piece++) {
            reader.piece = writer.piece = piece;
            final (type, clear) = await reader.read();
            await writer.write(type, clear);
          }
          for (var number = 0; number < index.length; number++) {
            reader.chunk = writer.chunk = number;
            for (
              var piece = 0;
              piece < (index[number]['frames'] as int);
              piece++
            ) {
              reader.piece = writer.piece = piece;
              final (type, clear) = await reader.read();
              await writer.write(type, clear);
            }
          }
        } finally {
          await reader.dispose();
          await writer.dispose();
          await opened.dispose();
          await input.close();
          await output.close();
        }
      }

      final nativeFile = File('${root.path}/native.bbk');
      await transcode(
        original,
        nativeFile,
        nativeRead: false,
        nativeWrite: true,
      );
      expect(
        await nativeFile.readAsBytes(),
        await original.readAsBytes(),
        reason: 'same key/nonce/AAD gives identical native and Dart GCM boxes',
      );
      final staged = await BackupV3.stage(
        nativeFile,
        'Tr0ubad0ur&3',
        root,
        useNativeCrypto: false,
      );
      expect(await staged.entries.single.file.readAsBytes(), data);
      await staged.dispose();
      final readBack = File('${root.path}/native-read-dart-write.bbk');
      await transcode(original, readBack, nativeRead: true, nativeWrite: false);
      expect(await readBack.readAsBytes(), await original.readAsBytes());
      expect(native.calls, greaterThanOrEqualTo(headerPieces * 2 + 2));
    },
    skip: Platform.isLinux
        ? false
        : 'OpenSSL native reference requires Linux; device plugin run is an integration check',
  );

  test(
    'unsupported native AES falls back to the same reusable Dart worker',
    () async {
      final native = OpenSslAesChannel()..unsupported = true;
      native.install();
      addTearDown(native.dispose);
      final worker = await BackupCryptoWorker.start(
        List.filled(32, 7),
        nativeCipher: native.cipher,
      );
      addTearDown(worker.dispose);
      final nonce = List<int>.filled(12, 1);
      final first = await worker.run(
        BackupCryptoOperation.encrypt,
        [1, 2, 3],
        nonce,
        [9],
      );
      final second = await worker.run(
        BackupCryptoOperation.encrypt,
        [4, 5, 6],
        nonce,
        [9],
      );
      expect(native.calls, 1);
      expect(
        await worker.run(
          BackupCryptoOperation.decrypt,
          Uint8List.fromList(first),
          nonce,
          [9],
        ),
        [1, 2, 3],
      );
      expect(
        await worker.run(
          BackupCryptoOperation.decrypt,
          Uint8List.fromList(second),
          nonce,
          [9],
        ),
        [4, 5, 6],
      );
    },
  );

  test(
    'native failures propagate and are not silently replaced with Dart success',
    () async {
      final native = OpenSslAesChannel()..failed = true;
      native.install();
      addTearDown(native.dispose);
      final worker = await BackupCryptoWorker.start(
        List.filled(32, 7),
        nativeCipher: native.cipher,
      );
      addTearDown(worker.dispose);
      await expectLater(
        worker.run(BackupCryptoOperation.encrypt, [1], List.filled(12, 0)),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'NATIVE_FAILURE',
          ),
        ),
      );
    },
  );

  test(
    'native authentication failure is not a fallback success',
    () async {
      final native = OpenSslAesChannel()..install();
      addTearDown(native.dispose);
      final worker = await BackupCryptoWorker.start(
        List.filled(32, 7),
        nativeCipher: native.cipher,
      );
      addTearDown(worker.dispose);
      final nonce = List<int>.filled(12, 0);
      final box = await worker.run(
        BackupCryptoOperation.encrypt,
        [1, 2, 3],
        nonce,
        [4],
      );
      await expectLater(
        worker.run(
          BackupCryptoOperation.decrypt,
          Uint8List.fromList(box),
          nonce,
          [5],
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    },
    skip: Platform.isLinux ? false : 'OpenSSL native reference requires Linux',
  );
}
