/// Signals that the OS secret store (on Linux the libsecret / GNOME-Keyring
/// login keyring) is present but LOCKED, so secrets can't be read or written
/// until the user unlocks it. Thrown only by the keyring-backed implementation;
/// the Linux file-backed store never throws it (its whole point is that a
/// locked keyring can't block you).
class KeyringLockedException implements Exception {
  const KeyringLockedException([this.cause]);
  final Object? cause;
  @override
  String toString() =>
      'KeyringLockedException${cause == null ? '' : ': $cause'}';
}

/// Stores per-provider API keys (and other secrets) keyed by a stable
/// `keyRef` handle. Two implementations back this contract:
///
///  - [KeyringSecureKeyStore] — wraps `flutter_secure_storage` (OS enclave).
///    Used on macOS/iOS/Android/Windows.
///  - `FileSecureKeyStore` — a keyless, hardware-bound encrypted `0600` file.
///    Used on Linux, where the shared libsecret keyring is a recurring source
///    of lock/contention failures.
///
/// The concrete store is chosen per platform in `secureKeyStoreProvider`; all
/// call sites depend only on this interface.
abstract interface class SecureKeyStore {
  /// Stores [secret] under [keyRef], overwriting any existing value.
  Future<void> write(String keyRef, String secret);

  /// Returns the secret stored under [keyRef], or null if absent/unreadable.
  Future<String?> read(String keyRef);

  /// Removes the secret stored under [keyRef] (no-op if absent).
  Future<void> delete(String keyRef);

  /// Whether a secret is stored under [keyRef].
  Future<bool> has(String keyRef);
}

/// Enumerates app-owned slots, including secrets with no surviving owner row.
abstract interface class EnumerableSecureKeyStore implements SecureKeyStore {
  Future<Set<String>> keyRefs();
}

abstract interface class HardwareChangeAwareKeyStore implements SecureKeyStore {
  Future<void> acknowledgeHardwareChange();
}
