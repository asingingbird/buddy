import 'package:buddy/data/secure/secure_key_store.dart';

/// A secure key store in memory, for a test that saves or reads a credential
/// through `secureKeyStoreProvider` (Weather's WAQI token among them): the
/// real one is the platform's, which a test has no folder or keychain for.
class MemoryKeyStore implements EnumerableSecureKeyStore {
  MemoryKeyStore();

  /// One store for each test database, so containers a test makes over the
  /// same [db] (a restart) see the same keys.
  factory MemoryKeyStore.of(Object db) => _stores[db] ??= MemoryKeyStore();
  static final _stores = Expando<MemoryKeyStore>();

  final values = <String, String>{};

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;

  @override
  Future<String?> read(String keyRef) async => values[keyRef];

  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);

  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);

  @override
  Future<Set<String>> keyRefs() async => values.keys.toSet();
}
