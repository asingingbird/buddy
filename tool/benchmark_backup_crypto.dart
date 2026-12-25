import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:ffi/ffi.dart';

typedef _NewNative = Pointer<Void> Function();
typedef _New = Pointer<Void> Function();
typedef _FreeNative = Void Function(Pointer<Void>);
typedef _Free = void Function(Pointer<Void>);
typedef _InitNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Uint8>,
      Pointer<Uint8>,
    );
typedef _Init =
    int Function(
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Uint8>,
      Pointer<Uint8>,
    );
typedef _UpdateNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Pointer<Int32>,
      Pointer<Uint8>,
      Int32,
    );
typedef _Update =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Pointer<Int32>,
      Pointer<Uint8>,
      int,
    );
typedef _FinalNative =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Int32>);
typedef _Final = int Function(Pointer<Void>, Pointer<Uint8>, Pointer<Int32>);
typedef _CtrlNative =
    Int32 Function(Pointer<Void>, Int32, Int32, Pointer<Void>);
typedef _Ctrl = int Function(Pointer<Void>, int, int, Pointer<Void>);
typedef _VersionNative = Pointer<Utf8> Function(Int32);
typedef _Version = Pointer<Utf8> Function(int);

/// Benchmark/test-only native reference on Linux. Production Linux backups
/// never use it: they encrypt with package:cryptography's DartAesGcm on a
/// worker isolate (lib/services/config/backup_crypto_worker.dart), as native
/// AES runs only on Android, iOS and macOS.
class OpenSslAesGcm extends AesGcm {
  OpenSslAesGcm() : super.constructor();
  @override
  int get secretKeyLength => 32;
  @override
  int get nonceLength => 12;
  static final _library = DynamicLibrary.open('libcrypto.so.3');
  static final _new = _library.lookupFunction<_NewNative, _New>(
    'EVP_CIPHER_CTX_new',
  );
  static final _free = _library.lookupFunction<_FreeNative, _Free>(
    'EVP_CIPHER_CTX_free',
  );
  static final _cipher = _library.lookupFunction<_NewNative, _New>(
    'EVP_aes_256_gcm',
  );
  static final _encryptInit = _library.lookupFunction<_InitNative, _Init>(
    'EVP_EncryptInit_ex',
  );
  static final _decryptInit = _library.lookupFunction<_InitNative, _Init>(
    'EVP_DecryptInit_ex',
  );
  static final _encryptUpdate = _library.lookupFunction<_UpdateNative, _Update>(
    'EVP_EncryptUpdate',
  );
  static final _decryptUpdate = _library.lookupFunction<_UpdateNative, _Update>(
    'EVP_DecryptUpdate',
  );
  static final _encryptFinal = _library.lookupFunction<_FinalNative, _Final>(
    'EVP_EncryptFinal_ex',
  );
  static final _decryptFinal = _library.lookupFunction<_FinalNative, _Final>(
    'EVP_DecryptFinal_ex',
  );
  static final _ctrl = _library.lookupFunction<_CtrlNative, _Ctrl>(
    'EVP_CIPHER_CTX_ctrl',
  );
  static final _version = _library.lookupFunction<_VersionNative, _Version>(
    'OpenSSL_version',
  );
  static String get version => _version(0).toDartString();

  @override
  Future<SecretBox> encrypt(
    List<int> clearText, {
    required SecretKey secretKey,
    List<int>? nonce,
    List<int> aad = const [],
    int keyStreamIndex = 0,
    Uint8List? possibleBuffer,
  }) async {
    final iv = nonce ?? newNonce();
    final result = _run(
      true,
      clearText,
      await secretKey.extractBytes(),
      iv,
      aad,
      const [],
    );
    return SecretBox(result.$1, nonce: iv, mac: Mac(result.$2));
  }

  @override
  Future<List<int>> decrypt(
    SecretBox secretBox, {
    required SecretKey secretKey,
    List<int> aad = const [],
    int keyStreamIndex = 0,
    Uint8List? possibleBuffer,
  }) async => _run(
    false,
    secretBox.cipherText,
    await secretKey.extractBytes(),
    secretBox.nonce,
    aad,
    secretBox.mac.bytes,
  ).$1;

  (Uint8List, Uint8List) _run(
    bool encrypt,
    List<int> input,
    List<int> key,
    List<int> nonce,
    List<int> aad,
    List<int> mac,
  ) {
    if (key.length != 32 ||
        nonce.length != 12 ||
        (!encrypt && mac.length != 16)) {
      throw ArgumentError('AES-256-GCM key/nonce/tag size');
    }
    final context = _new();
    if (context == nullptr) throw StateError('EVP_CIPHER_CTX_new failed');
    final pointers = <Pointer<Uint8>>[];
    Pointer<Uint8> bytes(List<int> value) {
      final pointer = calloc<Uint8>(value.isEmpty ? 1 : value.length);
      pointers.add(pointer);
      pointer.asTypedList(value.length).setAll(0, value);
      return pointer;
    }

    final length = calloc<Int32>();
    final output = calloc<Uint8>(input.length + 16);
    final tag = calloc<Uint8>(16);
    try {
      final init = encrypt ? _encryptInit : _decryptInit;
      final update = encrypt ? _encryptUpdate : _decryptUpdate;
      final finish = encrypt ? _encryptFinal : _decryptFinal;
      if (init(context, _cipher(), nullptr, bytes(key), bytes(nonce)) != 1 ||
          update(context, nullptr, length, bytes(aad), aad.length) != 1 ||
          update(context, output, length, bytes(input), input.length) != 1) {
        throw StateError('OpenSSL AES-GCM update failed');
      }
      var written = length.value;
      if (!encrypt && _ctrl(context, 0x11, 16, bytes(mac).cast()) != 1) {
        throw StateError('OpenSSL AES-GCM set tag failed');
      }
      if (finish(context, output + written, length) != 1) {
        if (!encrypt) throw SecretBoxAuthenticationError();
        throw StateError('OpenSSL AES-GCM final failed');
      }
      written += length.value;
      if (encrypt && _ctrl(context, 0x10, 16, tag.cast()) != 1) {
        throw StateError('OpenSSL AES-GCM get tag failed');
      }
      return (
        Uint8List.fromList(output.asTypedList(written)),
        Uint8List.fromList(tag.asTypedList(16)),
      );
    } finally {
      _free(context);
      for (final pointer in pointers) {
        calloc.free(pointer);
      }
      calloc.free(length);
      calloc.free(output);
      calloc.free(tag);
    }
  }
}

Future<void> main() async {
  if (!Platform.isLinux) {
    throw UnsupportedError(
      'This reference benchmark needs Linux libcrypto.so.3',
    );
  }
  const pieceSize = 1024 * 1024;
  const pieces = 8;
  final clear = Uint8List.fromList(List.generate(pieceSize, (i) => i % 251));
  final key = SecretKey(List.filled(32, 7));
  final aad = List.filled(62, 9);
  for (final entry in <String, AesGcm>{
    'Dart': DartAesGcm.with256bits(),
    'OpenSSL': OpenSslAesGcm(),
  }.entries) {
    final cipher = entry.value;
    final warm = await cipher.encrypt(
      clear,
      secretKey: key,
      nonce: List.filled(12, 0),
      aad: aad,
    );
    await cipher.decrypt(warm, secretKey: key, aad: aad);
    final encrypt = Stopwatch();
    final decrypt = Stopwatch();
    for (var i = 0; i < pieces; i++) {
      final nonce = List<int>.filled(12, 0)..[11] = i + 1;
      encrypt.start();
      final box = await cipher.encrypt(
        clear,
        secretKey: key,
        nonce: nonce,
        aad: aad,
      );
      encrypt.stop();
      decrypt.start();
      final roundTrip = await cipher.decrypt(box, secretKey: key, aad: aad);
      decrypt.stop();
      if (roundTrip.length != clear.length || roundTrip.last != clear.last) {
        throw StateError('Round trip failed');
      }
    }
    stdout.writeln(
      jsonEncode({
        'backend': entry.key,
        'bytes': pieceSize * pieces,
        'pieceSize': pieceSize,
        'encryptMs': encrypt.elapsedMicroseconds / 1000,
        'decryptMs': decrypt.elapsedMicroseconds / 1000,
        if (entry.key == 'OpenSSL') 'version': OpenSslAesGcm.version,
      }),
    );
  }
}
