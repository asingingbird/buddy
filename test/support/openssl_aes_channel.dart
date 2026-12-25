import 'package:cryptography/cryptography.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/benchmark_backup_crypto.dart';

/// Exercises the package's actual method-channel cipher against native
/// OpenSSL, not another Dart implementation. Device plugin dispatch itself
/// still requires an Android/iOS/macOS integration run.
class OpenSslAesChannel {
  final cipher = _ChannelAesGcm();
  final _reference = OpenSslAesGcm();
  int calls = 0;
  bool unsupported = false;
  bool failed = false;
  static const _channel = MethodChannel('cryptography_flutter');

  void install() {
    FlutterCryptography.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls++;
          if (unsupported) {
            throw PlatformException(code: 'UNSUPPORTED_ALGORITHM');
          }
          if (failed) throw PlatformException(code: 'NATIVE_FAILURE');
          final args = (call.arguments as Map).cast<String, dynamic>();
          if (args['algo'] != 'AES_GCM') {
            throw PlatformException(code: 'UNSUPPORTED_ALGORITHM');
          }
          final key = SecretKey((args['key'] as List).cast<int>());
          final nonce = (args['nonce'] as List).cast<int>();
          final aad = (args['aad'] as List).cast<int>();
          if (call.method == 'encrypt') {
            final box = await _reference.encrypt(
              (args['data'] as List).cast<int>(),
              secretKey: key,
              nonce: nonce,
              aad: aad,
            );
            return {
              'cipherText': Uint8List.fromList(box.cipherText),
              'mac': Uint8List.fromList(box.mac.bytes),
            };
          }
          if (call.method == 'decrypt') {
            try {
              final clear = await _reference.decrypt(
                SecretBox(
                  (args['data'] as List).cast<int>(),
                  nonce: nonce,
                  mac: Mac((args['mac'] as List).cast<int>()),
                ),
                secretKey: key,
                aad: aad,
              );
              return {'clearText': Uint8List.fromList(clear)};
            } on SecretBoxAuthenticationError {
              throw PlatformException(code: 'INCORRECT_MAC');
            }
          }
          throw PlatformException(code: 'UNSUPPORTED_ALGORITHM');
        });
  }

  void dispose() => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
}

class _ChannelAesGcm extends FlutterAesGcm {
  _ChannelAesGcm()
    : super(
        secretKeyLength: 32,
        channelPolicy: const CryptographyChannelPolicy(
          minLength: 0,
          maxLength: 2 * 1024 * 1024,
        ),
      );
  @override
  AesGcm? get fallback => null;
  @override
  bool get isSupportedPlatform => true;
}
