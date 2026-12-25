import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/services.dart';

import '../ocr/isolate_worker_channel.dart';
import 'backup_container.dart';
import 'backup_v3_frames.dart' show backupPieceLimit;

enum BackupCryptoOperation { encrypt, decrypt, compress, inflate }

enum _WorkerCipher { aesGcm, chacha20Poly1305 }

/// One worker per open backup, reused for every authenticated frame.
class BackupCryptoWorker {
  BackupCryptoWorker._();

  late final IsolateWorkerChannel _channel;
  final _pending = <int, Completer<List<int>>>{};
  int _sequence = 0;
  AesGcm? _nativeCipher;
  SecretKey? _nativeKey;

  static Future<BackupCryptoWorker> start(
    List<int> key, {
    bool useNative = true,
    AesGcm? nativeCipher,
  }) => _start(key, useNative: useNative, nativeCipher: nativeCipher);

  /// Scratch is not a portable archive; its random key is never persisted.
  /// Prefer native AES where available, otherwise portable ChaCha20-Poly1305
  /// instead of repeating slow Dart AES-GCM before archive encryption.
  static Future<BackupCryptoWorker> startScratch(
    List<int> key, {
    bool useNative = true,
  }) => _start(
    key,
    useNative: useNative,
    cipher: useNative && _NativeBackupAesGcm.available
        ? _WorkerCipher.aesGcm
        : _WorkerCipher.chacha20Poly1305,
  );

  static Future<BackupCryptoWorker> _start(
    List<int> key, {
    bool useNative = true,
    AesGcm? nativeCipher,
    _WorkerCipher cipher = _WorkerCipher.aesGcm,
  }) async {
    final worker = BackupCryptoWorker._();
    if (cipher == _WorkerCipher.aesGcm &&
        useNative &&
        (nativeCipher != null || _NativeBackupAesGcm.available)) {
      worker._nativeCipher = nativeCipher ?? _NativeBackupAesGcm();
      worker._nativeKey = SecretKey(key);
    }
    worker._channel =
        await IsolateWorkerChannel.spawn<(SendPort, List<int>, _WorkerCipher)>(
          buildInitMessage: (port) => (port, key, cipher),
          entryPoint: _cryptoEntry,
          onMessage: (dynamic message) {
            final result = message as (int, List<int>?, Object?);
            final pending = worker._pending.remove(result.$1);
            if (result.$3 != null) {
              pending?.completeError(result.$3!);
            } else {
              pending?.complete(result.$2!);
            }
          },
          onWorkerDied: () => worker._fail(const IsolateWorkerDiedException()),
          debugName: 'backup-crypto',
        );
    return worker;
  }

  Future<List<int>> run(
    BackupCryptoOperation operation,
    List<int> bytes, [
    List<int> nonce = const [],
    List<int> aad = const [],
    int compressionLevel = -1,
  ]) {
    if (!_channel.isAlive) throw const IsolateWorkerDiedException();
    if (_nativeCipher != null &&
        (operation == BackupCryptoOperation.encrypt ||
            operation == BackupCryptoOperation.decrypt)) {
      return _runNative(operation, bytes, nonce, aad);
    }
    return _runWorker(operation, bytes, nonce, aad, compressionLevel);
  }

  Future<List<int>> _runNative(
    BackupCryptoOperation operation,
    List<int> bytes,
    List<int> nonce,
    List<int> aad,
  ) async {
    try {
      // The native channel is asynchronous. Keep its registration and calls
      // on the root isolate; compression and unavailable-native AES stay in
      // our one worker, not the plugin's per-request fallback isolates.
      final result = await _backupCrypt(
        _nativeCipher!,
        _nativeKey!,
        operation,
        bytes,
        nonce,
        aad,
      );
      if (!_channel.isAlive) throw const IsolateWorkerDisposedException();
      return result;
    } on UnsupportedError {
      _nativeCipher = null;
    } on MissingPluginException {
      _nativeCipher = null;
    }
    if (!_channel.isAlive) throw const IsolateWorkerDisposedException();
    return _runWorker(operation, bytes, nonce, aad);
  }

  Future<List<int>> _runWorker(
    BackupCryptoOperation operation,
    List<int> bytes,
    List<int> nonce,
    List<int> aad, [
    int compressionLevel = -1,
  ]) {
    final id = _sequence++;
    final reply = Completer<List<int>>();
    _pending[id] = reply;
    _channel.send((id, operation, bytes, nonce, aad, compressionLevel));
    return reply.future;
  }

  void _fail(Object error) {
    for (final pending in _pending.values) {
      pending.completeError(error);
    }
    _pending.clear();
  }

  void dispose() {
    _fail(const IsolateWorkerDisposedException());
    _channel.dispose(killDelay: Duration.zero);
    _nativeCipher = null;
    _nativeKey = null;
  }
}

void _cryptoEntry((SendPort, List<int>, _WorkerCipher) init) {
  final port = ReceivePort();
  final key = SecretKey(init.$2);
  final Cipher algorithm = switch (init.$3) {
    _WorkerCipher.aesGcm => DartAesGcm.with256bits(),
    _WorkerCipher.chacha20Poly1305 => const DartChacha20.poly1305Aead(),
  };
  init.$1.send(port.sendPort);
  port.listen((dynamic message) async {
    final request =
        message
            as (
              int,
              BackupCryptoOperation,
              List<int>,
              List<int>,
              List<int>,
              int,
            );
    try {
      final List<int> result;
      if (request.$2 == BackupCryptoOperation.compress) {
        result = ZLibEncoder(level: request.$6).convert(request.$3);
      } else if (request.$2 == BackupCryptoOperation.inflate) {
        result = inflateBackupPiece(request.$3);
      } else {
        result = await _backupCrypt(
          algorithm,
          key,
          request.$2,
          request.$3,
          request.$4,
          request.$5,
        );
      }
      init.$1.send((request.$1, result, null));
    } on Object catch (error) {
      init.$1.send((request.$1, null, error));
    }
  });
}

// A missing/unsupported plugin must fall back to our reusable worker. The
// package's default fallback would create a fresh Dart isolate per frame.
class _NativeBackupAesGcm extends AesGcm with FlutterCipherMixin {
  _NativeBackupAesGcm() : super.constructor();
  @override
  int get secretKeyLength => 32;
  @override
  int get nonceLength => 12;
  @override
  String get channelCipherName => 'AES_GCM';
  @override
  CryptographyChannelPolicy get channelPolicy =>
      const CryptographyChannelPolicy(minLength: 0, maxLength: 2 * 1024 * 1024);
  @override
  bool get isSupportedPlatform => available;
  static bool get available =>
      FlutterCryptography.isPluginPresent &&
      (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);
  @override
  AesGcm? get fallback => null;
}

Future<List<int>> _backupCrypt(
  Cipher cipher,
  SecretKey key,
  BackupCryptoOperation operation,
  List<int> bytes,
  List<int> nonce,
  List<int> aad,
) async {
  if (operation == BackupCryptoOperation.encrypt) {
    final box = await cipher.encrypt(
      bytes,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );
    return Uint8List(box.cipherText.length + 16)
      ..setRange(0, box.cipherText.length, box.cipherText)
      ..setRange(
        box.cipherText.length,
        box.cipherText.length + 16,
        box.mac.bytes,
      );
  }
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return cipher.decrypt(
    SecretBox(
      Uint8List.sublistView(data, 0, data.length - 16),
      nonce: nonce,
      mac: Mac(Uint8List.sublistView(data, data.length - 16)),
    ),
    secretKey: key,
    aad: aad,
  );
}

List<int> inflateBackupPiece(List<int> compressed) {
  final output = _InflatedPiece();
  final decoder = zlib.decoder.startChunkedConversion(output);
  for (var offset = 0; offset < compressed.length; offset += 1024) {
    final end = offset + 1024 < compressed.length
        ? offset + 1024
        : compressed.length;
    decoder.add(compressed.sublist(offset, end));
  }
  decoder.close();
  return output.bytes.takeBytes();
}

class _InflatedPiece implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);
  @override
  void add(List<int> data) {
    if (bytes.length + data.length > backupPieceLimit) {
      throw const BackupCorruptException();
    }
    bytes.add(data);
  }

  @override
  void close() {}
}
