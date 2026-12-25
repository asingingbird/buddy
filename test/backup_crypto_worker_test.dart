import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/config/backup_crypto_worker.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'scratch cipher is authenticated ChaCha20-Poly1305 without changing archive AES',
    () async {
      final key = List<int>.filled(32, 7);
      final nonce = List<int>.filled(12, 3);
      final clear = Uint8List.fromList(
        List.generate(1024 * 1024, (index) => index % 251),
      );
      final worker = await BackupCryptoWorker.startScratch(
        key,
        useNative: false,
      );
      addTearDown(worker.dispose);
      final encrypted = await worker.run(
        BackupCryptoOperation.encrypt,
        clear,
        nonce,
        [1],
      );
      expect(
        await Chacha20.poly1305Aead().decrypt(
          SecretBox(
            Uint8List.sublistView(
              encrypted as Uint8List,
              0,
              encrypted.length - 16,
            ),
            nonce: nonce,
            mac: Mac(Uint8List.sublistView(encrypted, encrypted.length - 16)),
          ),
          secretKey: SecretKey(key),
          aad: [1],
        ),
        clear,
      );
      await expectLater(
        worker.run(BackupCryptoOperation.decrypt, encrypted, nonce, [2]),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect(
        await worker.run(BackupCryptoOperation.decrypt, encrypted, nonce, [1]),
        clear,
      );
    },
  );
  test(
    'one worker handles repeated frame crypto and compression requests',
    () async {
      final worker = await BackupCryptoWorker.start(List<int>.filled(32, 7));
      addTearDown(worker.dispose);
      for (var i = 0; i < 3; i++) {
        final clear = Uint8List.fromList([1, 2, 3, i]);
        final nonce = Uint8List(12)..[0] = i;
        final compressed = await worker.run(
          BackupCryptoOperation.compress,
          clear,
        );
        final cipher = await worker.run(
          BackupCryptoOperation.encrypt,
          compressed,
          nonce,
          [i],
        );
        final decoded = await worker.run(
          BackupCryptoOperation.decrypt,
          cipher,
          nonce,
          [i],
        );
        expect(await worker.run(BackupCryptoOperation.inflate, decoded), clear);
      }
      final nonce = Uint8List(12)..[0] = 9;
      final cipher = await worker.run(
        BackupCryptoOperation.encrypt,
        [4],
        nonce,
        [1],
      );
      await expectLater(
        worker.run(BackupCryptoOperation.decrypt, cipher, nonce, [2]),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect(
        await worker.run(BackupCryptoOperation.decrypt, cipher, nonce, [1]),
        [4],
      );
    },
  );

  test(
    'preview and import reuse the derived key only for the same password and KDF context',
    () async {
      final root = await Directory.systemTemp.createTemp('backup-key-cache-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/backup.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: {'exportVersion': 8},
        entries: const Stream.empty(),
        iterations: 100000,
      );
      final cache = BackupKeyCache();
      addTearDown(cache.clear);
      final input = await file.open();
      final first = await BackupFrames.open(
        input,
        'Tr0ubad0ur&3',
        keyCache: cache,
      );
      await first.read();
      final originalKey = first.key;
      await first.dispose();
      await input.close();
      final nextInput = await file.open();
      final next = await BackupFrames.open(
        nextInput,
        'Tr0ubad0ur&3',
        keyCache: cache,
      );
      expect(next.key, same(originalKey));
      await next.dispose();
      await nextInput.close();
      final staged = await BackupV3.stage(
        file,
        'Tr0ubad0ur&3',
        root,
        keyCache: cache,
      );
      expect(staged.header['exportVersion'], 8);
      await staged.dispose();
      await expectLater(
        BackupV3.preview(file, 'wrong horse', keyCache: cache),
        throwsA(isA<WrongPassphrase>()),
      );
      expect(originalKey.every((byte) => byte == 0), isTrue);
    },
  );
}
