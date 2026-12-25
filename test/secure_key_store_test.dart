import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake secure-storage platform that fails the first [failReads] read calls
/// with a locked-keyring error (simulating transient Chrome/Secret-Service
/// contention), then serves the stored value — to prove reads retry instead of
/// misreading a transient lock as "key gone".
class _FlakyStorage extends FlutterSecureStoragePlatform {
  _FlakyStorage({this.failReads = 0});
  int failReads;
  static const value = 'sk-secret';
  int readCalls = 0;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    readCalls++;
    if (failReads > 0) {
      failReads--;
      throw Exception('libsecret_error: KeyringLocked');
    }
    return value;
  }

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async => true;

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {}

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {}

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async => {};

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {}
}

void main() {
  test(
    'read retries a transient lock, then returns the key (not null)',
    () async {
      final flaky = _FlakyStorage(failReads: 2);
      FlutterSecureStoragePlatform.instance = flaky;
      var notified = false;
      final store = KeyringSecureKeyStore(
        const FlutterSecureStorage(),
        () => notified = true,
      );

      final v = await store.read('openai');
      expect(v, 'sk-secret', reason: 'transient lock must not read as missing');
      expect(flaky.readCalls, 3, reason: 'failed twice, succeeded on 3rd');
      expect(notified, false, reason: 'no user prompt for a recovered lock');
    },
  );

  test(
    'read gives up after the retry budget: notifies once, returns null',
    () async {
      final flaky = _FlakyStorage(failReads: 99);
      FlutterSecureStoragePlatform.instance = flaky;
      var notified = 0;
      final store = KeyringSecureKeyStore(
        const FlutterSecureStorage(),
        () => notified++,
      );

      final v = await store.read('openai');
      expect(v, isNull);
      expect(notified, 1, reason: 'terminal lock notifies exactly once');
    },
  );
}
