import 'dart:async';

import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

class _Storage extends FlutterSecureStoragePlatform {
  final entries = <String, String>{'buddy.secret.old': 'original key'};
  final calls = <String>[];

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {
    record('deleteAll', options);
    entries.clear();
  }

  final optionsSeen = <Map<String, String>>[];
  void record(String method, Map<String, String> options) {
    calls.add(method);
    optionsSeen.add(options);
  }

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    record('read', options);
    return entries[key];
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    record('write', options);
    entries[key] = value;
  }

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    record('delete', options);
    entries.remove(key);
  }

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async {
    record('has', options);
    return entries.containsKey(key);
  }

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async {
    record('list', options);
    return Map.of(entries);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('buddy_private_storage');
  late FlutterSecureStoragePlatform previous;
  late _Storage storage;

  setUp(() {
    previous = FlutterSecureStoragePlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    storage = _Storage();
    FlutterSecureStoragePlatform.instance = storage;
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    FlutterSecureStoragePlatform.instance = previous;
  });

  test(
    'iOS operations wait for migration and use device-only non-sync options',
    () async {
      final migrated = Completer<void>();
      var migrations = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'migrateKeys');
            migrations++;
            await migrated.future;
            return null;
          });
      final store = KeyringSecureKeyStore();
      final read = store.read('old');
      final write = store.write('new', 'new key');
      await Future<void>.delayed(Duration.zero);
      expect(storage.calls, isEmpty);
      expect(migrations, 1);
      migrated.complete();
      expect(await read, 'original key');
      await write;
      expect(await store.has('new'), isTrue);
      expect(await store.keyRefs(), {'old', 'new'});
      await store.delete('new');
      expect(storage.entries['buddy.secret.old'], 'original key');
      expect(migrations, 1);
      for (final options in storage.optionsSeen) {
        expect(options['accessibility'], 'unlocked_this_device');
        expect(options['synchronizable'], 'false');
      }
    },
  );

  test(
    'failed migration cannot replace a key and retries on next access',
    () async {
      var migrations = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            migrations++;
            if (migrations == 1) {
              throw PlatformException(code: 'private_storage_failed');
            }
            return null;
          });
      final store = KeyringSecureKeyStore();
      await expectLater(
        store.write('old', 'replacement'),
        throwsA(isA<PlatformException>()),
      );
      expect(storage.calls, isEmpty);
      expect(storage.entries['buddy.secret.old'], 'original key');
      expect(await store.read('old'), 'original key');
      expect(migrations, 2);
    },
  );

  test('non-iOS key access does not invoke native migration', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          fail('Android must not invoke iOS migration');
        });
    expect(
      await KeyringSecureKeyStore(const FlutterSecureStorage()).read('old'),
      'original key',
    );
  });
}
