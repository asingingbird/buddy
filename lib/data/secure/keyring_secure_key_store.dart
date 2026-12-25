import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secure_key_store.dart';

/// [SecureKeyStore] backed by the OS secure enclave via `flutter_secure_storage`
/// (iOS/macOS Keychain, Android EncryptedSharedPreferences, Windows DPAPI,
/// Linux libsecret). Used on every platform EXCEPT Linux, where the shared
/// libsecret keyring's lock/contention behavior is too unreliable and
/// [FileSecureKeyStore] is used instead.
class KeyringSecureKeyStore implements EnumerableSecureKeyStore {
  KeyringSecureKeyStore([FlutterSecureStorage? storage, this.onKeyringLocked])
    : _storage = storage ?? const FlutterSecureStorage(iOptions: _iosOptions),
      _isIOS = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  final FlutterSecureStorage _storage;
  final bool _isIOS;
  Future<void>? _migration;
  static const _iosOptions = IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
    synchronizable: false,
  );

  Future<void> _ensureMigrated() async {
    if (!_isIOS) return;
    final previous = _migration;
    if (previous != null) return previous;
    final pending = const MethodChannel(
      'buddy_private_storage',
    ).invokeMethod<void>('migrateKeys');
    _migration = pending;
    try {
      await pending;
    } on Object {
      // Native migration never deletes an item. Retry after an interrupted or
      // locked-device migration instead of letting the plugin replace a key.
      if (identical(_migration, pending)) _migration = null;
      rethrow;
    }
  }

  /// Invoked (best-effort) when the OS keyring is locked, so the app can prompt
  /// the user to unlock it. Kept as a plain callback so this store stays free
  /// of Riverpod dependencies.
  final void Function()? onKeyringLocked;

  static const _prefix = 'buddy.secret.';

  @override
  Future<Set<String>> keyRefs() async {
    late Map<String, String> entries;
    await _guardWrite(() async {
      entries = await _storage.readAll(iOptions: _iosOptions);
    });
    return {
      for (final key in entries.keys)
        if (key.startsWith(_prefix)) key.substring(_prefix.length),
    };
  }

  /// Retry budget for transient locked-keyring failures. On Linux the login
  /// keyring is shared with other Secret Service clients (notably Chromium,
  /// which thrashes the D-Bus API and can momentarily lock/stall the
  /// collection). Such a stall surfaces as a `KeyringLocked` error even though
  /// the key is present and the keyring unlocks again shortly — so we retry
  /// with backoff instead of immediately concluding "no key".
  static const _maxAttempts = 3;
  static const _backoff = Duration(milliseconds: 700);

  /// True when [e] looks like a locked-keyring failure from the platform
  /// backend (Linux libsecret / GNOME-Keyring reports "KeyringLocked"; other
  /// Secret Service backends phrase a locked store similarly).
  static bool _isKeyringLocked(Object e) {
    final s = e.toString().toLowerCase();
    if (s.contains('keyringlocked')) return true;
    if (s.contains('keyring') && s.contains('lock')) return true;
    return s.contains('secretservice') && s.contains('lock');
  }

  @override
  Future<void> write(String keyRef, String secret) => _guardWrite(
    () => _storage.write(
      key: _prefix + keyRef,
      value: secret,
      iOptions: _iosOptions,
    ),
  );

  @override
  Future<String?> read(String keyRef) => _guardRead<String?>(
    () => _storage.read(key: _prefix + keyRef, iOptions: _iosOptions),
  );

  @override
  Future<void> delete(String keyRef) => _guardWrite(
    () => _storage.delete(key: _prefix + keyRef, iOptions: _iosOptions),
  );

  @override
  Future<bool> has(String keyRef) async {
    final present = await _guardRead(
      () => _storage.containsKey(key: _prefix + keyRef, iOptions: _iosOptions),
    );
    return present ?? false;
  }

  /// Reads retry with backoff on a transient locked keyring so a brief
  /// contention window (e.g. Chrome touching the shared login keyring) does NOT
  /// get misread as "the key is gone". Only after the retry budget is exhausted
  /// do we notify the user once and degrade to `null` — never on the first
  /// transient failure.
  Future<T?> _guardRead<T>(Future<T> Function() op) async {
    await _ensureMigrated();
    for (var attempt = 1; ; attempt++) {
      try {
        return await op();
      } catch (e) {
        if (!_isKeyringLocked(e)) rethrow;
        if (attempt >= _maxAttempts) {
          onKeyringLocked?.call();
          return null;
        }
        await Future<void>.delayed(_backoff * attempt);
      }
    }
  }

  /// Writes/deletes also retry a transient lock; if the keyring is still locked
  /// after the retry budget, throw a typed [KeyringLockedException] the caller
  /// can catch to show a save-failed message (also notifies once). A write
  /// can't silently "succeed".
  Future<void> _guardWrite(Future<void> Function() op) async {
    await _ensureMigrated();
    for (var attempt = 1; ; attempt++) {
      try {
        await op();
        return;
      } catch (e) {
        if (!_isKeyringLocked(e)) rethrow;
        if (attempt >= _maxAttempts) {
          onKeyringLocked?.call();
          throw KeyringLockedException(e);
        }
        await Future<void>.delayed(_backoff * attempt);
      }
    }
  }
}
