import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' hide Hmac;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'backup_container.dart';
import 'backup_crypto_worker.dart';
import 'backup_v3_types.dart';

const backupV3Magic = [0x42, 0x44, 0x59, 0x33, 0x1a];
const backupChunkLimit = 256 * 1024 * 1024;
const backupPieceLimit = 1024 * 1024;
const backupFrameLimit = backupPieceLimit + 64 * 1024;

Future<List<int>> backupKey(String passphrase, List<int> salt, int rounds) =>
    backupKeyDerivation(passphrase, salt, rounds);

/// Derives a backup's key with PBKDF2-SHA256.
Future<List<int>> backupPbkdf2Key(
  String passphrase,
  List<int> salt,
  int rounds,
) => Isolate.run(() async {
  final key = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: rounds,
    bits: 256,
  ).deriveKeyFromPassword(password: passphrase, nonce: salt);
  return key.extractBytes();
});

/// How [backupKey] derives keys. The test suite swaps in a fast stand-in
/// (test/flutter_test_config.dart), since each real derivation takes about
/// half a second; backup files still record and check their real round
/// count either way.
@visibleForTesting
Future<List<int>> Function(String passphrase, List<int> salt, int rounds)
backupKeyDerivation = backupPbkdf2Key;

/// Scoped to one preview/import operation, never retained by a provider.
class BackupKeyCache {
  String? _passphrase;
  List<int>? _context;
  List<int>? _key;

  Future<List<int>> derive(
    String passphrase,
    List<int> salt,
    int rounds,
    List<int> context,
  ) async {
    if (_passphrase == passphrase &&
        _context != null &&
        base64Encode(_context!) == base64Encode(context)) {
      return _key!;
    }
    clear();
    // cryptography exposes immutable SensitiveBytes. The operation cache owns
    // a mutable copy so retirement can erase it without breaking the import.
    final key = Uint8List.fromList(await backupKey(passphrase, salt, rounds));
    _passphrase = passphrase;
    _context = context;
    _key = key;
    return key;
  }

  void clear() {
    _key?.fillRange(0, _key!.length, 0);
    _key = null;
    _context = null;
    _passphrase = null;
  }
}

Map<String, dynamic> backupJson(List<int> bytes) {
  final value = jsonDecode(utf8.decode(bytes));
  if (value is! Map<String, dynamic>) throw const BackupCorruptException();
  return value;
}

Uint8List backupInteger(int number, int bytes) {
  final data = ByteData(bytes);
  if (bytes == 4) {
    data.setUint32(0, number, Endian.little);
  } else {
    data.setUint64(0, number, Endian.little);
  }
  return data.buffer.asUint8List();
}

Future<Uint8List> backupRead(RandomAccessFile file, int count) async {
  final bytes = Uint8List(count);
  var offset = 0;
  while (offset < count) {
    final read = await file.readInto(bytes, offset);
    if (read == 0) throw const BackupCorruptException();
    offset += read;
  }
  return bytes;
}

Stream<Uint8List> backupPieces(Stream<List<int>> source, int size) async* {
  var buffer = Uint8List(size);
  var used = 0;
  await for (final bytes in source) {
    var offset = 0;
    while (offset < bytes.length) {
      final count = min(size - used, bytes.length - offset);
      buffer.setRange(used, used + count, bytes, offset);
      used += count;
      offset += count;
      if (used == size) {
        yield buffer;
        buffer = Uint8List(size);
        used = 0;
      }
    }
  }
  if (used > 0) yield Uint8List.sublistView(buffer, 0, used);
}

class BackupFrames {
  BackupFrames(
    this.file,
    this.key,
    this.context, {
    this.useNativeCrypto = true,
    this.nativeCipher,
  });
  RandomAccessFile file;
  final List<int> key;
  final List<int> context;
  final bool useNativeCrypto;
  final AesGcm? nativeCipher;
  int index = 0;
  int chunk = -1;
  int piece = 0;
  int bytes = 0;
  Future<BackupCryptoWorker>? _worker;

  Future<BackupCryptoWorker> get _crypto =>
      _worker ??= BackupCryptoWorker.start(
        key,
        useNative: useNativeCrypto,
        nativeCipher: nativeCipher,
      );

  Future<void> dispose() async {
    try {
      (await _worker)?.dispose();
    } on Object {
      // A failed spawn has already failed the read/write; don't skip closing
      // its file when unwinding that failure.
    }
  }

  Future<List<int>> compress(List<int> bytes, {int level = -1}) async =>
      (await _crypto).run(
        BackupCryptoOperation.compress,
        bytes,
        const [],
        const [],
        level,
      );
  Future<List<int>> inflate(List<int> bytes) async =>
      (await _crypto).run(BackupCryptoOperation.inflate, bytes);

  List<int> _aad(int type, int length) => [
    ...backupV3Magic,
    ...context,
    type,
    ...backupInteger(index, 8),
    ...backupInteger(length, 4),
    ...backupInteger(chunk + 1, 8),
    ...backupInteger(piece, 4),
  ];

  Future<void> write(int type, List<int> clear) async {
    if (clear.length > backupFrameLimit) throw const BackupCorruptException();
    final nonce = Uint8List(12)..setRange(4, 12, backupInteger(index, 8));
    final aad = _aad(type, clear.length + 16);
    final box = await (await _crypto).run(
      BackupCryptoOperation.encrypt,
      clear,
      nonce,
      aad,
    );
    await file.writeFrom([
      type,
      ...backupInteger(clear.length + 16, 4),
      ...nonce,
    ]);
    await file.writeFrom(box);
    await file.flush();
    bytes += 33 + clear.length;
    index++;
  }

  Future<(int, List<int>)> read() async {
    final prefix = await backupRead(file, 17);
    final type = prefix[0];
    final length = ByteData.sublistView(
      prefix,
      1,
      5,
    ).getUint32(0, Endian.little);
    if (length < 16 || length > backupFrameLimit + 16) {
      throw const BackupCorruptException();
    }
    final nonce = Uint8List(12)..setRange(4, 12, backupInteger(index, 8));
    if (!List.generate(12, (i) => prefix[i + 5] == nonce[i]).every((v) => v)) {
      throw const BackupCorruptException();
    }
    final ciphertext = await backupRead(file, length);
    final aad = _aad(type, length);
    try {
      final clear = await (await _crypto).run(
        BackupCryptoOperation.decrypt,
        ciphertext,
        Uint8List.sublistView(prefix, 5),
        aad,
      );
      index++;
      bytes += 17 + length;
      return (type, clear);
    } on SecretBoxAuthenticationError {
      if (index == 0 && type == 1) throw const WrongPassphrase();
      throw const BackupCorruptException();
    }
  }

  static Future<BackupFrames> create(
    RandomAccessFile file,
    String passphrase,
    int rounds, {
    bool useNativeCrypto = true,
  }) async {
    if (rounds < 100000 || rounds > 10000000) {
      throw const BackupCorruptException();
    }
    final random = Random.secure();
    final salt = List.generate(16, (_) => random.nextInt(256));
    final kdf = utf8.encode(
      jsonEncode({
        'kdf': 'pbkdf2-sha256',
        'iterations': rounds,
        'salt': base64Encode(salt),
        'format': 3,
      }),
    );
    await file.writeFrom([
      ...backupV3Magic,
      ...backupInteger(kdf.length, 4),
      ...kdf,
    ]);
    return BackupFrames(
      file,
      await backupKey(passphrase, salt, rounds),
      sha256.convert(kdf).bytes,
      useNativeCrypto: useNativeCrypto,
    );
  }

  static Future<BackupFrames> open(
    RandomAccessFile file,
    String passphrase, {
    BackupKeyCache? keyCache,
    bool useNativeCrypto = true,
  }) async {
    final magic = await backupRead(file, 5);
    if (!List.generate(
      5,
      (index) => magic[index] == backupV3Magic[index],
    ).every((value) => value)) {
      throw const BackupFormatException();
    }
    final length = ByteData.sublistView(
      await backupRead(file, 4),
    ).getUint32(0, Endian.little);
    if (length > 4096) throw const BackupCorruptException();
    final raw = await backupRead(file, length);
    final kdf = backupJson(raw);
    final rounds = kdf['iterations'];
    if (kdf['format'] != 3) throw const BackupFormatException();
    if (kdf['kdf'] != 'pbkdf2-sha256' ||
        rounds is! int ||
        rounds < 100000 ||
        rounds > 10000000) {
      throw const BackupCorruptException();
    }
    final salt = base64Decode(kdf['salt'] as String);
    if (salt.length != 16) throw const BackupCorruptException();
    final context = sha256.convert(raw).bytes;
    return BackupFrames(
      file,
      keyCache == null
          ? await backupKey(passphrase, salt, rounds)
          : await keyCache.derive(passphrase, salt, rounds, context),
      context,
      useNativeCrypto: useNativeCrypto,
    );
  }
}
